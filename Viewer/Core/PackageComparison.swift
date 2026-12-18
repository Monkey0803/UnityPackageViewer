import Foundation

enum ChangeKind: String, CaseIterable, Sendable, Encodable {
    case added = "新增", modified = "修改", removed = "删除", unchanged = "未变化"
}

struct FileChange: Identifiable, Sendable {
    let id: String
    let old: Resource?
    let new: Resource?
    let kind: ChangeKind
    let assetChanged: Bool
    let metaChanged: Bool

    var canEnter: Bool { old != nil && new != nil && ArchiveFormat.detect(id) != nil }
}

struct PackageComparison: Sendable {
    let old: Archive
    let new: Archive
    let files: [FileChange]
    let counts: [ChangeKind: Int]
    let exports: [Resource]

    init(old: Archive, new: Archive) throws {
        self.old = old
        self.new = new
        // Both archive indexes are sorted. Merge them without reading whole assets into memory.
        var left = old.entries.lazy.filter { !$0.folder }.makeIterator()
        var right = new.entries.lazy.filter { !$0.folder }.makeIterator()
        var a = left.next(), b = right.next()
        var rows = [FileChange](), totals = [ChangeKind: Int](), changed = [Resource]()
        while a != nil || b != nil {
            try Task.checkCancellation()
            let row: FileChange
            if let lhs = a, let rhs = b, lhs.path == rhs.path {
                let asset = try !old.matches(lhs.asset, in: new, rhs.asset)
                let meta = try !old.matches(lhs.meta, in: new, rhs.meta)
                row = FileChange(id: rhs.path, old: lhs, new: rhs,
                                 kind: asset || meta ? .modified : .unchanged,
                                 assetChanged: asset, metaChanged: meta)
                a = left.next()
                b = right.next()
            } else if let lhs = a, b.map({ lhs.path < $0.path }) ?? true {
                row = FileChange(id: lhs.path, old: lhs, new: nil, kind: .removed,
                                 assetChanged: true, metaChanged: lhs.meta != nil)
                a = left.next()
            } else if let rhs = b {
                row = FileChange(id: rhs.path, old: nil, new: rhs, kind: .added,
                                 assetChanged: true, metaChanged: rhs.meta != nil)
                b = right.next()
            } else { break }
            rows.append(row)
            totals[row.kind, default: 0] += 1
            if row.kind != .unchanged, let item = row.new { changed.append(item) }
        }
        files = rows
        counts = totals
        exports = changed
    }

    func nested(_ file: FileChange) throws -> Self {
        guard file.canEnter, let a = file.old, let b = file.new else {
            throw ViewerError("仅支持进入两侧都存在的归档")
        }
        return try Self(old: old.nested(a), new: new.nested(b))
    }

    func difference(_ file: FileChange, metadata: Bool) throws -> String {
        func lines(_ archive: Archive, _ item: Resource?) throws -> [Substring] {
            guard let slice = metadata ? item?.meta : item?.asset else { return [] }
            guard slice.size <= 1 << 20 else { throw ViewerError("文件超过 1 MiB，请切换版本预览") }
            let data = archive.read(slice)
            if SigningDocument.containsPrivateKey(data) { throw SigningDocument.privateKey }
            guard !data.contains(where: { $0 < 32 && ![9, 10, 12, 13].contains($0) }),
                  let text = String(data: data, encoding: .utf8) else {
                throw ViewerError("二进制或非 UTF-8 文件，请切换版本预览")
            }
            guard !text.isEmpty else { return [] }
            try Task.checkCancellation()
            let result = text.split(maxSplits: 20_000, omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
            guard result.count <= 20_000 else { throw ViewerError("文本超过 20,000 行，请切换版本预览") }
            return result
        }
        let a = try lines(old, file.old), b = try lines(new, file.new)
        if a.isEmpty && b.isEmpty { return "空文件，无文本内容。" }
        return try LineDifference.render(a, b)
    }
}

enum LineDifference {
    // Limit the edit search after stripping common edges. Byte comparison remains exact.
    static func render(_ old: [Substring], _ new: [Substring]) throws -> String {
        var first = 0, endA = old.count, endB = new.count
        while first < min(endA, endB), old[first].utf8.elementsEqual(new[first].utf8) { first += 1 }
        while endA > first, endB > first, old[endA-1].utf8.elementsEqual(new[endB-1].utf8) {
            endA -= 1
            endB -= 1
        }
        if first == endA && first == endB {
            return "文本行相同，换行符不同。"
        }
        let a = old[first..<endA], b = new[first..<endB]
        guard a.count * b.count <= 4_000_000 else {
            throw ViewerError("差异范围过大，请切换版本预览")
        }
        // Intern exact UTF-8 lines so the inner loop only compares integers.
        var ids = [Data: Int]()
        func key(_ line: Substring) -> Int {
            let bytes = Data(line.utf8)
            if let id = ids[bytes] { return id }
            let id = ids.count
            ids[bytes] = id
            return id
        }
        let x = a.map(key), y = b.map(key)
        let width = y.count + 1
        var lengths = [UInt16](repeating: 0, count: (x.count + 1) * width)
        for i in x.indices.reversed() {
            try Task.checkCancellation()
            for j in y.indices.reversed() {
                let k = i * width + j
                lengths[k] = x[i] == y[j] ? lengths[k+width+1] + 1 : max(lengths[k+width], lengths[k+1])
            }
        }
        var output = "", i = 0, j = 0
        func append(_ sign: String, _ lhs: Int?, _ rhs: Int?, _ line: Substring) {
            func column(_ n: Int?) -> String {
                let value = n.map { String($0 + 1) } ?? ""
                return String(repeating: " ", count: max(0, 5 - value.count)) + value
            }
            output += "\(sign)\(column(lhs)) \(column(rhs))  \(line)\n"
        }
        for k in max(0, first - 3)..<first { append(" ", k, k, old[k]) }
        while i < x.count || j < y.count {
            try Task.checkCancellation()
            let k = i * width + j
            if i < x.count && j < y.count && x[i] == y[j] {
                append(" ", first+i, first+j, old[first+i])
                i += 1
                j += 1
            } else if i < x.count && (j == y.count || lengths[k+width] >= lengths[k+1]) {
                append("-", first+i, nil, old[first+i])
                i += 1
            } else {
                append("+", nil, first+j, new[first+j])
                j += 1
            }
        }
        for k in 0..<min(3, old.count - endA) { append(" ", endA+k, endB+k, old[endA+k]) }
        return output
    }
}
