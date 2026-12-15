import Foundation

// AXML chunks and offsets are little endian. Never trust string lengths or attribute strides.
struct Manifest {
    let data: Data
    private let invalid = ViewerError("AndroidManifest 二进制结构无效")

    private func word(_ i: Int) throws -> Int {
        guard i >= 0, i + 2 <= data.count else { throw invalid }
        return Int(data[i]) | Int(data[i + 1]) << 8
    }

    private func dword(_ i: Int) throws -> Int {
        try word(i) | word(i + 2) << 16
    }

    private func strings(_ start: Int, _ header: Int, _ end: Int) throws -> [String] {
        let count = try dword(start + 8)
        let utf8 = try dword(start + 16) & 256 != 0
        let base = try start + dword(start + 20)
        guard header >= 28, count <= 100_000, start + header + count * 4 <= base, base <= end else { throw invalid }
        var result = [String]()
        var total = 0
        for i in 0..<count {
            var offset = try base + dword(start + header + 4 * i)
            func length() throws -> Int {
                let width = utf8 ? 1 : 2
                guard offset + width <= end else { throw invalid }
                let first = utf8 ? Int(data[offset]) : try word(offset)
                offset += width
                let high = utf8 ? 128 : 32768
                if first < high { return first }
                guard offset + width <= end else { throw invalid }
                let low = utf8 ? Int(data[offset]) : try word(offset)
                offset += width
                return ((first - high) << (utf8 ? 8 : 16)) | low
            }
            if utf8 { _ = try length() }
            let size = try length() * (utf8 ? 1 : 2)
            total += size
            guard total <= data.count, offset + size < end,
                let value = String(data: data[offset..<(offset + size)], encoding: utf8 ? .utf8 : .utf16LittleEndian)
            else { throw invalid }
            result.append(value)
        }
        return result
    }

    func analyze() throws -> [AnalysisNode] {
        guard try word(0) == 3, try dword(4) == data.count else { throw invalid }
        var cursor = try word(2)
        var pool = [String]()
        var info = [AnalysisNode]()
        var groups = [String: [AnalysisNode]]()
        var found = false
        func string(_ index: Int) throws -> String {
            guard pool.indices.contains(index), pool[index].utf8.count <= 16384 else { throw invalid }
            return pool[index]
        }
        let keys = [
            "uses-permission", "uses-permission-sdk-23", "activity", "activity-alias", "service", "receiver",
            "provider",
        ]
        while cursor < data.count {
            let type = try word(cursor)
            let header = try word(cursor + 2)
            let end = try cursor + dword(cursor + 4)
            guard header >= 8, cursor + header <= end, end <= data.count else { throw invalid }
            defer { cursor = end }
            if type == 1 { pool = try strings(cursor, header, end) }
            guard type == 0x102 else { continue }
            let base = cursor + header
            guard base + 20 <= end else { throw invalid }
            let name = try string(dword(base + 4))
            guard keys.contains(name) || name == "manifest" || name == "uses-sdk" else { continue }
            let start = try base + word(base + 8)
            let stride = try word(base + 10)
            let count = try word(base + 12)
            guard start >= base + 20, stride >= 20, start + stride * count <= end else { throw invalid }
            var attributes = [String: String]()
            for index in 0..<count {
                let p = start + index * stride
                let key = try string(dword(p + 4))
                let raw = try dword(p + 8)
                let value = try dword(p + 16)
                if raw != 0xffff_ffff {
                    attributes[key] = try string(raw)
                } else if data[p + 15] == 3 {
                    attributes[key] = try string(value)
                } else if data[p + 15] == 1 {
                    attributes[key] = String(format: "@0x%08X", value)
                } else {
                    attributes[key] = String(value)
                }
            }
            if name == "manifest" || name == "uses-sdk" {
                if name == "manifest" { found = true }
                for key in ["package", "versionName", "versionCode", "minSdkVersion", "targetSdkVersion"] {
                    if let value = attributes[key] { info.append(AnalysisNode("\(key) · \(value)")) }
                }
            } else if let value = attributes["name"] {
                groups[name, default: []].append(AnalysisNode(value))
            }
        }
        guard found else { throw invalid }
        for key in keys {
            if let items = groups[key] { info.append(AnalysisNode("\(key) (\(items.count))", items)) }
        }
        return info
    }
}
