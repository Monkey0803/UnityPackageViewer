import Foundation
import UniformTypeIdentifiers

enum ViewerFile {
    static let binaryExtensions = ["dylib", "so", "macho"]
    static var types: [UTType] {
        ArchiveFormat.types + SigningDocument.types + binaryExtensions.compactMap { UTType(filenameExtension: $0) }
            + [UTType("public.unix-executable")].compactMap { $0 }
    }

    static func binaryCandidate(_ url: URL) -> Bool {
        url.pathExtension.isEmpty || binaryExtensions.contains(url.pathExtension.lowercased()) ||
            url.lastPathComponent.range(of: #"\.so(?:\.[0-9]+)+$"#, options: .regularExpression) != nil
    }

    static func accepts(_ url: URL) -> Bool {
        url.isFileURL && !url.hasDirectoryPath && (ArchiveFormat.detect(url.lastPathComponent) != nil ||
            SigningDocument.supports(url.lastPathComponent) || binaryCandidate(url))
    }
}

enum ArchiveFormat: String, CaseIterable, Sendable {
    case unitypackage, tar, tgz, zip, aar, jar, apk, aab, ipa, pkg, binary
    #if !QUICK_LOOK
    case dmg
    #endif

    static func detect(_ name: String) -> Self? {
        let lower = name.lowercased()
        if lower.hasSuffix(".tar.gz") { return .tgz }
        let kind = Self(rawValue: (lower as NSString).pathExtension)
        return kind == .binary ? nil : kind
    }

    static var types: [UTType] {
        (allCases.filter { $0 != .binary }.map(\.rawValue) + ["gz"]).compactMap { UTType(filenameExtension: $0) }
    }
}

// One budget covers the outer archive and every expanded installer component.
final class ArchiveIndex {
    let output: FileHandle
    let limit: Int
    var offset = 0
    var entries = [Resource]()
    var skipped = 0
    var unexpanded = 0
    private var count = 0

    init(cache: URL, limit: Int) throws {
        output = try Archive.createCache(cache)
        self.limit = limit
    }

    func countEntry() throws {
        count += 1
        guard count <= Archive.maxEntries else { throw ViewerError("归档条目超过上限") }
    }

    func append(_ path: String, start: Int? = nil) {
        entries.append(Resource(id: path, path: path, asset: start.map { Slice(offset: $0, size: offset - $0) },
                                meta: nil, thumbnail: nil))
    }

    func copyFile(_ file: FileHandle, path: String) throws {
        let start = offset
        while true {
            try Task.checkCancellation()
            guard let chunk = try file.read(upToCount: 128 << 10), !chunk.isEmpty else { break }
            guard chunk.count <= limit - offset else { throw ViewerError("解压大小超出限制") }
            try output.write(contentsOf: chunk)
            offset += chunk.count
        }
        append(path, start: start)
    }
}

enum ArchiveReader {
    static func read(_ url: URL, format: ArchiveFormat, cache: URL, limit: Int) throws
        -> (entries: [Resource], skipped: Int, unexpanded: Int)
    {
        let index = try ArchiveIndex(cache: cache, limit: limit)
        defer { try? index.output.close() }
        switch format {
        case .binary:
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard let header = try file.read(upToCount: 8), BinaryImage(header).recognized else {
                throw ViewerError("未识别到 Mach-O 或 ELF 文件头")
            }
            try Archive.validate(url.lastPathComponent)
            try file.seek(toOffset: 0)
            try index.copyFile(file, path: url.lastPathComponent)
        #if !QUICK_LOOK
        case .dmg: try DiskImageReader.read(url, into: index)
        #endif
        case .pkg: try readContainer(url, kind: .xar, into: index)
        case .tar: try readContainer(url, kind: .tar, into: index)
        case .tgz: try readContainer(url, kind: .tgz, into: index)
        default: try readContainer(url, kind: .zip, into: index)
        }
        if index.skipped > 0 && index.entries.allSatisfy(\.folder) {
            throw ViewerError("归档中没有可读取的普通文件，已跳过 \(index.skipped) 个链接或特殊文件")
        }
        return (try Archive.checked(index.entries), index.skipped, index.unexpanded)
    }

    private enum Container { case tar, tgz, zip, xar, cpio }
    private static let invalid = ViewerError("归档损坏、格式不匹配或压缩方式不受支持")

    private static func readContainer(_ url: URL, kind: Container, into index: ArchiveIndex,
                                      prefix: String = "") throws {
        guard let reader = archive_read_new() else { throw invalid }
        defer { archive_read_free(reader) }
        switch kind {
        case .tar, .tgz:
            guard archive_read_support_format_tar(reader) == 0 else { throw invalid }
            if kind == .tgz, archive_read_support_filter_gzip(reader) != 0 { throw invalid }
        case .zip:
            guard archive_read_support_format_zip_seekable(reader) == 0 else { throw invalid }
        case .xar:
            guard archive_read_support_format_xar(reader) == 0 else { throw invalid }
        case .cpio:
            guard archive_read_support_format_cpio(reader) == 0,
                  archive_read_support_filter_gzip(reader) == 0,
                  archive_read_support_filter_xz(reader) == 0 else { throw invalid }
        }
        guard archive_read_open_filename(reader, url.path, 65536) == 0 else {
            if kind == .cpio {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                try index.copyFile(file, path: prefix)
                index.unexpanded += 1
                return
            }
            throw invalid
        }
        if kind != .cpio, archive_filter_code(reader, 0) != (kind == .tgz ? 1 : 0) { throw invalid }
        if kind == .cpio { index.append(prefix) }
        var buffer = Data(count: 128 << 10)
        while true {
            try Task.checkCancellation()
            var entry: OpaquePointer?
            let status = archive_read_next_header(reader, &entry)
            if status == 1 { break }
            guard status == 0, let entry else { throw invalid }
            try index.countEntry()
            guard archive_entry_is_encrypted(entry) == 0 else { throw ViewerError("不支持加密归档") }
            let type = archive_entry_filetype(entry)
            let folder = type == S_IFDIR
            guard let raw = archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry),
                var path = String(validatingCString: raw)
            else { throw ViewerError("文件名编码无效") }
            if path.hasPrefix("./") { path.removeFirst(2) }
            if folder && (path == "." || path.isEmpty) { continue }
            if folder && path.hasSuffix("/") { path.removeLast() }
            if kind == .xar { path = componentPath(path) }
            try Archive.validate(path)
            if !prefix.isEmpty {
                path = prefix + "/" + path
                try Archive.validate(path)
            }
            guard folder || type == S_IFREG, archive_entry_hardlink(entry) == nil,
                archive_entry_symlink(entry) == nil
            else {
                guard kind != .tar && kind != .tgz else { throw ViewerError("不支持链接或特殊文件") }
                index.skipped += 1
                continue
            }
            if folder {
                index.append(path)
            } else if kind == .xar && ["Payload", "Scripts"].contains((path as NSString).lastPathComponent) {
                let temp = Archive.temporaryURL()
                let file = try Archive.createCache(temp)
                defer { try? file.close(); try? FileManager.default.removeItem(at: temp) }
                _ = try stream(reader, to: file, buffer: &buffer, limit: index.limit - index.offset)
                try file.close()
                try readContainer(temp, kind: .cpio, into: index, prefix: path)
            } else {
                let start = index.offset
                index.offset += try stream(reader, to: index.output, buffer: &buffer, limit: index.limit - start)
                index.append(path, start: start)
            }
        }
    }

    // Some system XAR readers concatenate the component path with itself.
    private static func componentPath(_ path: String) -> String {
        let half = String(path.prefix(path.count / 2))
        if half.contains(".pkg/"), half + half == path { return half }
        return path
    }

    private static func stream(_ reader: OpaquePointer, to output: FileHandle,
                               buffer: inout Data, limit: Int) throws -> Int {
        var size = 0
        while true {
            try Task.checkCancellation()
            let n = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
            if n == 0 { return size }
            guard n > 0 else { throw invalid }
            guard n <= limit - size else { throw ViewerError("解压大小超出限制") }
            try output.write(contentsOf: buffer.prefix(n))
            size += n
        }
    }
}
