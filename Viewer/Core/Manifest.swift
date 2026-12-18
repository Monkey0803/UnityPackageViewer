import Foundation

struct AndroidComponent: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case activity, alias = "activity-alias", service, receiver, provider

        var title: String { self == .alias ? "Activity Alias" : rawValue.capitalized }
    }

    let kind: Kind
    let rawName: String
    let rawTarget: String?
    let disabled: Bool
    var isLauncher = false
    var package: String?
    var module: String?

    var name: String { qualified(rawName) }
    var target: String? { rawTarget.map(qualified) }
    var displayName: String {
        name + (target.map { " → " + $0 } ?? "") + (disabled ? "（已声明禁用）" : "")
    }

    private func qualified(_ value: String) -> String {
        guard let package, !package.isEmpty, package.utf8.count <= 1024 else { return value }
        if value.hasPrefix(".") { return package + value }
        return value.contains(".") ? value : package + "." + value
    }
}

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

    private func strings(_ start: Int, _ header: Int, _ end: Int, only: Int? = nil) throws -> [String] {
        let count = try dword(start + 8)
        let utf8 = try dword(start + 16) & 256 != 0
        let base = try start + dword(start + 20)
        guard header >= 28, count <= 100_000, start + header + count * 4 <= base, base <= end else { throw invalid }
        var result = [String]()
        var total = 0
        let indices = only.map { $0..<($0 + 1) } ?? 0..<count
        guard indices.upperBound <= count else { throw invalid }
        for i in indices {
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
            guard only == nil || size <= 65536, total <= data.count, offset + size < end,
                let value = String(data: data[offset..<(offset + size)], encoding: utf8 ? .utf8 : .utf16LittleEndian)
            else { throw invalid }
            result.append(value)
        }
        return result
    }

    struct Summary {
        var drawable = false
        var elements = [(name: String, attributes: [String: String])]()
        var fields = [String: String]()
        var groups = [String: [String]]()

        var components = [AndroidComponent]()
        private var inApplication = false
        private var appDisabled = false
        private var inActivity = false
        private var inFilter = false
        private var hasMain = false
        private var hasLauncher = false

        init(drawable: Bool = false) { self.drawable = drawable }

        var permissions: Set<String> {
            Set((groups["uses-permission"] ?? []) + (groups["uses-permission-sdk-23"] ?? []) +
                (groups["uses-permission-sdk-m"] ?? []))
        }

        // All three XML readers supply the same zero-based element depth. Reset
        // state on siblings so filters, activities and <queries> never mix.
        mutating func add(_ name: String, _ attributes: [String: String], depth: Int) {
            if drawable {
                if elements.count < 257 { elements.append((name, attributes)) }
                return
            }
            if depth <= 1 { inApplication = name == "application" && depth == 1 }
            if depth <= 2 { inActivity = false }
            if depth <= 3 {
                inFilter = inActivity && depth == 3 && name == "intent-filter"
                hasMain = false
                hasLauncher = false
            }
            let disabled = attributes["enabled"] == "false" || attributes["enabled"] == "0"
            switch (depth, name) {
            case (0, "manifest"), (1, "uses-sdk"):
                for key in Manifest.fields { if let value = attributes[key] { fields[key] = value } }
            case (1, "application"):
                appDisabled = disabled
                for key in ["label", "icon", "roundIcon"] { fields[key] = attributes[key] }
            case (1, _) where Manifest.permissionKeys.contains(name):
                if let value = attributes["name"] { groups[name, default: []].append(value) }
            case (2, _) where inApplication:
                guard let kind = AndroidComponent.Kind(rawValue: name),
                      let value = attributes["name"], !value.isEmpty else { return }
                inActivity = kind == .activity || kind == .alias
                components.append(AndroidComponent(kind: kind, rawName: value,
                    rawTarget: kind == .alias ? attributes["targetActivity"] : nil,
                    disabled: appDisabled || disabled, package: fields["package"]))
            case (4, _) where inFilter:
                if name == "action", attributes["name"] == "android.intent.action.MAIN" { hasMain = true }
                if name == "category", attributes["name"] == "android.intent.category.LAUNCHER" { hasLauncher = true }
                if hasMain && hasLauncher { components[components.count - 1].isLauncher = true }
            default: break
            }
        }
    }

    private static let fields = ["package", "versionName", "versionCode", "minSdkVersion", "targetSdkVersion"]
    private static let permissionKeys = ["uses-permission", "uses-permission-sdk-23", "uses-permission-sdk-m"]
    private static let tags = Set(permissionKeys + AndroidComponent.Kind.allCases.map(\.rawValue) +
        ["application", "manifest", "uses-sdk", "intent-filter", "action", "category"])

    func analyze() throws -> [AnalysisNode] {
        let result = try summary()
        var info = Self.fields.compactMap { key in result.fields[key].map { AnalysisNode("\(key) · \($0)") } }
        if let label = result.fields["label"] { info.append(AnalysisNode("label · " + label)) }
        for key in Self.permissionKeys {
            if let items = result.groups[key] {
                info.append(AnalysisNode("\(key) (\(items.count))", items.map { AnalysisNode($0) }))
            }
        }
        let launchers = result.components.filter(\.isLauncher)
        if !launchers.isEmpty {
            info.append(AnalysisNode("Launcher Activity (\(launchers.count))", launchers.map { AnalysisNode($0.displayName) }))
        }
        for kind in AndroidComponent.Kind.allCases {
            let items = result.components.filter { $0.kind == kind }
            if !items.isEmpty {
                info.append(AnalysisNode("\(kind.rawValue) (\(items.count))", items.map { AnalysisNode($0.rawName) }))
            }
        }
        return info
    }

    func summary(drawable: Bool = false) throws -> Summary {
        if data.first != 3 {
            // XmlNode field 1 starts with 0x0a, which is also an XML line break.
            let first = data.first { ![9, 10, 13, 32].contains($0) }
            if first != 60 && !data.starts(with: [0xef, 0xbb, 0xbf]) { return try bundleSummary(drawable: drawable) }
            if data.starts(with: [0x0a, 0x3c]), let result = try? bundleSummary(drawable: drawable) { return result }
            guard !data.contains(0), String(data: data, encoding: .utf8) != nil,
                  data.range(of: Data("<!DOCTYPE".utf8)) == nil else { throw invalid }
            let parser = XMLParser(data: data)
            let reader = PlainManifest()
            reader.result.drawable = drawable
            parser.delegate = reader
            parser.externalEntityResolvingPolicy = .never
            guard parser.parse(), drawable || reader.found else { throw invalid }
            return reader.result
        }
        guard try word(0) == 3, try dword(4) == data.count else { throw invalid }
        var cursor = try word(2)
        var pool = [String]()
        var result = Summary(drawable: drawable)
        var found = false
        var depth = 0
        func string(_ index: Int) throws -> String {
            guard pool.indices.contains(index), pool[index].utf8.count <= 16384 else { throw invalid }
            return pool[index]
        }
        while cursor < data.count {
            let type = try word(cursor)
            let header = try word(cursor + 2)
            let end = try cursor + dword(cursor + 4)
            guard header >= 8, cursor + header <= end, end <= data.count else { throw invalid }
            defer { cursor = end }
            if type == 1 { pool = try strings(cursor, header, end) }
            if type == 0x103 {
                guard depth > 0 else { throw invalid }
                depth -= 1
                continue
            }
            guard type == 0x102 else { continue }
            defer { depth += 1 }
            let base = cursor + header
            guard base + 20 <= end else { throw invalid }
            let name = try string(dword(base + 4))
            guard drawable || Self.tags.contains(name) else {
                result.add(name, [:], depth: depth)
                continue
            }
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
                if raw != 0xffff_ffff && data[p + 15] != 1 {
                    attributes[key] = try string(raw)
                } else if data[p + 15] == 3 {
                    attributes[key] = try string(value)
                } else {
                    attributes[key] = Self.typedValue(Int(data[p + 15]), value)
                }
            }
            if depth == 0 && name == "manifest" { found = true }
            result.add(name, attributes, depth: depth)
        }
        guard drawable || found else { throw invalid }
        return result
    }
}

private final class PlainManifest: NSObject, XMLParserDelegate {
    var found = false
    var result = Manifest.Summary()
    private var depth = 0

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        if depth == 0 && name == "manifest" { found = true }
        var fields = attributes
        for (key, value) in attributes where key.hasPrefix("android:") {
            fields[String(key.dropFirst(8))] = value
        }
        result.add(name, fields, depth: depth)
        depth += 1
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
    }
}

extension Manifest {
    // Resolve a default-locale string in resources.arsc without expanding every resource.
    func resourceString(_ id: Int) throws -> String? {
        try resourceValues(id, stringOnly: true).first
    }

    static func typedValue(_ type: Int, _ value: Int) -> String {
        switch type {
        case 1: String(format: "@0x%08X", value)
        case 4: String(Float(bitPattern: UInt32(value)))
        case 28...31: String(format: "#%08X", value)
        default: String(value)
        }
    }

    func resourceValues(_ id: Int, stringOnly: Bool = false) throws -> [String] {
        var values = [String]()
        guard try word(0) == 2, try dword(4) == data.count else { throw invalid }
        var pool: (Int, Int, Int)?
        func find(_ start: Int, _ end: Int, package: Bool) throws {
            var p = start
            while p < end && values.count < (stringOnly ? 1 : 64) {
                try Task.checkCancellation()
                let kind = try word(p), header = try word(p + 2), next = try p + dword(p + 4)
                guard header >= 8, p + header <= next, next <= end else { throw invalid }
                defer { p = next }
                if !package {
                    if kind == 1 { pool = (p, header, next) }
                    if kind == 0x200, header >= 284, try dword(p + 8) == id >> 24 {
                        try find(p + header, next, package: true)
                    }
                    continue
                }
                guard kind == 0x201, header >= 32, Int(data[p + 8]) == (id >> 16) & 255,
                      try word(p + 28) == 0 else { continue }
                let flags = data[p + 9], count = try dword(p + 12), base = try p + dword(p + 16)
                let index = id & 65535, offsets = p + header
                guard count <= 65536, offsets + count * (flags & 2 == 0 ? 4 : 2) <= base,
                      base <= next else { throw invalid }
                let offset: Int
                if flags & 1 != 0 {
                    guard flags & 2 == 0,
                          let i = try (0..<count).first(where: { try word(offsets + 4 * $0) == index }) else { continue }
                    offset = try word(offsets + 4 * i + 2) * 4
                } else {
                    guard index < count else { continue }
                    if flags & 2 == 0 {
                        offset = try dword(offsets + index * 4)
                    } else {
                        let short = try word(offsets + index * 2)
                        guard short != 0xffff else { continue }
                        offset = short * 4
                    }
                }
                let entry = base + offset
                guard entry + 8 <= next else { continue }
                let mode = try word(entry + 2)
                guard mode & 1 == 0 else { continue }
                let value = try mode & 8 == 0 ? entry + word(entry) : entry
                guard value + 8 <= next else { continue }
                let type = Int(data[value + 3]), raw = try dword(value + 4)
                if type == 3, let pool {
                    if let text = try strings(pool.0, pool.1, pool.2, only: raw).first {
                        values.append(text)
                    }
                } else if !stringOnly && (type == 1 || (28...31).contains(type)) {
                    values.append(Self.typedValue(type, raw))
                }
            }
        }
        try find(word(2), data.count, package: false)
        return values
    }
}
