import SwiftUI

enum DocumentPreview {
    static func rows(_ text: String, separator: Character) -> [[String]]? {
        var output = [[String]]()
        var fields = [String]()
        var field = ""
        var quoted = false
        var closed = false
        var cells = 0
        func finishField() {
            fields.append(field)
            cells += 1
            field = ""
            closed = false
        }
        for c in text {
            guard output.count < 5000, fields.count < 100, cells < 50000 else { return nil }
            if quoted {
                if c == "\"" {
                    quoted = false
                    closed = true
                } else {
                    field.append(c)
                }
            } else if c == separator {
                finishField()
            } else if c.isNewline {
                finishField()
                output.append(fields)
                fields = []
            } else if c == "\"", field.isEmpty || closed {
                if closed { field.append(c) }
                closed = false
                quoted = true
            } else if closed {
                return nil
            } else {
                field.append(c)
            }
        }
        guard !quoted else { return nil }
        if !fields.isEmpty || !field.isEmpty || closed {
            finishField()
            output.append(fields)
        }
        return output.isEmpty ? nil : output
    }

    static func markdown(_ text: String) -> AttributedString? {
        guard text.utf8.count <= 256 << 10 else { return nil }
        var rendered = AttributedString()
        var code = false
        let lines = text.split(maxSplits: 5000, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.count <= 5000 else { return nil }
        for line in lines {
            if Task.isCancelled { return nil }
            if line.hasPrefix("```") {
                code.toggle()
                continue
            }
            if code {
                var snippet = AttributedString(String(line) + "\n")
                snippet.font = Font.body.monospaced()
                rendered += snippet
                continue
            }
            let level = line.prefix(while: { $0 == "#" }).count
            let heading = (1...6).contains(level) && line.dropFirst(level).first == " "
            var source = heading ? String(line.dropFirst(level + 1)) : String(line)
            if source.hasPrefix("- ") || source.hasPrefix("* ") { source = "• " + source.dropFirst(2) }
            guard
                var part = try? AttributedString(
                    markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            else { return nil }
            part.link = nil
            if heading { part.font = level == 1 ? Font.title.bold() : Font.title3.bold() }
            rendered += part + AttributedString("\n")
        }
        return rendered
    }
}

extension DocumentPreview {
    static let jsonLinesExtensions: Set<String> = ["jsonl", "ndjson"]

    static let jsonExtensions: Set<String> = ["json", "asmdef", "asmref"]

    // Split on LF bytes so CRLF and Unicode line separators inside strings are unambiguous.
    static func visitRecords(_ bytes: [UInt8], truncated: Bool,
                             visit: (Int, ArraySlice<UInt8>, Bool) throws -> Void) throws {
        var start = 0
        var number = 0
        while start < bytes.count {
            try Task.checkCancellation()
            number += 1
            let end = bytes[start...].firstIndex(of: 10) ?? bytes.count
            if end == bytes.count && truncated { break }
            var line = bytes[start..<end]
            if line.last == 13 { line = line.dropLast() }
            start = end + 1
            guard line.contains(where: { $0 != 32 && $0 != 9 }) else { continue }
            let valid = autoreleasepool {
                (try? JSONSerialization.jsonObject(with: Data(line), options: .fragmentsAllowed)) != nil
            }
            try visit(number, line, valid)
        }
    }

    static func jsonLines(_ raw: String, truncated: Bool) -> String? {
        var output = [UInt8]()
        var hasValidRecord = false
        do {
            try visitRecords(Array(raw.utf8), truncated: truncated) { _, line, valid in
                if !output.isEmpty { output.append(contentsOf: [10, 10]) }
                if valid { hasValidRecord = true }
                let first = line.first { $0 != 32 && $0 != 9 }
                if valid && (first == UInt8(ascii: "{") || first == UInt8(ascii: "[")) {
                    guard indentJSON(line, into: &output) else { throw ViewerError("格式化内容过大") }
                } else {
                    output.append(contentsOf: line)
                }
                if output.count > maxJSONLinesBytes { throw ViewerError("格式化内容过大") }
            }
        } catch { return nil }
        return hasValidRecord ? String(decoding: output, as: UTF8.self) : nil
    }

    // Deeply nested arrays can expand far beyond the 1 MiB input limit.
    private static let maxJSONLinesBytes = 4 << 20

    private static func indentJSON(_ line: ArraySlice<UInt8>, into output: inout [UInt8]) -> Bool {
        var depth = 0
        var quoted = false
        var escaped = false
        var afterOpen = false
        func newline() {
            output.append(10)
            output.append(contentsOf: repeatElement(32, count: depth * 2))
        }
        for (index, byte) in line.enumerated() {
            if index.isMultiple(of: 4096) && Task.isCancelled { return false }
            guard output.count <= maxJSONLinesBytes else { return false }
            if quoted {
                output.append(byte)
                if escaped { escaped = false }
                else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { quoted = false }
                continue
            }
            if byte == 32 || byte == 9 || byte == 13 { continue }
            let closing = byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]")
            if closing {
                depth -= 1
                if !afterOpen { newline() }
            } else if afterOpen {
                newline()
            }
            afterOpen = false
            output.append(byte)
            switch byte {
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1; afterOpen = true
            case UInt8(ascii: "\""): quoted = true
            case UInt8(ascii: ","): newline()
            case UInt8(ascii: ":"): output.append(32)
            default: break
            }
        }
        return true
    }
}
