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
