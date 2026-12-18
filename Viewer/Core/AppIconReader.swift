import AppKit
import ImageIO

// One reader per overview. Only indexed archive entries can supply icon bytes.
final class AppIconReader {
    private let archive: Archive
    private let files: [String: Slice]
    private var remaining = 32 << 20
    private var steps = 64
    private var bytesByPath = [String: Data]()
    private var lookups = 16
    private var table: Manifest?
    private var bundle = false
    private var cache = [String: [String]]()
    private var active = Set<String>()

    init(archive: Archive, files: [String: Slice]) {
        self.archive = archive
        self.files = files
    }

    private func data(_ path: String, limit: Int = 16 << 20) -> Data? {
        guard !Task.isCancelled, let slice = files[path], slice.size > 0, slice.size <= limit else { return nil }
        if let bytes = bytesByPath[path] { return bytes }
        guard bytesByPath.count < 32, slice.size <= remaining else { return nil }
        remaining -= slice.size
        let bytes = archive.read(slice)
        bytesByPath[path] = bytes
        return bytes
    }

    private func largest(_ paths: [String]) -> CGImage? {
        var best: CGImage?
        var seen = Set<String>()
        for path in paths where seen.insert(path).inserted {
            guard let bytes = data(path), let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let type = CGImageSourceGetType(source) as String?,
                  ["public.png", "org.webmproject.webp", "com.apple.icns"].contains(type) else { continue }
            // ImageIO handles Apple's optimized CgBI PNGs and individual ICNS representations.
            for i in 0..<min(32, CGImageSourceGetCount(source)) {
                guard let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
                      let w = props[kCGImagePropertyPixelWidth] as? Int,
                      let h = props[kCGImagePropertyPixelHeight] as? Int,
                      (1...4096).contains(w), (1...4096).contains(h),
                      max(w, h) > (best?.width ?? 0),
                      let image = Preview.thumbnail(source, index: i, maximum: 1024),
                      image.width > (best?.width ?? 0) else { continue }
                best = image
                if image.width == 1024 { return image }
            }
        }
        return best
    }

    func apple(_ info: [String: Any], prefix: String) -> CGImage? {
        var names = [String]()
        func collect(_ fields: [String: Any]) {
            names += (fields["CFBundleIconFiles"] as? [String] ?? []).prefix(32)
            for key in ["CFBundleIconFile", "CFBundleIconName"] {
                if let name = fields[key] as? String { names.append(name) }
            }
        }
        collect(info)
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            if let icons = info[key] as? [String: Any], let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] {
                collect(primary)
            }
        }
        names = names.filter { !$0.isEmpty && $0.utf8.count < 512 && !$0.contains("/") }
        if prefix.hasSuffix("Contents/") {
            return largest((names + ["AppIcon"]).map {
                prefix + "Resources/" + $0 + ($0.lowercased().hasSuffix(".icns") ? "" : ".icns")
            })
        }
        var paths = [String]()
        for name in names {
            let stem = name.lowercased().hasSuffix(".png") ? String(name.dropLast(4)) : name
            for scale in ["@3x", "@2x", ""] {
                for device in ["", "~ipad", "~iphone"] {
                    paths.append(prefix + stem + scale + device + ".png")
                }
            }
        }
        return largest(paths)
    }

    func android(_ references: [String], table: Manifest?, bundle: Bool) -> CGImage? {
        self.table = table
        self.bundle = bundle
        for reference in references {
            if let image = resolve(reference) { return image }
        }
        return nil
    }

    private func values(_ reference: String) -> [String] {
        guard reference.hasPrefix("@") else { return [reference] }
        if let cached = cache[reference] { return cached }
        guard lookups > 0, !Task.isCancelled else { return [] }
        lookups -= 1
        var result = [String]()
        if bundle {
            result = (try? table?.bundleValues(reference)) ?? []
        } else if reference.hasPrefix("@0x"), let id = UInt32(reference.dropFirst(3), radix: 16) {
            result = (try? table?.resourceValues(Int(id))) ?? []
        }
        if result.isEmpty {
            let parts = reference.dropFirst().split(separator: "/")
            if parts.count == 2, ["drawable", "mipmap"].contains(parts[0]) {
                let prefix = (bundle ? "base/res/" : "res/") + parts[0]
                for path in files.keys where path.hasPrefix(prefix + "-") || path.hasPrefix(prefix + "/") {
                    let file = (path as NSString).lastPathComponent
                    if (file as NSString).deletingPathExtension == parts[1] { result.append(path) }
                    if result.count == 64 { break }
                }
            }
        }
        cache[reference] = result
        return result
    }

    private func paths(_ values: [String], extensions: Set<String>) -> [String] {
        values.compactMap { value in
            let path = bundle && value.hasPrefix("res/") ? "base/" + value : value
            guard path.hasPrefix(bundle ? "base/res/" : "res/"),
                  extensions.contains((path as NSString).pathExtension.lowercased()) else { return nil }
            return path
        }
    }

    private func drawable(_ path: String) -> Manifest.Summary? {
        guard let bytes = data(path, limit: 512 << 10),
              let xml = try? Manifest(data: bytes).summary(drawable: true),
              xml.elements.count <= 256 else { return nil }
        return xml
    }

    private func resolve(_ reference: String, layer: Bool = false) -> CGImage? {
        guard steps > 0, active.count < 8, active.insert(reference).inserted else { return nil }
        defer { active.remove(reference) }
        steps -= 1
        let candidates = values(reference)
        for path in paths(candidates, extensions: ["xml"]) {
            guard let xml = drawable(path), let root = xml.elements.first else { continue }
            switch root.name {
            case "adaptive-icon":
                func part(_ name: String) -> CGImage? {
                    guard let ref = xml.elements.first(where: { $0.name == name })?.attributes["drawable"] else { return nil }
                    return resolve(ref, layer: true)
                }
                guard let background = part("background"), let foreground = part("foreground") else { continue }
                return Self.canvas { context, rect in
                    context.draw(background, in: rect)
                    context.draw(foreground, in: rect)
                }
            case "vector":
                if let image = vector(xml) { return image }
            case "bitmap":
                if let src = root.attributes["src"], let image = resolve(src, layer: layer) { return image }
            default: break
            }
        }
        if let image = largest(paths(candidates, extensions: ["png", "webp"])) { return image }
        for alias in candidates where alias.hasPrefix("@") {
            if let image = resolve(alias, layer: layer) { return image }
        }
        if layer, let color = candidates.compactMap(Self.color).first {
            return Self.canvas { context, rect in
                context.setFillColor(color)
                context.fill(rect)
            }
        }
        return nil
    }

    private static func canvas(_ draw: (CGContext, CGRect) -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(context, CGRect(x: 0, y: 0, width: 512, height: 512))
        return context.makeImage()
    }

    private static func color(_ text: String) -> CGColor? {
        guard text.first == "#", [7, 9].contains(text.count), let n = UInt32(text.dropFirst(), radix: 16) else { return nil }
        func channel(_ shift: Int) -> CGFloat { CGFloat((n >> shift) & 255) / 255 }
        return CGColor(red: channel(16), green: channel(8), blue: channel(0), alpha: text.count == 7 ? 1 : channel(24))
    }
}

// A small VectorDrawable subset. Reject unsupported geometry so a density-specific
// bitmap can be used instead of rendering a misleading partial icon.
private extension AppIconReader {
    func vector(_ xml: Manifest.Summary) -> CGImage? {
        let root = xml.elements[0].attributes
        guard let w = Double(root["viewportWidth"] ?? ""), let h = Double(root["viewportHeight"] ?? ""),
              (0.01...16384).contains(w), (0.01...16384).contains(h), xml.elements.count > 1 else { return nil }
        var valid = true
        var budget = 65536
        let result = Self.canvas { context, _ in
            context.translateBy(x: 0, y: 512)
            context.scaleBy(x: 512 / w, y: -512 / h)
            for (name, attributes) in xml.elements.dropFirst() {
                guard !Task.isCancelled, name == "path", let code = attributes["pathData"],
                      code.utf8.count <= budget, let path = Self.path(code),
                      attributes["fillColor"] != nil || attributes["strokeColor"] != nil else { valid = false; return }
                budget -= code.utf8.count
                if let fill = attributes["fillColor"] {
                    let paints = values(fill)
                    context.saveGState()
                    context.addPath(path)
                    context.clip(using: ["1", "evenOdd"].contains(attributes["fillType"] ?? "") ? .evenOdd : .winding)
                    defer { context.restoreGState() }
                    if let color = paints.compactMap(Self.color).first {
                        context.setFillColor(color)
                        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
                    } else {
                        guard let file = paths(paints, extensions: ["xml"]).first,
                              let gradient = drawable(file), gradient.elements.count == 1,
                              gradient.elements[0].name == "gradient",
                              Self.gradient(gradient.elements[0].attributes, in: context) else {
                            valid = false
                            return
                        }
                    }
                }
                if let stroke = attributes["strokeColor"] {
                    guard let color = values(stroke).compactMap(Self.color).first,
                          let width = Double(attributes["strokeWidth"] ?? ""), (0...16384).contains(width) else {
                        valid = false
                        return
                    }
                    context.setStrokeColor(color)
                    context.setLineWidth(width)
                    context.setLineCap(["1", "round"].contains(attributes["strokeLineCap"] ?? "") ? .round : .butt)
                    context.setLineJoin(["1", "round"].contains(attributes["strokeLineJoin"] ?? "") ? .round : .miter)
                    context.addPath(path)
                    context.strokePath()
                }
            }
        }
        return valid ? result : nil
    }

    static func gradient(_ fields: [String: String], in context: CGContext) -> Bool {
        func point(_ prefix: String) -> CGPoint? {
            guard let x = Double(fields[prefix + "X"] ?? "0"), let y = Double(fields[prefix + "Y"] ?? "0"),
                  abs(x) <= 16384, abs(y) <= 16384 else { return nil }
            return CGPoint(x: x, y: y)
        }
        guard ["0", "linear"].contains(fields["type"] ?? "0"), fields["centerColor"] == nil,
              let a = color(fields["startColor"] ?? ""), let b = color(fields["endColor"] ?? ""),
              let start = point("start"), let end = point("end"), start != end,
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: [a, b] as CFArray, locations: nil) else { return false }
        context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        return true
    }

    static func path(_ code: String) -> CGPath? {
        guard code.utf8.count <= 16384 else { return nil }
        let scanner = Scanner(string: code)
        scanner.charactersToBeSkipped = CharacterSet(charactersIn: " ,\t\r\n")
        let path = CGMutablePath()
        var command: Character = "M"
        var count = 0
        while !scanner.isAtEnd {
            count += 1
            guard count <= 4096 else { return nil }
            let position = scanner.currentIndex
            if let next = scanner.scanCharacter(), next.isLetter {
                command = next
            } else {
                scanner.currentIndex = position
            }
            let current = path.currentPoint
            let origin = command.isLowercase ? current : .zero
            func number() -> Double? {
                guard let n = scanner.scanDouble(), abs(n) <= 65536 else { return nil }
                return n
            }
            func point() -> CGPoint? {
                guard let x = number(), let y = number() else { return nil }
                return CGPoint(x: x + origin.x, y: y + origin.y)
            }
            switch command.uppercased() {
            case "M":
                guard let p = point() else { return nil }
                path.move(to: p)
                command = command == "m" ? "l" : "L"
            case "L":
                guard let p = point() else { return nil }
                path.addLine(to: p)
            case "H":
                guard let x = number() else { return nil }
                path.addLine(to: CGPoint(x: x + origin.x, y: current.y))
            case "V":
                guard let y = number() else { return nil }
                path.addLine(to: CGPoint(x: current.x, y: y + origin.y))
            case "Q":
                guard let control = point(), let p = point() else { return nil }
                path.addQuadCurve(to: p, control: control)
            case "C":
                guard let a = point(), let b = point(), let p = point() else { return nil }
                path.addCurve(to: p, control1: a, control2: b)
            case "Z":
                path.closeSubpath()
                command = "?"
            default: return nil
            }
        }
        return path.isEmpty ? nil : path
    }
}
