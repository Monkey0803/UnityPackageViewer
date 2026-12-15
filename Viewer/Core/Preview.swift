import Foundation
import ImageIO

struct PropertyNode: Identifiable, Sendable {
    let id = UUID()
    let label: String
    let children: [PropertyNode]?

    init(_ key: String, _ value: Any) {
        if let dict = value as? [String: Any] {
            label = "\(key)  ·  字典 (\(dict.count))"
            children = dict.keys.sorted().map { PropertyNode($0, dict[$0]!) }
        } else if let list = value as? [Any] {
            label = "\(key)  ·  数组 (\(list.count))"
            children = list.enumerated().map { PropertyNode("[\($0.offset)]", $0.element) }
        } else {
            if let data = value as? Data { label = "\(key)  ·  Data (\(data.count) B)" }
            else if CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() {
                label = "\(key)  ·  \((value as? Bool) == true ? "true" : "false")"
            } else { label = "\(key)  ·  \(value)" }
            children = nil
        }
    }
}

enum Preview: Sendable {
    case text(String, formatted: String?, truncated: Bool)
    case table([[String]], String)
    case markdown(AttributedString, String)
    case plist(PropertyNode, String)
    case image(CGImage, Int, Int)
    case hex(String, Bool)

    static func load(_ archive: Archive, _ slice: Slice, name: String) -> Self {
        let ext = (name as NSString).pathExtension.lowercased()
        if slice.size <= 64 << 20, ["png","jpg","jpeg","webp","gif","tif","tiff","heic","bmp","ico"].contains(ext),
           let source = CGImageSourceCreateWithData(archive.read(slice) as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = properties[kCGImagePropertyPixelWidth] as? Int,
           let h = properties[kCGImagePropertyPixelHeight] as? Int,
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096
           ] as CFDictionary) {
            return .image(image, w, h)
        }
        let data = archive.read(slice, maximum: 1 << 20)
        let truncated = data.count < slice.size
        if !truncated, ["plist","entitlements"].contains(ext),
           let value = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let xml = try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0) {
            return .plist(PropertyNode("Root", value), String(decoding: xml, as: UTF8.self))
        }
        if !data.contains(0) {
            for removed in 0...(truncated ? 3 : 0) {
                if let raw = String(data: data.dropLast(removed), encoding: .utf8) {
                    if !truncated, ["csv","tsv"].contains(ext),
                       let rows = DocumentPreview.rows(raw, separator: ext == "csv" ? "," : "\t") {
                        return .table(rows, raw)
                    }
                    if !truncated, ["md","markdown"].contains(ext), let rendered = DocumentPreview.markdown(raw) {
                        return .markdown(rendered, raw)
                    }
                    if DocumentPreview.jsonLinesExtensions.contains(ext) {
                        return .text(raw, formatted: DocumentPreview.jsonLines(raw, truncated: truncated),
                                     truncated: truncated)
                    }
                    if !truncated, ["json","asmdef","asmref"].contains(ext),
                       let json = try? JSONSerialization.jsonObject(with: data),
                       let pretty = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]) {
                        return .text(raw, formatted: String(decoding: pretty, as: UTF8.self), truncated: false)
                    }
                    return .text(raw, formatted: nil, truncated: truncated)
                }
            }
        }
        let count = min(data.count, 4096)
        let rows = stride(from: 0, to: count, by: 16).map { i in
            String(format: "%08X    ", i) + data[i..<min(i+16,count)].map { String(format: "%02X", $0) }.joined(separator: " ")
        }
        return .hex(rows.joined(separator: "\n"), count < slice.size)
    }
}
