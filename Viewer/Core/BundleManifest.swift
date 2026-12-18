import Foundation

// AAPT2 Resources.proto. Keep nested messages as slices and skip unrelated fields.
private struct Proto {
    let data: Data
    static let invalid = ViewerError("Android Bundle 的 protobuf 结构无效或超出分析限制")

    private func scan(_ visit: (Int, UInt64?, Proto?) throws -> Bool) throws {
        var cursor = data.startIndex
        func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard cursor < data.endIndex else { throw Self.invalid }
                let byte = data[cursor]
                cursor += 1
                guard shift < 63 || byte <= 1 else { throw Self.invalid }
                value |= UInt64(byte & 127) << shift
                if byte < 128 { return value }
            }
            throw Self.invalid
        }
        var count = 0
        while cursor < data.endIndex {
            count += 1
            if count % 1024 == 0 { try Task.checkCancellation() }
            let tag = try varint()
            guard tag >= 8, tag <= UInt32.max, count <= 500_000 else { throw Self.invalid }
            let key = Int(tag >> 3)
            switch tag & 7 {
            case 0:
                if try visit(key, varint(), nil) { return }
            case 1, 5:
                cursor += tag & 7 == 1 ? 8 : 4
                guard cursor <= data.endIndex else { throw Self.invalid }
                if tag & 7 == 5 {
                    let bits = data[(cursor - 4)..<cursor].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                    if try visit(key, bits, nil) { return }
                }
            case 2:
                let size = try varint()
                guard size <= UInt64(data.endIndex - cursor) else { throw Self.invalid }
                let end = cursor + Int(size)
                if try visit(key, nil, Proto(data: data[cursor..<end])) { return }
                cursor = end
            default: throw Self.invalid
            }
        }
    }

    func number(_ key: Int) throws -> UInt64? {
        var result: UInt64?
        try scan { field, value, _ in
            guard field == key else { return false }
            result = value
            return true
        }
        return result
    }

    func each(_ key: Int, _ body: (Proto) throws -> Void) throws {
        try scan { field, _, child in
            if field == key, let child { try body(child) }
            return false
        }
    }

    func message(_ key: Int) throws -> Proto? {
        var result: Proto?
        try scan { field, _, child in
            guard field == key else { return false }
            result = child
            return true
        }
        return result
    }

    func string(_ key: Int) throws -> String? {
        guard let bytes = try message(key)?.data else { return nil }
        guard bytes.count <= 16_384, let text = String(data: bytes, encoding: .utf8) else { throw Self.invalid }
        return text
    }

    // Item may carry the only copy of the value after resource linking.
    func itemValue() throws -> String? {
        if let ref = try message(1) {
            if let id = try ref.number(2), id > 0, let value = UInt32(exactly: id) {
                return String(format: "@0x%08X", value)
            }
            if let name = try ref.string(3) { return "@" + name }
        }
        for key in 2...5 {
            if let value = try message(key)?.string(1) { return value }
        }
        if let primitive = try message(7) {
            if let value = try primitive.number(6) ?? primitive.number(7) { return String(value) }
            if let value = try primitive.number(8) { return value == 0 ? "false" : "true" }
            for key in [3, 9, 10, 11, 12] {
                if let value = try primitive.number(key), value <= UInt32.max {
                    return Manifest.typedValue(key == 3 ? 4 : 28, Int(value))
                }
            }
        }
        return nil
    }
}

extension Manifest {
    func bundleSummary(drawable: Bool = false) throws -> Summary {
        var result = Summary(drawable: drawable)
        var remaining = 100_000
        func read(_ node: Proto, depth: Int) throws {
            try Task.checkCancellation()
            remaining -= 1
            guard depth <= 64, remaining >= 0 else { throw Proto.invalid }
            var found = false
            try node.each(1) { element in
                guard !found, let name = try element.string(3), drawable || depth != 0 || name == "manifest" else {
                    throw Proto.invalid
                }
                found = true
                var attributes = [String: String]()
                try element.each(4) { attribute in
                    guard let key = try attribute.string(2) else { return }
                    if let uri = try attribute.string(1), !uri.isEmpty,
                       uri != "http://schemas.android.com/apk/res/android" { return }
                    let raw = try attribute.string(3)
                    if let raw, !raw.isEmpty, !raw.hasPrefix("@") {
                        attributes[key] = raw
                    } else {
                        attributes[key] = try attribute.message(6)?.itemValue() ?? raw
                    }
                }
                result.add(name, attributes, depth: depth)
                try element.each(5) { try read($0, depth: depth + 1) }
            }
            if depth == 0 && !found { throw Proto.invalid }
        }
        try read(Proto(data: data), depth: 0)
        return result
    }

    // ResourceTable → Package → Type → Entry → ConfigValue → Value → Item.
    func bundleString(_ reference: String) throws -> String? {
        var current = reference
        var seen = Set<String>()
        for _ in 0..<8 {
            try Task.checkCancellation()
            guard current.hasPrefix("@"), seen.insert(current).inserted else { return nil }
            let selected = try bundleValues(current, stringOnly: true).first
            guard let selected, selected.hasPrefix("@") else { return selected }
            current = selected
        }
        return nil
    }

    func bundleValues(_ current: String, stringOnly: Bool = false) throws -> [String] {
        let table = Proto(data: data)
        let id = current.hasPrefix("@0x") ? UInt32(current.dropFirst(3), radix: 16) : nil
        let name = current.dropFirst().split(separator: ":").last ?? ""
        let parts = name.split(separator: "/")
        guard id != nil || (parts.count == 2 && (!stringOnly || parts[0] == "string")) else { return [] }
        var values = [String]()
        var rank = 0
        try table.each(2) { package in
            if let id, try package.message(1)?.number(1) != UInt64(id >> 24) { return }
            try package.each(3) { type in
                guard rank < 3 else { return }
                if let id {
                    guard try type.message(1)?.number(1) == UInt64((id >> 16) & 255) else { return }
                } else if try type.string(2) != String(parts[0]) { return }
                try type.each(3) { entry in
                    guard rank < 3 else { return }
                    if let id {
                        guard let entryID = try entry.message(1),
                              try (entryID.number(1) ?? 0) == UInt64(id & 65535) else { return }
                    } else if try entry.string(2) != String(parts[1]) { return }
                    try entry.each(6) { config in
                        let qualifiers = try config.message(1)
                        let locale = try qualifiers?.string(3) ?? ""
                        let priority = (qualifiers?.data.isEmpty ?? true) ? 3 : (locale.isEmpty ? 2 : 1)
                        guard values.count < 64, !stringOnly || priority > rank, let value = try config.message(2)?.message(4)?.itemValue(),
                              !value.isEmpty else { return }
                        if stringOnly {
                            rank = priority
                            values = [value]
                        } else {
                            values.append(value)
                        }
                    }
                }
            }
        }
        return values
    }
}
