import SwiftUI

struct TextPane: NSViewRepresentable {
    let content: String
    var numbered = true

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
            let rules: [(String, NSColor)] = [
                (#"\b(import|using|public|private|var|let|func|return|if|else|for|in|while|switch|case|class|enum|struct|static|void|int|string|bool|true|false|null|nil|const|new|self|this|override|interface|final|async|await|def|namespace)\b"#, .systemPurple),
                (#"\b\d+(\.\d+)?\b"#, .systemOrange),
                (#"(?m)//.*$|/\*[\s\S]*?\*/|"(?:[^"\\\n]|\\.)*"|'[^'\n]*'"#, .systemGreen)
            ]
            for (pattern,color) in rules {
                let regex = try! NSRegularExpression(pattern: pattern)
                regex.enumerateMatches(in: content, range: NSRange(location: 0, length: min(131072, text.length))) { match, _, _ in
                    if let r = match?.range { text.addAttribute(.foregroundColor, value: color, range: r) }
                }
            }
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
