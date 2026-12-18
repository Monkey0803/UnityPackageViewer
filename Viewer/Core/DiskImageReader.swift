import Foundation

enum DiskImageReader {
    static let mountPrefix = "PackLens-DMG-\(getpid())-"
    private static let disk = "/usr/sbin/diskutil"
    private static let hdi = "/usr/bin/hdiutil"
    private static let invalid = ViewerError("DMG 损坏或无法只读挂载")

    // Recover only our own dead processes' scratch files and private read-only mounts.
    // Never force an eject or recursively delete a directory during recovery.
    static func recoverInterruptedReads(in directory: URL = FileManager.default.temporaryDirectory) {
        let fm = FileManager.default
        guard let canonical = realpath(directory.path, nil) else { return }
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        var parent = stat()
        guard lstat(root.path, &parent) == 0 else { return }
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        var mounts = Set<String>()
        for name in names where name.hasPrefix("PackLens-") {
            let parts = name.split(separator: "-", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4, let pid = pid_t(parts[2]), pid > 0,
                  UUID(uuidString: String(parts[3])) != nil,
                  kill(pid, 0) == -1, errno == ESRCH else { continue }
            let url = root.appendingPathComponent(name, isDirectory: false)
            if parts[1] == "DMG" {
                if rmdir(url.path) != 0 { mounts.insert(url.path) }
            } else if parts[1] == "cache" {
                var info = stat()
                guard lstat(url.path, &info) == 0, info.st_uid == getuid(), info.st_dev == parent.st_dev else { continue }
                if info.st_mode & S_IFMT == S_IFREG {
                    unlink(url.path)
                } else if info.st_mode & S_IFMT == S_IFDIR,
                          let children = try? fm.contentsOfDirectory(atPath: url.path), children.count <= 1 {
                    if let file = children.first, ArchiveFormat.detect(file) != nil {
                        unlink(url.appendingPathComponent(file, isDirectory: false).path)
                    }
                    rmdir(url.path)
                }
            }
        }
        guard !mounts.isEmpty,
              let images = try? plist(hdi, ["info", "-plist"])["images"] as? [[String: Any]] else { return }
        for image in images {
            guard image["owner-uid"] as? UInt32 == getuid(), image["writeable"] as? Bool == false,
                  let entities = image["system-entities"] as? [[String: Any]] else { continue }
            let paths = entities.compactMap { $0["mount-point"] as? String }
            guard let first = paths.first,
                  let base = mounts.first(where: { path in
                      paths.allSatisfy { $0 == path || ($0 as NSString).deletingLastPathComponent == path }
                  }), (try? run(hdi, ["detach", first]).0) == 0 else { continue }
            for path in paths where path != base { rmdir(path) }
            rmdir(base)
        }
    }

    private static func run(_ tool: String, _ arguments: [String]) throws -> (Int32, Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data)
    }

    private static func plist(_ tool: String, _ args: [String]) throws -> [String: Any] {
        let (status, data) = try run(tool, args)
        guard status == 0, let result = try? PropertyListSerialization.propertyList(
            from: data, format: nil) as? [String: Any] else { throw invalid }
        return result
    }

    static func read(_ url: URL, into index: ArchiveIndex) throws {
        let encrypted = try plist(hdi, ["isencrypted", "-plist", url.path])
        guard encrypted["encrypted"] as? Bool == false else { throw ViewerError("暂不支持加密 DMG") }
        // diskutil --mountPoint accepts only one mountable volume. APFS containers
        // and multi-partition images need hdiutil's per-volume random directories.
        let info = try? plist(disk, ["image", "info", "--plist", url.path])
        let parts = info?["Partitions"] as? [[String: Any]] ?? []
        let modern = parts.compactMap { $0["content-hint"] as? String }
            .filter { !$0.hasSuffix("_partition_scheme") } == ["Apple_HFS"]
        // Foundation can shorten /private/var to /var, while diskutil reports real paths.
        guard let temp = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw invalid }
        defer { free(temp) }
        let root = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent(mountPrefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { rmdir(root.path) }
        try Task.checkCancellation()
        // Let attach finish even on cancellation so its device can always be detached.
        let result = try modern
            ? plist(disk, ["image", "attach", "--readOnly", "--nobrowse", "--mountOptions",
                           "noexec,nosuid,nodev", "--mountPoint", root.path, "--stdinpassphrase", "--plist", url.path])
            : plist(hdi, ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountrandom",
                          root.path, "-stdinpass", "-plist", url.path])
        guard let entities = result["system-entities"] as? [[String: Any]] else { throw invalid }
        let volumes = entities.compactMap { $0["mount-point"] as? String }.map { URL(fileURLWithPath: $0) }
        // Both tools may return an existing user mount. Never traverse or eject it.
        guard !volumes.isEmpty, volumes.allSatisfy({
            $0.path == root.path || $0.deletingLastPathComponent().path == root.path
        }) else { throw ViewerError("DMG 没有可读取的卷或已在其他位置挂载") }
        let devices = entities.compactMap { $0["dev-entry"] as? String }.map { ($0 as NSString).lastPathComponent }
        guard let device = devices.first(where: { $0.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil })
                ?? devices.first(where: { $0.range(of: #"^disk[0-9]+s[0-9]+$"#, options: .regularExpression) != nil })
        else { throw invalid }

        let readResult = Result { try readVolumes(volumes, into: index) }
        if (try? run(disk, ["eject", device]).0) != 0,
           (try? run(hdi, ["detach", "/dev/" + device, "-force"]).0) != 0 {
            throw ViewerError("无法自动卸载 DMG，请在磁盘工具中推出 \(device)")
        }
        for volume in volumes where volume.path != root.path { rmdir(volume.path) }
        try readResult.get()
        try Task.checkCancellation()
    }

    private static func readVolumes(_ volumes: [URL], into index: ArchiveIndex) throws {
        var names = Set<String>()
        for volume in volumes {
            let info = try volume.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeNameKey])
            guard info.volumeIsReadOnly == true else { throw invalid }
            var prefix = ""
            if volumes.count > 1 {
                let base = info.volumeName ?? "Volume"
                var name = base
                var number = 1
                while !names.insert(name.lowercased()).inserted {
                    number += 1
                    name = "\(base) \(number)"
                }
                try Archive.validate(name)
                try index.countEntry()
                index.append(name)
                prefix = name + "/"
            }
            var root = stat()
            guard lstat(volume.path, &root) == 0 else { throw invalid }
            try walk(volume, prefix: prefix, device: root.st_dev, into: index)
        }
    }

    private static func walk(_ directory: URL, prefix: String, device: dev_t, into index: ArchiveIndex) throws {
        try Task.checkCancellation()
        guard let dir = opendir(directory.path) else { throw invalid }
        defer { closedir(dir) }
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { throw invalid }
                return
            }
            let length = Int(entry.pointee.d_namlen)
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, {
                String(bytes: $0.prefix(length), encoding: .utf8)
            }) else { throw ViewerError("文件名编码无效") }
            if name == "." || name == ".." { continue }
            try index.countEntry()
            let child = directory.appendingPathComponent(name, isDirectory: false)
            let path = prefix + name
            try Archive.validate(path)
            var item = stat()
            guard lstat(child.path, &item) == 0 else { throw invalid }
            guard item.st_dev == device else { index.skipped += 1; continue }
            switch item.st_mode & S_IFMT {
            case S_IFDIR:
                index.append(path)
                try walk(child, prefix: path + "/", device: device, into: index)
            case S_IFREG where item.st_nlink == 1:
                guard item.st_size <= index.limit - index.offset else { throw ViewerError("解压大小超出限制") }
                let fd = open(child.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { throw ViewerError("无法读取镜像内文件 \(path)") }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? handle.close() }
                try index.copyFile(handle, path: path)
            default:
                index.skipped += 1
            }
        }
    }
}
