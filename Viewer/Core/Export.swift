import Foundation

enum Conflict: String, CaseIterable, Sendable {
    case keep = "保留两者", skip = "跳过", replace = "替换"
}

extension Archive {
    func selection(_ path: String?) -> [Resource] {
        guard let path else { return entries }
        return entries.filter { $0.path == path || $0.path.hasPrefix(path + "/") }
    }

    @discardableResult
    func export(_ items: [Resource], to root: URL, metadata: Bool, conflict: Conflict) throws -> Int {
        let fm = FileManager.default
        var written = 0
        var reserved = Set<String>()
        var folders = [String: URL]()
        func kind(_ url: URL) throws -> FileAttributeType? {
            do { return try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        }
        func directory(_ url: URL) throws {
            if try kind(url) == nil { try fm.createDirectory(at: url, withIntermediateDirectories: false) }
            guard try kind(url) == .typeDirectory else { throw ViewerError("无法写入目录：\(url.path)") }
        }
        func write(_ slice: Slice, to target: URL) throws {
            let temp = target.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard fd >= 0 else { throw ViewerError("无法创建导出文件") }
            defer { try? fm.removeItem(at: temp) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try copy(slice, to: handle)
            try handle.close()
            if conflict == .replace {
                guard rename(temp.path, target.path) == 0 else { throw ViewerError("无法替换文件") }
            } else { try fm.moveItem(at: temp, to: target) }
            written += 1
        }
        let root = root.resolvingSymlinksInPath()
        try directory(root)
        // Archive entries are sorted with each explicit directory before its children.
        for entry in items {
            try Task.checkCancellation()
            var parent = root
            var prefix = ""
            for part in entry.path.components(separatedBy: "/").dropLast() {
                prefix = prefix.isEmpty ? part : prefix + "/" + part
                parent = folders[prefix] ?? parent.appendingPathComponent(part)
                try directory(parent)
            }
            let original = parent.appendingPathComponent(entry.name)
            let meta = metadata ? entry.meta : nil
            var target = original
            var counter = 1
            while true {
                try Task.checkCancellation()
                let sidecar = target.appendingPathExtension("meta")
                var outputs: [(URL, Slice)] = []
                if let asset = entry.asset { outputs.append((target, asset)) }
                if let meta { outputs.append((sidecar, meta)) }
                let existing = try outputs.compactMap { try kind($0.0) }
                let duplicate = outputs.contains { reserved.contains($0.0.path.lowercased()) }
                let occupiedFolder = entry.folder && counter > 1 && ((try? kind(target)) != nil)
                if (existing.isEmpty && !duplicate && !occupiedFolder) || conflict == .replace {
                    guard !duplicate, existing.allSatisfy({ $0 == .typeRegular }),
                          !outputs.contains(where: { $0.0.standardizedFileURL.path.lowercased() == source.resolvingSymlinksInPath().path.lowercased() })
                    else { throw ViewerError("导出目标冲突，已停止写入") }
                    if entry.folder {
                        try directory(target)
                        folders[entry.path] = target
                    }
                    for (url, slice) in outputs {
                        try write(slice, to: url)
                        reserved.insert(url.path.lowercased())
                    }
                    break
                }
                if conflict == .skip {
                    if entry.folder { try directory(original) }
                    break
                }
                counter += 1
                let suffix = original.pathExtension
                let base = original.deletingPathExtension().lastPathComponent
                target = parent.appendingPathComponent("\(base) \(counter)" + (suffix.isEmpty ? "" : ".\(suffix)"))
                if entry.folder {
                    target = parent.appendingPathComponent("\(entry.name) \(counter)")
                }
            }
        }
        return written
    }
}
