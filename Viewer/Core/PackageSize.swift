import CryptoKit
import Foundation

func sizeText(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

struct SizeRow: Identifiable, Sendable {
    let id: String
    var bytes: Int
    var count = 1
    var folder = false
    var paths = [String]()
}

enum SizeSection: String, CaseIterable, Sendable {
    case directory = "目录", largest = "大文件", types = "文件类型", duplicates = "重复文件", changes = "体积变化"
}

struct SizeReport: Sendable {
    let rows: [SizeRow]
    let total: Int

    static func build(_ section: SizeSection, archive: Archive, directory: String = "",
                      comparison: PackageComparison? = nil) throws -> Self {
        try Task.checkCancellation()
        if section == .duplicates { return try duplicates(archive) }
        if section == .changes, let comparison {
            let rows = try comparison.files.compactMap { change -> SizeRow? in
                try Task.checkCancellation()
                let delta = (change.new?.asset?.size ?? 0) - (change.old?.asset?.size ?? 0)
                return delta == 0 ? nil : SizeRow(id: change.id, bytes: delta)
            }
            return Self(rows: sorted(rows), total: comparison.new.fileSize - comparison.old.fileSize)
        }
        var groups = [String: SizeRow]()
        var total = 0
        let prefix = directory.isEmpty ? "" : directory + "/"
        let length = prefix.count
        for entry in archive.entries {
            try Task.checkCancellation()
            guard let size = entry.asset?.size else { continue }
            var folder = false
            let key: String
            switch section {
            case .directory:
                guard prefix.isEmpty || entry.path.hasPrefix(prefix) else { continue }
                let name = entry.path.dropFirst(length).prefix { $0 != "/" }
                key = prefix + name
                folder = key != entry.path
            case .types:
                let ext = (entry.name as NSString).pathExtension.lowercased()
                key = ext.isEmpty ? "无扩展名" : "." + ext
            default:
                key = entry.path
            }
            total += size
            var row = groups[key] ?? SizeRow(id: key, bytes: 0, count: 0, folder: folder)
            row.bytes += size
            row.count += 1
            groups[key] = row
        }
        let rows = sorted(Array(groups.values))
        return Self(rows: section == .largest ? Array(rows.prefix(100)) : rows, total: total)
    }

    private static func sorted(_ rows: [SizeRow]) -> [SizeRow] {
        rows.sorted {
            abs($0.bytes) == abs($1.bytes) ? $0.id < $1.id : abs($0.bytes) > abs($1.bytes)
        }
    }

    private static func duplicates(_ archive: Archive) throws -> Self {
        var sizes = [Int: [Resource]]()
        for entry in archive.entries {
            try Task.checkCancellation()
            if let size = entry.asset?.size, size > 0 { sizes[size, default: []].append(entry) }
        }
        var rows = [SizeRow]()
        for (size, candidates) in sizes where candidates.count > 1 {
            var byHash = [SHA256.Digest: [String]]()
            for entry in candidates {
                guard let slice = entry.asset else { continue }
                var hash = SHA256()
                for offset in stride(from: 0, to: size, by: 1 << 20) {
                    try Task.checkCancellation()
                    let chunk = Slice(offset: slice.offset + offset, size: min(1 << 20, size - offset))
                    hash.update(data: archive.read(chunk))
                }
                byHash[hash.finalize(), default: []].append(entry.path)
            }
            for paths in byHash.values where paths.count > 1 {
                rows.append(SizeRow(id: paths[0], bytes: size * (paths.count - 1),
                                    count: paths.count, paths: paths))
            }
        }
        return Self(rows: sorted(rows), total: rows.reduce(0) { $0 + $1.bytes })
    }
}

// Split on the longest axis near half the weight. The view supplies a bounded set of tiles.
enum SizeMap {
    static func layout(_ weights: [Int], in rect: CGRect) -> [CGRect] {
        var frames = Array(repeating: CGRect.zero, count: weights.count)
        func divide(_ range: Range<Int>, _ box: CGRect, _ total: Int) {
            guard total > 0 else { return }
            if range.count == 1 { frames[range.lowerBound] = box; return }
            var split = range.lowerBound
            var sum = 0
            while split < range.upperBound - 1, sum * 2 < total {
                sum += weights[split]
                split += 1
            }
            let wide = box.width >= box.height
            let amount = (wide ? box.width : box.height) * CGFloat(sum) / CGFloat(total)
            let (first, rest) = box.divided(atDistance: amount, from: wide ? .minXEdge : .minYEdge)
            divide(range.lowerBound..<split, first, sum)
            divide(split..<range.upperBound, rest, total - sum)
        }
        divide(weights.indices, rect, weights.reduce(0, +))
        return frames
    }
}
