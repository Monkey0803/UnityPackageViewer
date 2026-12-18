import Foundation

// Read only the UDIF trailer and bounded block map. No mount or decompression.
struct DiskImageSummary: Sendable {
    struct Partition: Sendable {
        let name: String
        let bytes: Int
    }

    let name: String
    private(set) var fileSize: Int?
    private(set) var capacity: Int?
    private(set) var compression = [String]()
    private(set) var partitions = [Partition]()
    private(set) var notice: String?
    private static let metadataLimit = 8 << 20
    private static let invalid = ViewerError("镜像元数据损坏或格式不受支持。")

    static func load(_ url: URL) throws -> Self {
        var summary = Self(name: url.lastPathComponent)
        do {
            try Task.checkCancellation()
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let size = try file.seekToEnd()
            summary.fileSize = Int(exactly: size)
            try file.seek(toOffset: 0)
            let header = try file.read(upToCount: 8)
            if header == Data("encrcdsa".utf8) {
                summary.notice = "加密镜像，无法读取分区信息。"
                return summary
            }
            guard size >= 512 else { throw invalid }
            try file.seek(toOffset: size - 512)
            guard let trailer = try file.read(upToCount: 512), trailer.count == 512 else { throw invalid }
            if trailer.suffix(8) == Data("cdsaencr".utf8) {
                summary.notice = "加密镜像，无法读取分区信息。"
                return summary
            }
            guard trailer.starts(with: "koly".utf8), trailer.uint32(8) == 512 else { throw invalid }
            summary.capacity = try bytes(trailer.uint64(492))
            let offset = trailer.uint64(216)
            let length = trailer.uint64(224)
            guard offset <= size - 512, length > 0, length <= size - 512 - offset else { throw invalid }
            guard length <= metadataLimit else { throw ViewerError("镜像元数据超过 8 MiB，已省略分区详情。") }
            try Task.checkCancellation()
            try file.seek(toOffset: offset)
            guard let data = try file.read(upToCount: Int(length)), data.count == length else { throw invalid }
            try summary.parse(data)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            summary.notice = (error as? ViewerError)?.message ?? "无法读取镜像信息。"
        }
        try Task.checkCancellation()
        return summary
    }

    private static func bytes(_ sectors: UInt64) throws -> Int {
        guard sectors <= UInt64(Int.max / 512) else { throw invalid }
        return Int(sectors) * 512
    }

    private mutating func parse(_ data: Data) throws {
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let root = plist as? [String: Any], let fork = root["resource-fork"] as? [String: Any],
              let blocks = fork["blkx"] as? [[String: Any]], !blocks.isEmpty, blocks.count <= 4096 else {
            throw Self.invalid
        }
        var codecs = Set<String>()
        var raw = false
        var rows = [Partition]()
        // mish header is 204 bytes, followed by 40-byte run descriptors.
        for block in blocks {
            try Task.checkCancellation()
            guard let map = block["Data"] as? Data, map.count >= 204, map.starts(with: "mish".utf8) else {
                throw Self.invalid
            }
            let runs = Int(map.uint32(200))
            guard runs <= (map.count - 204) / 40 else { throw Self.invalid }
            for i in 0..<runs {
                if i % 1024 == 0 { try Task.checkCancellation() }
                switch map.uint32(204 + i * 40) {
                case 0, 2, 0x7ffffffe, 0xffffffff: continue
                case 1: raw = true
                case 0x80000004: codecs.insert("ADC")
                case 0x80000005: codecs.insert("zlib")
                case 0x80000006: codecs.insert("bzip2")
                case 0x80000007: codecs.insert("LZFSE")
                case 0x80000008: codecs.insert("LZMA")
                default: codecs.insert("未知编码")
                }
            }
            let label = ["CFName", "Name"].compactMap { block[$0] as? String }.first { !$0.isEmpty }
            let name = String((label ?? "分区 \(rows.count + 1)").prefix(200))
            if ["GPT Header", "GPT Partition Data", "Protective Master Boot Record"].contains(where: name.hasPrefix)
                || name.contains("Apple_Free") { continue }
            rows.append(Partition(name: name, bytes: try Self.bytes(map.uint64(16))))
        }
        compression = codecs.isEmpty && raw ? ["未压缩"] : codecs.sorted()
        partitions = rows
        if rows.isEmpty { notice = "未识别到数据分区。" }
    }
}

private extension Data {
    func uint32(_ offset: Int) -> UInt32 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian }
    }

    func uint64(_ offset: Int) -> UInt64 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self).bigEndian }
    }
}
