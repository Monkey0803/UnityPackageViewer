import Foundation
import UniformTypeIdentifiers

enum ViewerFile {
    static var types: [UTType] { ArchiveFormat.types + SigningDocument.types }

    static func accepts(_ url: URL) -> Bool {
        url.isFileURL && !url.hasDirectoryPath && (ArchiveFormat.detect(url.lastPathComponent) != nil ||
            SigningDocument.supports(url.lastPathComponent))
    }
}

enum ArchiveFormat: String, CaseIterable, Sendable {
    case unitypackage, tar, tgz, zip, aar, jar, apk, aab, ipa

    static func detect(_ name: String) -> Self? {
        let lower = name.lowercased()
        if lower.hasSuffix(".tar.gz") { return .tgz }
        return Self(rawValue: (lower as NSString).pathExtension)
    }

    static var types: [UTType] {
        (allCases.map(\.rawValue) + ["gz"]).compactMap { UTType(filenameExtension: $0) }
    }
}

enum ArchiveReader {
    static func read(_ url: URL, format: ArchiveFormat, cache: URL, limit: Int) throws
        -> (entries: [Resource], skipped: Int)
    {
        let invalid = ViewerError("归档损坏、格式不匹配或压缩方式不受支持")
        guard let reader = archive_read_new() else { throw invalid }
        defer { archive_read_free(reader) }
        let isTar = format == .tar || format == .tgz
        if isTar {
            guard archive_read_support_format_tar(reader) == 0 else { throw invalid }
            if format == .tgz, archive_read_support_filter_gzip(reader) != 0 { throw invalid }
        } else {
            guard archive_read_support_format_zip_seekable(reader) == 0 else { throw invalid }
        }
        guard archive_read_open_filename(reader, url.path, 65536) == 0,
            archive_filter_code(reader, 0) == (format == .tgz ? 1 : 0)
        else { throw invalid }
        let output = try Archive.createCache(cache)
        defer { try? output.close() }
        var entries = [Resource]()
        var buffer = Data(count: 128 << 10)
        var offset = 0
        var count = 0
        var skipped = 0
        while true {
            try Task.checkCancellation()
            var entry: OpaquePointer?
            let status = archive_read_next_header(reader, &entry)
            if status == 1 { break }
            guard status == 0, let entry else { throw invalid }
            count += 1
            guard count <= Archive.maxEntries else { throw ViewerError("归档条目超过上限") }
            guard archive_entry_is_encrypted(entry) == 0 else { throw ViewerError("不支持加密归档") }
            let type = archive_entry_filetype(entry)
            let folder = type == S_IFDIR
            guard let raw = archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry),
                var path = String(validatingCString: raw)
            else { throw ViewerError("文件名编码无效") }
            if path.hasPrefix("./") { path.removeFirst(2) }
            if folder && (path == "." || path.isEmpty) { continue }
            if folder && path.hasSuffix("/") { path.removeLast() }
            try Archive.validate(path)
            guard folder || type == S_IFREG, archive_entry_hardlink(entry) == nil,
                archive_entry_symlink(entry) == nil
            else {
                guard !isTar else { throw ViewerError("不支持链接或特殊文件") }
                // The next header skips unread ZIP data. Never resolve or export a link.
                skipped += 1
                continue
            }
            let start = offset
            while !folder {
                try Task.checkCancellation()
                let n = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
                if n == 0 { break }
                guard n > 0 else { throw invalid }
                guard n <= limit - offset else { throw ViewerError("解压大小超出限制") }
                try output.write(contentsOf: buffer.prefix(n))
                offset += n
            }
            entries.append(
                Resource(
                    id: path, path: path, asset: folder ? nil : Slice(offset: start, size: offset - start),
                    meta: nil, thumbnail: nil))
        }
        if skipped > 0 && entries.allSatisfy(\.folder) {
            throw ViewerError("归档中没有可读取的普通文件，已跳过 \(skipped) 个链接或特殊文件")
        }
        return (try Archive.checked(entries), skipped)
    }
}
