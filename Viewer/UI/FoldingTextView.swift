import AppKit

final class FoldingTextView: NSTextView {
    private(set) var folds: JSONFolds?
    private var language = ""
    private var numbered = false
    private var firstLine = 1
    private var initialMatch: NSRange?
    private var finder: JSONFinder?

    func configure(_ pane: TextPane) {
        guard let scroll = enclosingScrollView else { return }
        let source = folds?.source ?? string
        guard source != pane.content || language != pane.language || numbered != pane.numbered ||
                (folds != nil) != pane.folding || firstLine != pane.firstLine || initialMatch != pane.initialMatch else { return }
        if let finder {
            finder.engine.performAction(.hideFindInterface)
            self.finder = nil
        }
        language = pane.language
        numbered = pane.numbered
        firstLine = pane.firstLine
        initialMatch = pane.initialMatch
        folds = pane.folding ? JSONFolds(pane.content, lines: DocumentPreview.jsonLinesExtensions.contains(language)) : nil
        if numbered && scroll.verticalRulerView as? LineRuler == nil {
            scroll.verticalRulerView = LineRuler(scroll: scroll, text: self)
            scroll.hasVerticalRuler = true
        }
        scroll.rulersVisible = numbered
        displayContent(pane.content)
        setSelectedRange(NSRange(location: 0, length: 0))
        scrollToBeginningOfDocument(nil)
        if let initialMatch {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.initialMatch == initialMatch else { return }
                self.enclosingScrollView?.layoutSubtreeIfNeeded()
                self.revealMatch(initialMatch)
            }
        }
    }

    private func displayContent(_ content: String) {
        let ruler = enclosingScrollView?.verticalRulerView as? LineRuler
        if numbered { ruler?.update(content, lineNumbers: folds?.lineNumbers ?? [], firstLine: firstLine) }
        textStorage?.setAttributedString(TextPane.styled(content, language: language, numbered: numbered))
        ruler?.needsDisplay = true
    }

    func toggleFold(_ line: Int) {
        updateFolds { $0.toggle(line) }
    }

    @objc func collapseAllFolds() { updateFolds { $0.setAll(collapsed: true) } }
    @objc func expandAllFolds() { updateFolds { $0.setAll(collapsed: false) } }

    private func updateFolds(_ update: (inout JSONFolds) -> Void) {
        guard var model = folds else { return }
        let selection = sourceSelection
        let origin = visibleRect.origin
        let anchor = characterIndexForInsertion(at: origin)
        let offset = model.sourceRange(NSRange(location: anchor, length: 0))
        let delta = origin.y - lineY(anchor)
        update(&model)
        let rendered = model.render()
        folds = model
        displayContent(rendered)
        setSelectedRange(model.visibleRange(selection))
        let y = lineY(model.visibleRange(offset).location) + delta
        scroll(NSPoint(x: origin.x, y: max(0, y)))
    }

    private func lineY(_ index: Int) -> CGFloat {
        guard let layout = layoutManager, index < (textStorage?.length ?? 0) else { return 0 }
        let glyph = layout.glyphIndexForCharacter(at: index)
        return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + textContainerOrigin.y
    }

    var sourceSelection: NSRange { folds?.sourceRange(selectedRange()) ?? selectedRange() }

    func revealMatch(_ range: NSRange) {
        if folds == nil {
            guard NSMaxRange(range) <= (textStorage?.length ?? 0) else { return }
            setSelectedRange(range)
            scrollRangeToVisible(range)
            return
        }
        guard let current = folds, NSMaxRange(range) <= current.source.utf16.count else { return }
        if current.replacements.contains(where: { NSIntersectionRange($0.source, range).length > 0 }) {
            updateFolds { _ = $0.reveal(range) }
        }
        guard let visible = folds?.visibleRange(range) else { return }
        setSelectedRange(visible)
        scrollRangeToVisible(visible)
    }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let folds, !folds.collapsed.isEmpty else {
            return super.writeSelection(to: pboard, type: type)
        }
        let text = (folds.source as NSString).substring(with: sourceSelection)
        return pboard.setString(text, forType: .string)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let folds, !folds.regions.isEmpty else { return super.menu(for: event) }
        let menu = super.menu(for: event) ?? NSMenu()
        menu.addItem(.separator())
        menu.addItem(withTitle: "全部折叠", action: #selector(collapseAllFolds), keyEquivalent: "").target = self
        menu.addItem(withTitle: "全部展开", action: #selector(expandAllFolds), keyEquivalent: "").target = self
        return menu
    }

    private func find(_ sender: Any?) -> Bool {
        guard folds != nil, let tag = (sender as? NSValidatedUserInterfaceItem)?.tag,
              let action = NSTextFinder.Action(rawValue: tag) else { return false }
        if finder == nil { finder = JSONFinder(self) }
        finder?.engine.performAction(action)
        return true
    }

    override func performFindPanelAction(_ sender: Any?) {
        if !find(sender) { super.performFindPanelAction(sender) }
    }

    override func performTextFinderAction(_ sender: Any?) {
        if !find(sender) { super.performTextFinderAction(sender) }
    }
}

// The native find bar searches the complete document, even when the view shows placeholders.
@MainActor
private final class JSONFinder: NSObject, @preconcurrency NSTextFinderClient {
    weak var view: FoldingTextView?
    let engine = NSTextFinder()

    init(_ view: FoldingTextView) {
        self.view = view
        super.init()
        engine.client = self
        engine.findBarContainer = view.enclosingScrollView
        engine.isIncrementalSearchingEnabled = true
    }

    var string: String { view?.folds?.source ?? "" }
    var isEditable: Bool { false }
    var allowsMultipleSelection: Bool { false }
    var firstSelectedRange: NSRange { view?.sourceSelection ?? NSRange(location: 0, length: 0) }
    var selectedRanges: [NSValue] {
        get { [NSValue(range: firstSelectedRange)] }
        set { if let range = newValue.first?.rangeValue { view?.revealMatch(range) } }
    }
    func scrollRangeToVisible(_ range: NSRange) { view?.revealMatch(range) }
}
