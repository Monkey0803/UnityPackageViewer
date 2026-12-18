import Foundation

struct AnalysisNode: Sendable, Identifiable {
    let id = UUID()
    let label: String
    let children: [AnalysisNode]?
    let target: String?

    init(_ label: String, _ children: [AnalysisNode] = [], target: String? = nil) {
        self.label = label
        self.children = children.isEmpty ? nil : children
        self.target = target
    }
}

extension Archive {
    func analysis(for item: Resource) -> [AnalysisNode] {
        guard let slice = item.asset, !Task.isCancelled else { return [] }
        let image = binaryImage(slice)
        if image.recognized {
            do { return try image.analyze() }
            catch {
                if format == .binary { return [AnalysisNode("无法解析二进制文件，请切换到内容查看原始字节")] }
                return []
            }
        }
        guard slice.size <= 8 << 20 else { return [] }
        if item.name == "AndroidManifest.xml" {
            return (try? Manifest(data: read(slice)).analyze()) ?? []
        }
        if item.name == "Info.plist",
            let info = try? PropertyListSerialization.propertyList(
                from: read(slice), options: [], format: nil) as? [String: Any]
        {
            let keys = [
                "CFBundleDisplayName", "CFBundleName", "CFBundleIdentifier", "CFBundleShortVersionString",
                "CFBundleVersion", "MinimumOSVersion", "LSMinimumSystemVersion",
            ]
            var summary = keys.compactMap { key in info[key].map { AnalysisNode("\(key) · \($0)") } }
            let prefix = String(item.path.dropLast(item.name.count))
            if prefix.hasPrefix("Payload/"), prefix.hasSuffix(".app/") {
                for section in IOSConfiguration(info: info).plistSections where !section.items.isEmpty {
                    summary.append(AnalysisNode(section.title, section.items.map { AnalysisNode($0) }))
                }
            }
            var libraries = Set<String>()
            var targets = [String: String]()
            let executable = info["CFBundleExecutable"] as? String
            var executablePath: String?
            var entitlements = [AnalysisNode]()
            for entry in entries where entry.path.hasPrefix(prefix) {
                if Task.isCancelled { return [] }
                let path = String(entry.path.dropFirst(prefix.count))
                if let executable, !entry.folder, path == executable || path == "MacOS/" + executable {
                    executablePath = entry.path
                }
                if let range = path.range(of: ".framework/") {
                    let library = String(path[..<range.upperBound].dropLast())
                    libraries.insert(library)
                    let file = ((library as NSString).lastPathComponent as NSString).deletingPathExtension
                    let relative = path[range.upperBound...].split(separator: "/")
                    if !entry.folder, entry.name == file,
                       relative.count == 1 || (relative.count == 3 && relative.first == "Versions") {
                        if relative.count == 1 || targets[library] == nil { targets[library] = entry.path }
                    }
                } else if path.hasSuffix(".framework") || path.hasSuffix(".dylib") {
                    libraries.insert(path)
                    if !entry.folder { targets[path] = entry.path }
                }
                if path.hasSuffix(".entitlements") { entitlements.append(AnalysisNode(path, target: entry.path)) }
            }
            if let executablePath, let executable {
                summary.append(AnalysisNode("可执行文件 · " + executable, target: executablePath))
            }
            if !libraries.isEmpty {
                summary.append(
                    AnalysisNode(
                        "Frameworks / dylibs (\(libraries.count))",
                        libraries.sorted().map { AnalysisNode($0, target: targets[$0]) }))
            }
            if !entitlements.isEmpty { summary.append(AnalysisNode("Entitlements", entitlements)) }
            return summary
        }
        guard ["prefab", "unity", "mat", "asset"].contains((item.name as NSString).pathExtension.lowercased()),
            let text = String(data: read(slice), encoding: .utf8), text.contains("--- !u!")
        else { return [] }
        var targets = [String: String]()
        if format == .unitypackage {
            for entry in entries { targets[entry.id] = entry.path }
        } else {
            let paths = Set(entries.map(\.path))
            for entry in entries where entry.path.hasSuffix(".meta") {
                if Task.isCancelled { return [] }
                guard let meta = entry.asset,
                    let guid = UnityDocument.guid(String(decoding: read(meta, maximum: 256), as: UTF8.self))
                else { continue }
                let path = String(entry.path.dropLast(5))
                if paths.contains(path) { targets[guid] = path }
            }
        }
        return UnityDocument.tree(text, targets: targets)
    }
}

enum UnityDocument {
    struct Object {
        let id: String
        let type: String
        var name = ""
        var owner = ""
        var father = ""
        var properties = [AnalysisNode]()
    }

    static func guid(_ line: String) -> String? {
        guard let range = line.range(of: "guid:") else { return nil }
        let token = line[range.upperBound...].drop(while: { $0.isWhitespace }).prefix(while: { $0.isHexDigit })
        return token.count == 32 ? token.lowercased() : nil
    }

    static func tree(_ text: String, targets: [String: String]) -> [AnalysisNode] {
        var objects = [Object]()
        var next: String?
        var lines = 0
        for raw in text.split(maxSplits: 100_000, whereSeparator: \.isNewline) {
            lines += 1
            guard lines <= 100_000, !Task.isCancelled else { return [] }
            if raw.hasPrefix("--- !u!") {
                guard let key = raw.split(separator: "&").last?.split(separator: " ").first,
                    let id = Int64(key)
                else { return [] }
                next = String(id)
            } else if let id = next {
                objects.append(Object(id: id, type: String(raw.dropLast())))
                next = nil
            } else if !objects.isEmpty {
                let i = objects.count - 1
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("m_Name:") {
                    objects[i].name = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
                }
                if let marker = line.range(of: "fileID:") {
                    let id = String(
                        line[marker.upperBound...].drop(while: { $0.isWhitespace })
                            .prefix(while: { $0.isNumber || $0 == "-" }))
                    if line.hasPrefix("m_GameObject:") { objects[i].owner = id }
                    if line.hasPrefix("m_Father:") { objects[i].father = id }
                }
                objects[i].properties.append(AnalysisNode(String(raw), target: guid(line).flatMap { targets[$0] }))
            }
        }
        let games = objects.filter { $0.type == "GameObject" }
        let ids = Set(games.map(\.id))
        guard Set(objects.map(\.id)).count == objects.count else { return [] }
        let components = Dictionary(grouping: objects.filter { $0.type != "GameObject" }, by: \.owner)
        let transforms = objects.filter { ["Transform", "RectTransform"].contains($0.type) }
        let owners = Dictionary(uniqueKeysWithValues: transforms.map { ($0.id, $0.owner) })
        var parents = [String: String]()
        for transform in transforms {
            if let parent = owners[transform.father], ids.contains(parent) { parents[transform.owner] = parent }
        }
        let children = Dictionary(grouping: games) { parents[$0.id] ?? "" }
        var visited = Set<String>()
        func component(_ object: Object) -> AnalysisNode {
            AnalysisNode("\(object.type) \(object.name) · \(object.id)", object.properties)
        }
        func game(_ object: Object, depth: Int) -> AnalysisNode? {
            guard depth < 96, visited.insert(object.id).inserted else { return nil }
            var nodes = [component(object)]
            nodes += (components[object.id] ?? []).map(component)
            nodes += (children[object.id] ?? []).compactMap { game($0, depth: depth + 1) }
            return AnalysisNode(object.name.isEmpty ? object.id : object.name, nodes)
        }
        var roots = (children[""] ?? []).compactMap { game($0, depth: 0) }
        // Keep orphan and cyclic objects inspectable without recursively following cycles.
        for object in games {
            if let root = game(object, depth: 0) { roots.append(root) }
        }
        roots += objects.filter { $0.type != "GameObject" && !ids.contains($0.owner) }.map(component)
        return roots
    }
}
