import Foundation
import zlib

struct ViewerError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Slice: Sendable {
    let offset: Int
    let size: Int
}

struct Resource: Identifiable, Sendable {
    let id: String
    let path: String
    let asset: Slice?
    let meta: Slice?
    let thumbnail: Slice?
    var name: String { (path as NSString).lastPathComponent }
    var folder: Bool { asset == nil }
}

final class Archive: Sendable {
    let source: URL
    let entries: [Resource]
    private let data: Data

    init(_ source: URL, limit: Int = 16 << 30) throws {
        self.source = source
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try Self.inflate(source, to: cache, limit: limit)
            let bytes = try Data(contentsOf: cache, options: .alwaysMapped)
            // The mapping remains readable after unlink, even if the app exits abruptly.
            try FileManager.default.removeItem(at: cache)
            data = bytes
            entries = try Self.index(bytes)
        } catch {
            try? FileManager.default.removeItem(at: cache)
            throw error
        }
    }


    func read(_ slice: Slice, maximum: Int = .max) -> Data {
        data.subdata(in: slice.offset..<(slice.offset + min(maximum, slice.size)))
    }

    func copy(_ slice: Slice, to handle: FileHandle) throws {
        for start in stride(from: slice.offset, to: slice.offset + slice.size, by: 1 << 20) {
            try Task.checkCancellation()
            try handle.write(contentsOf: data[start..<min(start + (1 << 20), slice.offset + slice.size)])
        }
    }

    private static func inflate(_ source: URL, to cache: URL, limit: Int) throws {
        guard let input = gzopen(source.path, "rb") else { throw ViewerError("无法读取文件") }
        defer { gzclose(input) }
        guard gzdirect(input) == 0 else { throw ViewerError("文件不是 gzip 压缩包") }
        let fd = open(cache.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw ViewerError("无法创建临时文件") }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close() }
        var buffer = Data(count: 1 << 20)
        var total = 0
        while true {
            try Task.checkCancellation()
            let n = buffer.withUnsafeMutableBytes { gzread(input, $0.baseAddress, UInt32($0.count)) }
            var code: Int32 = 0
            _ = gzerror(input, &code)
            guard n >= 0, code == Z_OK else { throw ViewerError("压缩包损坏或不完整") }
            if n == 0 { break }
            total += Int(n)
            guard total <= limit else { throw ViewerError("解压大小超出限制") }
            try output.write(contentsOf: buffer.prefix(Int(n)))
        }
    }

    static func validate(_ path: String) throws {
        let parts = path.components(separatedBy: "/")
        guard path.utf8.count <= 4096, parts.count <= 128,
              path.filter({ $0 == "/" }).count == parts.count - 1,
              !path.contains("\\"), !path.contains(":"),
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 })
        else { throw ViewerError("包内存在不安全或过长的路径") }
    }

    private static func index(_ bytes: Data) throws -> [Resource] {
        var groups: [String: [String: Slice]] = [:]
        var cursor = 0
        var ended = false
        let invalid = ViewerError("TAR 目录损坏或格式不受支持")
        while cursor + 512 <= bytes.count {
            try Task.checkCancellation()
            let header = bytes[cursor..<(cursor+512)]
            if header.allSatisfy({ $0 == 0 }) { ended = true; break }
            func field(_ range: Range<Int>) -> String {
                String(decoding: bytes[(cursor+range.lowerBound)..<(cursor+range.upperBound)].prefix { $0 != 0 }, as: UTF8.self)
            }
            func octal(_ range: Range<Int>) -> Int? {
                Int(field(range).trimmingCharacters(in: .whitespaces), radix: 8)
            }
            let checksum = header.enumerated().reduce(0) {
                $0 + ((148..<156).contains($1.offset) ? 32 : Int($1.element))
            }
            guard octal(148..<156) == checksum, let size = octal(124..<136),
                  size >= 0, size <= bytes.count - cursor - 512 else { throw invalid }
            var name = field(0..<100)
            let prefix = field(345..<500)
            if !prefix.isEmpty { name = prefix + "/" + name }
            let type = bytes[cursor+156]
            let slice = Slice(offset: cursor+512, size: size)
            cursor += 512 + ((size+511)/512)*512
            if name.hasPrefix("./") { name.removeFirst(2) }
            if type == 53 {
                if name.hasSuffix("/") { name.removeLast() }
                if name != "." && !name.isEmpty { try validate(name) }
                continue
            }
            guard type == 48 || type == 0 else { throw ViewerError("不支持链接或特殊 TAR 条目") }
            try validate(name)
            let parts = name.components(separatedBy: "/")
            guard parts.count == 2, parts[0].count == 32, parts[0].allSatisfy(\.isHexDigit),
                  ["asset","asset.meta","pathname","preview.png"].contains(parts[1]) else { continue }
            let id = parts[0].lowercased()
            guard groups[id]?[parts[1]] == nil, groups.count <= 100_000 else { throw invalid }
            groups[id, default: [:]][parts[1]] = slice
        }
        guard ended, !groups.isEmpty else { throw invalid }
        var paths = Set<String>()
        var files = Set<String>()
        var parents = Set<String>()
        var result = [Resource]()
        for (id, members) in groups {
            try Task.checkCancellation()
            guard let p = members["pathname"], p.size <= 4100,
                  let raw = String(data: bytes[p.offset..<(p.offset+p.size)], encoding: .utf8)
            else { throw ViewerError("资源缺少有效的 pathname") }
            let path = raw.trimmingCharacters(in: .newlines)
            try validate(path)
            let key = path.lowercased()
            guard paths.insert(key).inserted else { throw ViewerError("包内存在重复路径") }
            if members["asset"] == nil {
                guard let m = members["asset.meta"],
                      String(decoding: bytes[m.offset..<(m.offset+min(8192,m.size))], as: UTF8.self)
                        .contains("folderAsset: yes") else { throw ViewerError("资源缺少内容：\(path)") }
            } else { files.insert(key) }
            for i in key.indices where key[i] == "/" { parents.insert(String(key[..<i])) }
            result.append(Resource(id: id, path: path, asset: members["asset"],
                                   meta: members["asset.meta"], thumbnail: members["preview.png"]))
        }
        guard files.isDisjoint(with: parents) else { throw invalid }
        return result.sorted { $0.path < $1.path }
    }
}
