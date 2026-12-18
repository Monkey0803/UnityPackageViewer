import Foundation
import ImageIO

final class PropertyNode: Sendable {
    let key: String
    let type: String
    let value: String
    let children: [PropertyNode]?

    private let source: ArraySlice<UInt8>?
    var copyValue: String { source.map { String(decoding: $0, as: UTF8.self) } ?? value }

    init(key: String, type: String, value: String? = nil, children: [PropertyNode]? = nil,
         source: ArraySlice<UInt8>? = nil) {
        self.key = key
        self.type = type
        self.children = children
        self.value = value ?? Self.countText(children?.count ?? 0)
        self.source = source
    }

    init(_ key: String, _ object: Any) {
        source = nil
        self.key = key
        if let dict = object as? [String: Any] {
            type = "Dictionary"
            children = dict.sorted { $0.key < $1.key }.map { PropertyNode($0.key, $0.value) }
            value = Self.countText(dict.count)
        } else if let list = object as? [Any] {
            type = "Array"
            children = list.enumerated().map { PropertyNode("Item \($0.offset)", $0.element) }
            value = Self.countText(list.count)
        } else {
            children = nil
            switch object {
            case let data as Data:
                type = "Data"
                value = "\(data.count) B"
            case let date as Date:
                type = "Date"
                value = date.ISO8601Format()
            case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
                type = "Boolean"
                value = number.boolValue ? "YES" : "NO"
            case let number as NSNumber:
                type = "Number"
                value = number.stringValue
            default:
                type = "String"
                value = String(describing: object)
            }
        }
    }

    private static func countText(_ count: Int) -> String {
        count == 1 ? "(1 item)" : "(\(count) items)"
    }
}

enum Preview: Sendable {
    case signing(SigningDocument)
    case restricted(String)
    case text(String, formatted: String?, truncated: Bool)
    case table([[String]], String)
    case markdown(AttributedString, String)
    case plist(PropertyNode, String)
    case image(CGImage, Int, Int)
    case hex(String, Bool)

    static func thumbnail(_ source: CGImageSource, index: Int, maximum: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximum
        ] as CFDictionary)
    }

    static func load(_ archive: Archive, _ slice: Slice, name: String) -> Self {
        if SigningDocument.supports(name) {
            guard slice.size <= SigningDocument.limit else { return .restricted(SigningDocument.tooLarge.message) }
            do { return .signing(try SigningDocument.parse(archive.read(slice), name: name)) }
            catch { return .restricted(error.localizedDescription) }
        }
        let ext = (name as NSString).pathExtension.lowercased()
        if slice.size <= 64 << 20, ["png","jpg","jpeg","webp","gif","tif","tiff","heic","bmp","ico"].contains(ext),
           let source = CGImageSourceCreateWithData(archive.read(slice) as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = properties[kCGImagePropertyPixelWidth] as? Int,
           let h = properties[kCGImagePropertyPixelHeight] as? Int,
           let image = thumbnail(source, index: 0, maximum: 4096) {
            return .image(image, w, h)
        }
        let data = archive.read(slice, maximum: 1 << 20)
        if SigningDocument.containsPrivateKey(data) { return .restricted(SigningDocument.privateKey.message) }
        let truncated = data.count < slice.size
        if !truncated, ["plist","entitlements"].contains(ext),
           let value = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let xml = try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0) {
            return .plist(PropertyNode("Information Property List", value), String(decoding: xml, as: UTF8.self))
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
                    if !truncated, DocumentPreview.jsonExtensions.contains(ext),
                       let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed),
                       let pretty = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes,.fragmentsAllowed]) {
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
