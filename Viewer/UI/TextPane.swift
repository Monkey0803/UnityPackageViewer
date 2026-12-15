import SwiftUI

struct TextPane: NSViewRepresentable {
    let content: String
    var language = ""
    var numbered = true

    static func rules(_ language: String) -> [(String, NSColor)] {
        let strings = (#""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#, NSColor.systemRed)
        let numbers = (#"\b\d+(\.\d+)?\b"#, NSColor.systemOrange)
        switch language {
        case "xml","xib","storyboard":
            return [(#"</?[\w:.-]+"#, .systemPurple), (#"[\w:.-]+(?=\s*=)"#, .systemBlue),
                    strings, (#"(?s)<!--.*?-->"#, .systemGreen)]
        case "yaml","yml","ini","toml","properties","xcconfig","meta","prefab","unity","asset","mat":
            return [(#"(?m)^[ \t-]*[\w.-]+[ \t]*[:=]|\[[^\]\n]+\]"#, .systemBlue), numbers,
                    strings, (#"(?m)(?:#|;|//).*$"#, .systemGreen)]
        default: break
        }
        let extra: String
        switch language {
        case "swift": extra = "actor|extension|protocol|guard|some|let|func|enum|async|await|struct|nil"
        case "kt","kts","gradle": extra = "fun|val|when|object|data|suspend|implementation|plugins|dependencies"
        case "cs": extra = "using|namespace|internal|override|delegate|async|await|struct|sealed"
        case "java": extra = "extends|implements|throws|final|synchronized|abstract|enum"
        case "shader","hlsl","cginc": extra = "Shader|Pass|SubShader|Properties|float[234]?|sampler2D|half|uniform"
        case "m","mm","h","cpp","c": extra = "include|define|interface|implementation|property|end|struct|typedef|unsigned|namespace|template|auto"
        case "py": extra = "def|from|as|elif|True|False|None|lambda|yield|with"
        case "lua": extra = "local|then|end|nil|do|elseif|repeat|until"
        case "sh","bash","zsh": extra = "then|fi|do|done|esac|export|local|in"
        default: extra = "let|async|await|type|export|extends|undefined|enum|of"
        }
        let comment = language == "lua" ? #"(?m)--.*$"# :
            (["py","sh","bash","zsh"].contains(language) ? #"(?m)#.*$"# : #"(?m)//.*$|/\*[\s\S]*?\*/"#)
        return [(#"\b(import|package|class|interface|public|private|static|void|int|bool|var|const|function|return|if|else|for|while|switch|case|break|try|catch|new|true|false|null|"# + extra + #")\b"#, .systemPurple),
                numbers, strings, (comment, .systemGreen)]
    }

    // Match a whole string before looking for keywords or numbers. In particular,
    // URLs and escaped quotes in log messages must not start comments.
    private static let jsonTokens = try! NSRegularExpression(pattern:
        #"("(?:[^"\\\r\n]++|\\[^\r\n])*+(?:"|(?=[\r\n]|\z)))([ \t]*:)?|(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)|\b(true|false)\b|\bnull\b"#)

    static func highlight(_ text: NSMutableAttributedString, language: String) {
        let range = NSRange(location: 0, length: min(131072, text.length))
        let source = text.string
        if DocumentPreview.jsonLinesExtensions.contains(language) || ["json","asmdef","asmref"].contains(language) {
            jsonTokens.enumerateMatches(in: source, range: range) { match, _, _ in
                guard let match else { return }
                let color: NSColor
                var token = match.range
                if match.range(at: 1).location != NSNotFound {
                    token = match.range(at: 1)
                    color = match.range(at: 2).location == NSNotFound ? .systemRed : .systemBlue
                } else if match.range(at: 3).location != NSNotFound {
                    color = .systemOrange
                } else if match.range(at: 4).location != NSNotFound {
                    color = .systemPurple
                } else {
                    color = .systemTeal
                }
                text.addAttribute(.foregroundColor, value: color, range: token)
            }
            return
        }
        for (pattern,color) in rules(language) {
            let regex = try! NSRegularExpression(pattern: pattern)
            regex.enumerateMatches(in: source, range: range) { match, _, _ in
                if let r = match?.range { text.addAttribute(.foregroundColor, value: color, range: r) }
            }
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.isEditable = false
        view.isRichText = false
        view.usesFindBar = true
        view.isAutomaticLinkDetectionEnabled = false
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != content else { return }
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let text = NSMutableAttributedString(string: content, attributes: [.font: font, .foregroundColor: NSColor.textColor])
        if numbered {
            Self.highlight(text, language: language)
            let ruler = LineRuler(scrollView: scroll, orientation: .verticalRuler)
            ruler.clientView = view
            ruler.ruleThickness = 60
            ruler.starts = [0]
            for (offset, ch) in content.utf16.enumerated() where ch == 10 { ruler.starts.append(offset+1) }
            scroll.verticalRulerView = ruler
            scroll.hasVerticalRuler = true
        }
        scroll.rulersVisible = numbered
        view.textStorage?.setAttributedString(text)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.scrollToBeginningOfDocument(nil)
    }
}

private final class LineRuler: NSRulerView {
    var starts: [Int] = []
    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let view = clientView as? NSTextView, let layout = view.layoutManager,
              let container = view.textContainer else { return }
        let visible = view.visibleRect.offsetBy(dx: -view.textContainerOrigin.x, dy: -view.textContainerOrigin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var low = 0, high = starts.count
        while low < high {
            let mid = (low+high)/2
            if starts[mid] < chars.location { low = mid+1 } else { high = mid }
        }
        for i in low..<starts.count {
            if starts[i] >= NSMaxRange(chars) { break }
            let glyph = layout.glyphIndexForCharacter(at: starts[i])
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let point = convert(NSPoint(x: 0, y: line.minY + view.textContainerOrigin.y), from: view)
            let style = NSMutableParagraphStyle()
            style.alignment = .right
            ("\(i+1)" as NSString).draw(in: NSRect(x: 0,y: point.y,width: 52,height: 18),
                withAttributes: [.font:NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                                 .foregroundColor:NSColor.secondaryLabelColor,.paragraphStyle:style])
        }
    }
}
