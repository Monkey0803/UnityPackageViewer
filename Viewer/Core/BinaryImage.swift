import Foundation

// Offsets are relative to this view, including for nested archives and universal slices.
// Data slices share the archive's immutable mapping. Never load executable code.
struct BinaryImage {
    private let data: Data
    private let little: Bool
    private static let invalid = ViewerError("二进制文件结构无效或超出分析限制")

    init(_ data: Data, little: Bool = false) {
        self.data = data
        self.little = little
    }

    private func bytes(_ offset: Int, _ length: Int) throws -> Data {
        guard offset >= 0, length >= 0, offset <= data.count, length <= data.count - offset else {
            throw Self.invalid
        }
        let start = data.startIndex + offset
        return data[start..<(start + length)]
    }

    private func number(_ offset: Int, _ width: Int = 4) throws -> Int {
        let raw = try bytes(offset, width)
        var value: UInt64 = 0
        for index in 0..<width {
            let position = little ? width - index - 1 : index
            value = (value << 8) | UInt64(raw[raw.startIndex + position])
        }
        guard let result = Int(exactly: value) else { throw Self.invalid }
        return result
    }

    private func string(_ offset: Int, end: Int) throws -> String {
        guard offset >= 0, offset < end, end <= data.count else { throw Self.invalid }
        let field = try bytes(offset, min(4096, end - offset))
        guard let zero = field.firstIndex(of: 0) else { throw Self.invalid }
        return String(decoding: field[..<zero], as: UTF8.self)
    }

    private enum Kind {
        case mach, fat, elf
    }

    private var kind: Kind? {
        switch try? number(0) {
        case 0xfeedface, 0xcefaedfe, 0xfeedfacf, 0xcffaedfe: return .mach
        case 0xcafebabe, 0xbebafeca, 0xcafebabf, 0xbfbafeca: return .fat
        case 0x7f454c46: return .elf
        default: return nil
        }
    }

    var recognized: Bool {
        // CAFEBABE is also the Java class signature. Its version occupies the slice count.
        if kind == .fat { return (try? universalHeader().count) != nil }
        return kind != nil
    }

    func architectures() throws -> [String] {
        switch kind {
        case .mach:
            let header = try machHeader()
            return [try Self.cpu(header.number(4), header.number(8))]
        case .fat:
            return try universalSlices().map { $0.0 }
        default: return []
        }
    }

    struct CodeSignature {
        var certificates = [CertificateInfo]()
        var entitlements = [String]()
        var capabilities: IOSCapabilities?
    }

    // Inspect the first Mach-O slice only. SuperBlob indexes and lengths are big endian.
    func codeSignature() throws -> CodeSignature? {
        let image = try kind == .fat ? universalSlices().first?.1 : self
        guard let image, image.kind == .mach else { return nil }
        var signature: BinaryImage?
        try image.commands(limit: 8192) { cmd, item, _ in
            guard cmd == 0x1d, signature == nil else { return }
            let size = try item.number(12)
            guard size <= SigningDocument.limit else { return }
            signature = BinaryImage(try image.bytes(item.number(8), size))
        }
        guard let blob = signature, try blob.number(0) == 0xfade0cc0 else { return nil }
        let count = try blob.number(8), size = try blob.number(4)
        guard count <= 64, size >= 12 + 8 * count, size <= blob.data.count else { throw Self.invalid }
        var result = CodeSignature()
        var seen = Set<Int>()
        for i in 0..<count {
            let slot = try blob.number(12 + 8 * i)
            guard [5, 0x10000].contains(slot), seen.insert(slot).inserted else { continue }
            let start = try blob.number(16 + 8 * i)
            let magic = try blob.number(start), length = try blob.number(start + 4)
            guard start >= 12 + 8 * count, length >= 8, start + length <= size else { throw Self.invalid }
            let payload = Data(try blob.bytes(start + 8, length - 8))
            if slot == 0x10000, magic == 0xfade0b01 {
                result.certificates = (try? SigningDocument.parse(payload, name: "signature.p7b").certificates) ?? []
            } else if slot == 5, magic == 0xfade7171,
                      let keys = try? PropertyListSerialization.propertyList(from: payload, format: nil) as? [String: Any] {
                result.entitlements = keys.keys.sorted()
                result.capabilities = IOSCapabilities(keys)
            }
        }
        return result
    }

    func analyze() throws -> [AnalysisNode] {
        try Task.checkCancellation()
        switch kind {
        case .mach: return try mach()
        case .fat: return try universal()
        case .elf: return try elf()
        case nil: return []
        }
    }
}

private extension BinaryImage {
    static func version(_ code: Int) -> String {
        "\(code >> 16).\((code >> 8) & 255).\(code & 255)"
    }

    static func cpu(_ type: Int, _ subtype: Int) -> String {
        let sub = subtype & 0xffffff
        switch type {
        case 7: return "i386"
        case 0x01000007: return sub == 8 ? "x86_64h" : "x86_64"
        case 12: return [6: "armv6", 9: "armv7", 11: "armv7s", 12: "armv7k"][sub] ?? "arm"
        case 0x0100000c: return [2: "arm64e", 3: "arm64.x1", 12: "arm64e.x1"][sub] ?? "arm64"
        case 0x0200000c: return "arm64_32"
        case 18: return "PowerPC"
        case 0x01000012: return "PowerPC 64"
        default: return "CPU \(type) / \(sub)"
        }
    }

    func universalHeader() throws -> (header: BinaryImage, count: Int, stride: Int) {
        let magic = try number(0)
        let wide = magic == 0xcafebabf || magic == 0xbfbafeca
        let header = BinaryImage(data, little: magic == 0xbebafeca || magic == 0xbfbafeca)
        let count = try header.number(4)
        guard (1...32).contains(count) else { throw Self.invalid }
        return (header, count, wide ? 32 : 20)
    }

    func universalSlices() throws -> [(String, BinaryImage)] {
        let (header, count, stride) = try universalHeader()
        let wide = stride == 32
        var slices = [(String, BinaryImage)]()
        var ranges = [Range<Int>]()
        for index in 0..<count {
            try Task.checkCancellation()
            let base = 8 + index * stride
            let offset = try header.number(base + 8, wide ? 8 : 4)
            let length = try header.number(base + (wide ? 16 : 12), wide ? 8 : 4)
            let image = BinaryImage(try bytes(offset, length))
            guard offset >= 8 + count * stride, image.kind == .mach else { throw Self.invalid }
            let sliceHeader = try image.machHeader()
            guard try sliceHeader.number(4) == header.number(base),
                  try sliceHeader.number(8) & 0xffffff == header.number(base + 4) & 0xffffff else { throw Self.invalid }
            let range = offset..<(offset + length)
            guard !ranges.contains(where: { $0.overlaps(range) }) else { throw Self.invalid }
            ranges.append(range)
            slices.append((try Self.cpu(header.number(base), header.number(base + 4)), image))
        }
        return slices
    }

    func universal() throws -> [AnalysisNode] {
        var budget = 8192
        let slices = try universalSlices().map { title, image in
            let info = try image.mach(limit: budget)
            budget -= info.count + info.reduce(0) { $0 + ($1.children?.count ?? 0) }
            guard budget >= 0 else { throw Self.invalid }
            return AnalysisNode(title, info)
        }
        return [AnalysisNode("Mach-O Universal · \(slices.count) 个架构")] + slices
    }

    func machHeader() throws -> BinaryImage {
        let magic = try number(0)
        return BinaryImage(data, little: magic == 0xcefaedfe || magic == 0xcffaedfe)
    }

    func commands(limit: Int, visit: (Int, BinaryImage, Int) throws -> Void) throws {
        let header = try machHeader()
        let wide = try header.number(0) == 0xfeedfacf
        let count = try header.number(16)
        let size = try header.number(20)
        guard count <= min(8192, limit), count <= size / 8 else { throw Self.invalid }
        let commands = BinaryImage(try bytes(wide ? 32 : 28, size), little: header.little)
        var offset = 0
        for _ in 0..<count {
            try Task.checkCancellation()
            let cmd = try commands.number(offset) & 0x7fffffff
            let length = try commands.number(offset + 4)
            guard length >= 8, length % 4 == 0 else { throw Self.invalid }
            let item = BinaryImage(try commands.bytes(offset, length), little: header.little)
            offset += length
            try visit(cmd, item, length)
        }
        guard offset == size else { throw Self.invalid }
    }

    func mach(limit: Int = 8192) throws -> [AnalysisNode] {
        let header = try machHeader()
        let wide = try header.number(0) == 0xfeedfacf
        let cpu = try Self.cpu(header.number(4), header.number(8))
        let type = try header.number(12)
        let name = [1: "目标文件", 2: "可执行文件", 6: "动态库", 8: "Bundle", 9: "动态库存根", 10: "dSYM"][type]
        var rows = [AnalysisNode("Mach-O · \(name ?? "类型 \(type)")"),
                    AnalysisNode("架构 · \(cpu) · \(wide ? 64 : 32) 位")]
        var dependencies = [AnalysisNode]()
        var paths = [AnalysisNode]()
        try commands(limit: limit) { cmd, item, length in
            switch cmd {
            case 0x32: // LC_BUILD_VERSION
                let platform = try item.number(8)
                let platforms = [1: "macOS", 2: "iOS", 3: "tvOS", 4: "watchOS", 6: "Mac Catalyst",
                                 7: "iOS 模拟器", 8: "tvOS 模拟器", 9: "watchOS 模拟器",
                                 11: "visionOS", 12: "visionOS 模拟器"]
                guard length >= 24, try item.number(20) <= (length - 24) / 8 else { throw Self.invalid }
                rows.append(try item.platformRow(platforms[platform] ?? "平台 \(platform)", at: 12))
            case 0x24, 0x25, 0x2f, 0x30:
                let platform = [0x24: "macOS", 0x25: "iOS", 0x2f: "tvOS", 0x30: "watchOS"][cmd] ?? ""
                rows.append(try item.platformRow(platform, at: 8))
            case 0x1b:
                let uuid = try item.bytes(8, 16).enumerated().map { index, byte in
                    ([4, 6, 8, 10].contains(index) ? "-" : "") + String(format: "%02X", byte)
                }.joined()
                rows.append(AnalysisNode("UUID · " + uuid))
            case 0x1c:
                let start = try item.number(8)
                guard start >= 12 else { throw Self.invalid }
                paths.append(AnalysisNode(try item.string(start, end: length)))
            case 0xc, 0xd, 0x18, 0x1f, 0x20, 0x23:
                let start = try item.number(8)
                guard start >= 24 else { throw Self.invalid }
                let path = try item.string(start, end: length)
                let current = try Self.version(item.number(16))
                let compatible = try Self.version(item.number(20))
                let versions = "当前 \(current) · 兼容 \(compatible)"
                if cmd == 0xd {
                    rows.append(AnalysisNode("安装名称 · " + path))
                    rows.append(AnalysisNode("库版本 · " + versions))
                } else {
                    var link = [0x18: "弱链接", 0x1f: "重导出", 0x20: "延迟加载", 0x23: "向上链接"][cmd]
                    if start == 28, try item.number(12) == 0x1a741800 {
                        let flags = try item.number(24)
                        if flags & 1 != 0 { link = "弱链接" }
                        else if flags & 2 != 0 { link = "重导出" }
                    }
                    let prefix = link.map { "[\($0)] " } ?? ""
                    dependencies.append(AnalysisNode(prefix + path + "\n" + versions))
                }
            default: break
            }
        }
        if !paths.isEmpty { rows.append(AnalysisNode("RPATH (\(paths.count))", paths)) }
        rows.append(AnalysisNode("依赖库 (\(dependencies.count))", dependencies))
        return rows
    }

    func platformRow(_ platform: String, at offset: Int) throws -> AnalysisNode {
        let minimum = try Self.version(number(offset))
        let sdk = try number(offset + 4)
        return AnalysisNode("最低系统 · \(platform) \(minimum) · SDK \(sdk == 0 ? "未标注" : Self.version(sdk))")
    }
}

private extension BinaryImage {
    struct LoadSegment {
        let address: Int
        let offset: Int
        let size: Int
    }

    func elf() throws -> [AnalysisNode] {
        let bits = try number(4, 1), order = try number(5, 1)
        guard (1...2).contains(bits), (1...2).contains(order), try number(6, 1) == 1 else { throw Self.invalid }
        let file = BinaryImage(data, little: order == 1)
        let wide = bits == 2, word = wide ? 8 : 4
        let type = try file.number(16, 2)
        guard type == 3 || type == 2, try file.number(20) == 1 else { throw Self.invalid }
        let machine = try file.number(18, 2)
        let cpu = [3: "x86", 40: "ARM 32 位", 62: "x86_64", 183: "arm64-v8a (AArch64)",
                   243: wide ? "riscv64" : "riscv32", 8: wide ? "MIPS64" : "MIPS"][machine]
        let table = try file.number(wide ? 32 : 28, word)
        let stride = try file.number(wide ? 54 : 42, 2)
        let count = try file.number(wide ? 56 : 44, 2)
        guard stride >= (wide ? 56 : 32), (1...1024).contains(count),
              table >= (wide ? 64 : 52), table <= data.count - count * stride else { throw Self.invalid }
        var loads = [LoadSegment]()
        var dynamic: BinaryImage?
        var notes = [AnalysisNode]()
        var noteBudget = 1 << 20
        var executable = type == 2
        for index in 0..<count {
            try Task.checkCancellation()
            let start = table + index * stride
            let tag = try file.number(start)
            if tag == 3 { executable = true } // PT_INTERP
            guard [1, 2, 4].contains(tag) else { continue }
            let offset = try file.number(start + word, word)
            let length = try file.number(start + 4 * word, word)
            let segment = BinaryImage(try bytes(offset, length), little: file.little)
            switch tag {
            case 1: // PT_LOAD maps virtual addresses back to on-disk offsets.
                loads.append(LoadSegment(address: try file.number(start + 2 * word, word), offset: offset, size: length))
            case 2:
                guard dynamic == nil else { throw Self.invalid }
                dynamic = segment
            default:
                guard length <= noteBudget else { continue }
                noteBudget -= length
                if let fields = try? segment.elfNotes() { notes += fields }
            }
        }
        guard !loads.isEmpty else { throw Self.invalid }
        var rows = [AnalysisNode("ELF\(word * 8) · \(executable ? "可执行文件" : "共享库")"),
                    AnalysisNode("架构 · \(cpu ?? "Machine \(machine)") · \(file.little ? "小端" : "大端")")]
        rows += notes
        if let dynamic { rows += try file.elfLibraries(dynamic, word: word, loads: loads) }
        else { rows.append(AnalysisNode("无动态段")) }
        return rows
    }

    func elfNotes() throws -> [AnalysisNode] {
        var rows = [AnalysisNode]()
        var index = 0
        while data.count - index >= 12, rows.count < 8 {
            try Task.checkCancellation()
            let n = try number(index), size = try number(index + 4), type = try number(index + 8)
            let start = index + 12 + ((n + 3) & ~3)
            guard start <= data.count, size <= data.count - start else { break }
            let owner = try bytes(index + 12, n)
            if type == 1, owner.elementsEqual("Android\0".utf8), size >= 4 {
                rows.append(AnalysisNode("Android 构建 API · \(try number(start))"))
                if size >= 132 {
                    let ndk = try string(start + 4, end: start + 68)
                    let build = try string(start + 68, end: start + 132)
                    if !ndk.isEmpty { rows.append(AnalysisNode("NDK · " + ndk + (build.isEmpty ? "" : " · " + build))) }
                }
            } else if type == 3, owner.elementsEqual("GNU\0".utf8), (1...64).contains(size) {
                let id = try bytes(start, size).map { String(format: "%02x", $0) }.joined()
                rows.append(AnalysisNode("Build ID · " + id))
            }
            index = start + ((size + 3) & ~3)
        }
        return rows
    }

    func elfLibraries(_ dynamic: BinaryImage, word: Int, loads: [LoadSegment]) throws -> [AnalysisNode] {
        var tags = [Int: Int]()
        var needed = [Int]()
        let count = dynamic.data.count / (2 * word)
        guard count <= 16384 else { throw Self.invalid }
        for index in 0..<count {
            try Task.checkCancellation()
            let base = index * 2 * word
            let tag = try dynamic.number(base, word)
            if tag == 0 { tags[0] = 0; break }
            guard [1, 5, 10, 14, 15, 29, 0x6ffffffc, 0x6ffffffd, 0x6ffffffe, 0x6fffffff].contains(tag) else { continue }
            let value = try dynamic.number(base + word, word)
            if tag == 1 { needed.append(value) } else { tags[tag] = value }
        }
        guard tags[0] != nil, needed.count <= 4096 else { throw Self.invalid }
        func mapped(_ address: Int) throws -> BinaryImage {
            for segment in loads where address >= segment.address {
                let delta = address - segment.address
                if delta < segment.size {
                    return BinaryImage(try bytes(segment.offset + delta, segment.size - delta), little: little)
                }
            }
            throw Self.invalid
        }
        guard let address = tags[5], let size = tags[10] else {
            guard needed.isEmpty, tags[14] == nil else { throw Self.invalid }
            return [AnalysisNode("依赖库 (0)")]
        }
        let strings = try mapped(address)
        func name(_ index: Int) throws -> String { try strings.string(index, end: size) }
        var rows = [AnalysisNode]()
        if let id = tags[14] { rows.append(AnalysisNode("SONAME · " + (try name(id)))) }
        if let path = tags[29] ?? tags[15] {
            rows.append(AnalysisNode((tags[29] == nil ? "RPATH · " : "RUNPATH · ") + (try name(path))))
        }
        let dependencies = try needed.map { AnalysisNode(try name($0)) }
        rows.append(AnalysisNode("依赖库 (\(dependencies.count))", dependencies))
        // GNU version definitions describe exported symbol sets, not an app release number.
        if let address = tags[0x6ffffffc], let count = tags[0x6ffffffd], (1...512).contains(count) {
            let table = try mapped(address)
            var definitions = [AnalysisNode]()
            var offset = 0
            for index in 0..<count {
                try Task.checkCancellation()
                let flags = try table.number(offset + 2, 2)
                if flags & 1 == 0 {
                    let aux = try offset + table.number(offset + 12)
                    definitions.append(AnalysisNode(try name(table.number(aux))))
                }
                if index + 1 < count { offset += try table.number(offset + 16) }
            }
            if !definitions.isEmpty {
                rows.append(AnalysisNode("导出符号版本 (\(definitions.count))", definitions))
            }
        }
        // DT_VERNEED and DT_VERNEEDNUM remain available even after section headers are stripped.
        if let address = tags[0x6ffffffe], let count = tags[0x6fffffff], (1...512).contains(count) {
            let table = try mapped(address)
            var versions = [AnalysisNode]()
            var offset = 0
            var budget = 2048
            for index in 0..<count {
                try Task.checkCancellation()
                let total = try table.number(offset + 2, 2)
                guard total <= budget else { throw Self.invalid }
                budget -= total
                let file = try name(table.number(offset + 4))
                var aux = try offset + table.number(offset + 8)
                var names = [String]()
                for i in 0..<total {
                    names.append(try name(table.number(aux + 8)))
                    if i + 1 < total { aux += try table.number(aux + 12) }
                }
                versions.append(AnalysisNode(file + " · " + names.joined(separator: ", ")))
                if index + 1 < count { offset += try table.number(offset + 12) }
            }
            rows.append(AnalysisNode("依赖符号版本 (\(versions.count))", versions))
        }
        return rows
    }
}

extension BinaryImage {
    // Static libraries often end up inside the app or UnityFramework. Inspect
    // only Objective-C class name sections, never arbitrary strings or code.
    func visitClassNames(budget: inout Int, visit: (String) -> Void) throws {
        if kind == .fat {
            for (_, image) in try universalSlices() {
                try image.visitClassNames(budget: &budget, visit: visit)
            }
            return
        }
        guard kind == .mach else { return }
        try commands(limit: 8192) { command, item, length in
            guard command == 1 || command == 0x19 else { return }
            let wide = command == 0x19
            let header = wide ? 72 : 56, stride = wide ? 80 : 68
            let count = try item.number(header - 8)
            guard length >= header, count <= 4096, count <= (length - header) / stride else { throw Self.invalid }
            for index in 0..<count {
                let base = header + index * stride
                guard try item.bytes(base, 16).elementsEqual("__objc_classname".utf8) else { continue }
                let size = try item.number(base + (wide ? 40 : 36), wide ? 8 : 4)
                let offset = try item.number(base + (wide ? 48 : 40))
                guard size <= budget else { throw Self.invalid }
                budget -= size
                let names = try bytes(offset, size)
                var start = names.startIndex
                for end in names.indices {
                    if end % 16384 == 0 { try Task.checkCancellation() }
                    guard names[end] == 0 else { continue }
                    if (4...96).contains(end - start) { visit(String(decoding: names[start..<end], as: UTF8.self)) }
                    start = end + 1
                }
            }
        }
    }

    // class_def → type_id → string_id → descriptor. References in the string
    // pool alone are not proof that the SDK is bundled.
    func visitDexClasses(budget: inout Int, visit: (String) -> Void) throws {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            func word(_ offset: Int) -> Int {
                Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            }
            var base = 0
            var headers = 0
            repeat {
                headers += 1
                try Task.checkCancellation()
                guard headers <= 128, bytes.count - base >= 112, bytes[base..<(base + 4)].elementsEqual("dex\n".utf8),
                      bytes[base + 7] == 0, word(base + 40) == 0x12345678 else { throw Self.invalid }
                let version = String(decoding: bytes[(base + 4)..<(base + 7)], as: UTF8.self)
                let header = version == "041" ? 120 : 112
                let size = word(base + 32)
                guard ["035", "037", "038", "039", "040", "041"].contains(version),
                      word(base + 36) == header, size >= header, size <= bytes.count - base else { throw Self.invalid }
                if header == 120 {
                    guard word(base + 112) == bytes.count, word(base + 116) == base else { throw Self.invalid }
                } else if size != bytes.count { throw Self.invalid }
                func table(_ field: Int, stride: Int) throws -> (count: Int, offset: Int) {
                    let count = word(base + field), offset = word(base + field + 4)
                    guard count == 0 || (offset >= base + header && offset + count * stride <= bytes.count) else {
                        throw Self.invalid
                    }
                    return (count, offset)
                }
                let strings = try table(56, stride: 4)
                let types = try table(64, stride: 4)
                let classes = try table(96, stride: 32)
                guard classes.count <= budget else { throw Self.invalid }
                budget -= classes.count
                for i in 0..<classes.count {
                    if i % 512 == 0 { try Task.checkCancellation() }
                    let type = word(classes.offset + i * 32)
                    guard type < types.count else { throw Self.invalid }
                    let string = word(types.offset + type * 4)
                    guard string < strings.count else { throw Self.invalid }
                    var cursor = word(strings.offset + string * 4)
                    guard cursor >= base + header else { throw Self.invalid }
                    // Skip the ULEB128 UTF-16 length. SDK namespaces are ASCII.
                    let start = cursor
                    repeat {
                        guard cursor < bytes.count, cursor - start < 5 else { throw Self.invalid }
                        cursor += 1
                    } while bytes[cursor - 1] >= 128
                    guard cursor < bytes.count, bytes[cursor] == 0x4c else { throw Self.invalid } // L
                    cursor += 1
                    let end = min(cursor + 240, bytes.count)
                    guard let stop = bytes[cursor..<end].firstIndex(of: 0), stop > cursor + 1,
                          bytes[stop - 1] == 59 else { continue }
                    visit(String(decoding: bytes[cursor..<(stop - 1)], as: UTF8.self))
                }
                base += size
            } while base < bytes.count
        }
    }
}
