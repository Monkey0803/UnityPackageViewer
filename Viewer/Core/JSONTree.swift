import Foundation

// Foundation validates the input. Index its original bytes to preserve duplicate keys,
// numeric literals and exact container contents without storing a copy at each depth.
struct JSONTree {
    private var input: ArraySlice<UInt8>
    private var remaining = 50_000
    private let decoder = JSONDecoder()

    static func parse(_ text: String, lines: Bool, truncated: Bool) throws -> PropertyNode {
        let bytes = Array(text.utf8)
        var parser = JSONTree(input: bytes[...])
        if !lines {
            guard !truncated else { throw ViewerError("JSON 未读取完整，请切换到原文") }
            _ = try JSONSerialization.jsonObject(with: Data(bytes), options: .fragmentsAllowed)
            return try parser.node("JSON", depth: 0)
        }
        var records = [PropertyNode]()
        var end = 0
        try DocumentPreview.visitRecords(bytes, truncated: truncated) { number, line, valid in
            let key = "第 \(number) 行"
            end = line.endIndex
            if valid {
                parser.input = line
                records.append(try parser.node(key, depth: 0))
            } else {
                try parser.reserveNode()
                records.append(PropertyNode(key: key, type: "无效 JSON", value: String(decoding: line, as: UTF8.self)))
            }
        }
        guard !records.isEmpty else { throw ViewerError("没有完整记录") }
        return PropertyNode(key: "JSONL", type: "记录", children: records, source: bytes[..<end])
    }

    private mutating func reserveNode() throws {
        try Task.checkCancellation()
        guard remaining > 0 else { throw ViewerError("树形浏览最多支持 50,000 个节点") }
        remaining -= 1
    }

    private mutating func skipWhitespace() {
        while let byte = input.first, byte <= 32 { input.removeFirst() }
    }

    private mutating func string() throws -> String {
        let start = input
        guard input.popFirst() == UInt8(ascii: "\"") else { throw ViewerError("无效的 JSON 字符串") }
        while let byte = input.popFirst() {
            if byte == UInt8(ascii: "\\") { _ = input.popFirst() }
            else if byte == UInt8(ascii: "\"") {
                return try decoder.decode(String.self, from: Data(start[..<input.startIndex]))
            }
        }
        throw ViewerError("JSON 字符串未结束")
    }

    private mutating func node(_ key: String, depth: Int) throws -> PropertyNode {
        try reserveNode()
        guard depth <= 128 else { throw ViewerError("树形浏览最多支持 128 层嵌套") }
        skipWhitespace()
        if input.starts(with: [0xef, 0xbb, 0xbf]) { input.removeFirst(3); skipWhitespace() }
        let start = input
        guard let first = input.first else { throw ViewerError("缺少 JSON 值") }
        switch first {
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            let object = first == UInt8(ascii: "{")
            let close = object ? UInt8(ascii: "}") : UInt8(ascii: "]")
            input.removeFirst()
            skipWhitespace()
            var children = [PropertyNode]()
            while input.first != close {
                let label = object ? try string() : "[\(children.count)]"
                if object {
                    skipWhitespace()
                    guard input.popFirst() == UInt8(ascii: ":") else { throw ViewerError("缺少字段分隔符") }
                }
                children.append(try node(label, depth: depth + 1))
                skipWhitespace()
                if input.first == close { break }
                guard input.popFirst() == UInt8(ascii: ",") else { throw ViewerError("缺少元素分隔符") }
                skipWhitespace()
            }
            input.removeFirst()
            return PropertyNode(key: key, type: object ? "Object" : "Array", children: children,
                                source: start[..<input.startIndex])
        case UInt8(ascii: "\""):
            return PropertyNode(key: key, type: "String", value: try string())
        default:
            while let byte = input.first, byte > 32, byte != UInt8(ascii: ","),
                  byte != UInt8(ascii: "]"), byte != UInt8(ascii: "}") {
                input.removeFirst()
            }
            let value = String(decoding: start[..<input.startIndex], as: UTF8.self)
            let type = value == "null" ? "Null" : (value == "true" || value == "false" ? "Boolean" : "Number")
            return PropertyNode(key: key, type: type, value: value)
        }
    }
}

extension PropertyNode {
    func fieldMatches(_ query: String) -> [[PropertyNode]] {
        guard !query.isEmpty else { return [] }
        var results = [[PropertyNode]]()
        var path = [PropertyNode]()
        func visit(_ node: PropertyNode) {
            guard !Task.isCancelled else { return }
            path.append(node)
            if node.key.localizedCaseInsensitiveContains(query) { results.append(path) }
            for child in node.children ?? [] { visit(child) }
            path.removeLast()
        }
        visit(self)
        return results
    }
}
