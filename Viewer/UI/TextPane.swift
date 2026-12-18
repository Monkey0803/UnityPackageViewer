import SwiftUI

struct TextPane: NSViewRepresentable {
    let content: String
    var language = ""
    var numbered = true
    var folding = false
    var firstLine = 1
    var initialMatch: NSRange?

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
        if DocumentPreview.jsonLinesExtensions.contains(language) || DocumentPreview.jsonExtensions.contains(language) {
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
        let scroll = FoldingTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.isEditable = false
        view.isRichText = false
        view.usesFindBar = true
        view.isAutomaticLinkDetectionEnabled = false
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        scroll.clipsToBounds = true
        scroll.contentView.clipsToBounds = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? FoldingTextView)?.configure(self)
    }

    static func styled(_ content: String, language: String, numbered: Bool) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let text = NSMutableAttributedString(string: content, attributes: [.font: font, .foregroundColor: NSColor.textColor])
        if language == "diff" {
            let lines = try! NSRegularExpression(pattern: #"(?m)^[+-].*$"#)
            let range = NSRange(location: 0, length: min(131072, text.length))
            let source = content as NSString
            lines.enumerateMatches(in: content, range: range) { match, _, _ in
                guard let r = match?.range else { return }
                let color: NSColor = source.character(at: r.location) == 43 ? .systemGreen : .systemRed
                text.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.16), range: r)
            }
        } else if numbered {
            Self.highlight(text, language: language)
        }
        return text
    }
}

final class LineRuler: NSRulerView {
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private var starts = [0]
    private var firstLine = 1
    private let padding: CGFloat = 8
    private var lineNumbers = [Int]()
    private var foldWidth: CGFloat = 0
    private var editor: FoldingTextView? { clientView as? FoldingTextView }

    init(scroll: NSScrollView, text: NSTextView) {
        super.init(scrollView: scroll, orientation: .verticalRuler)
        clientView = text
        clipsToBounds = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func viewportChanged() { needsDisplay = true }

    func update(_ content: String, lineNumbers: [Int] = [], firstLine: Int = 1) {
        self.firstLine = firstLine
        self.lineNumbers = lineNumbers
        foldWidth = editor?.folds?.regions.isEmpty == false ? 18 : 0
        starts = [0]
        for (offset, ch) in content.utf16.enumerated() where ch == 10 { starts.append(offset + 1) }
        let width = ("\(editor?.folds?.lineCount ?? (firstLine + starts.count - 1))" as NSString).size(withAttributes: [.font: font]).width
        ruleThickness = max(36, ceil(width) + 2 * padding) + foldWidth
        needsDisplay = true
    }

    // The find bar and scroll bars can occupy part of the scroll view. Only use
    // the vertical span of the clip view, expressed in ruler coordinates.
    var viewport: NSRect {
        guard let clip = scrollView?.contentView else { return .zero }
        let area = convert(clip.bounds, from: clip)
        return bounds.intersection(NSRect(x: bounds.minX, y: area.minY, width: bounds.width, height: area.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        let area = viewport.intersection(dirtyRect)
        guard !area.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        area.clip()
        NSColor.textBackgroundColor.setFill()
        area.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: area.minY, width: 1, height: area.height).fill()
        drawHashMarksAndLabels(in: area)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style
        ]
        for (number, frame) in labels(in: rect) {
            ("\(number)" as NSString).draw(in: frame, withAttributes: attributes)
            guard let folds = editor?.folds, folds.regions[number] != nil else { continue }
            let center = NSPoint(x: bounds.maxX - foldWidth / 2 - 2, y: frame.midY)
            let arrow = NSBezierPath()
            let down: CGFloat = isFlipped ? 1 : -1
            if folds.collapsed.contains(number) {
                arrow.move(to: NSPoint(x: center.x - 2, y: center.y - 4))
                arrow.line(to: NSPoint(x: center.x + 3, y: center.y))
                arrow.line(to: NSPoint(x: center.x - 2, y: center.y + 4))
            } else {
                arrow.move(to: NSPoint(x: center.x - 4, y: center.y - down * 2))
                arrow.line(to: NSPoint(x: center.x, y: center.y + down * 3))
                arrow.line(to: NSPoint(x: center.x + 4, y: center.y - down * 2))
            }
            arrow.lineWidth = 1.5
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            NSColor.secondaryLabelColor.setStroke()
            arrow.stroke()
        }
    }

    func foldLine(at point: NSPoint) -> Int? {
        guard foldWidth > 0, viewport.contains(point), point.x >= bounds.maxX - foldWidth,
              let folds = editor?.folds else { return nil }
        return labels(in: viewport).first { number, frame in
            folds.regions[number] != nil && point.y >= frame.minY && point.y < frame.maxY
        }?.0
    }

    override func mouseDown(with event: NSEvent) {
        guard let line = foldLine(at: convert(event.locationInWindow, from: nil)) else {
            super.mouseDown(with: event)
            return
        }
        editor?.toggleFold(line)
    }

    func labels(in rect: NSRect) -> [(Int, NSRect)] {
        let area = viewport.intersection(rect)
        guard !area.isEmpty, let text = clientView as? NSTextView, let layout = text.layoutManager,
              let container = text.textContainer else { return [] }
        let origin = text.textContainerOrigin
        let visible = text.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] < chars.location { low = mid + 1 } else { high = mid }
        }
        var result: [(Int, NSRect)] = []
        for index in low..<starts.count {
            let offset = starts[index]
            let line: NSRect
            if offset == text.textStorage?.length, layout.extraLineFragmentTextContainer === container {
                line = layout.extraLineFragmentRect
            } else {
                guard offset < NSMaxRange(chars) else { break }
                let glyph = layout.glyphIndexForCharacter(at: offset)
                line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            }
            let frame = convert(line.offsetBy(dx: origin.x, dy: origin.y), from: text)
            guard frame.maxY > area.minY, frame.minY < area.maxY else { continue }
            result.append((lineNumbers.isEmpty ? index + firstLine : lineNumbers[index], NSRect(x: bounds.minX, y: frame.minY,
                                           width: bounds.width - padding - foldWidth, height: frame.height)))
        }
        return result
    }
}
