import SwiftUI

struct PropertyTable: NSViewRepresentable {
    let root: PropertyNode

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let outline = PropertyOutline(frame: scroll.contentView.bounds)
        scroll.documentView = outline
        outline.display(root)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? PropertyOutline)?.display(root)
    }
}

final class PropertyOutline: NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private var root: PropertyNode?

    override init(frame: NSRect) {
        super.init(frame: frame)
        style = .plain
        rowHeight = 19
        intercellSpacing = NSSize(width: 6, height: 1)
        indentationPerLevel = 16
        gridStyleMask = [.solidHorizontalGridLineMask]
        allowsColumnReordering = false
        columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        for (title, width, minimum) in [("Key", 280, 130), ("Type", 90, 78), ("Value", 360, 120)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(title))
            column.title = title
            column.minWidth = CGFloat(minimum)
            column.width = CGFloat(width)
            column.isEditable = false
            column.resizingMask = title == "Value" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            addTableColumn(column)
        }
        outlineTableColumn = tableColumns.first
        dataSource = self
        delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func display(_ node: PropertyNode) {
        guard root !== node else { return }
        root = node
        reloadData()
        expandItem(node)
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return root == nil ? 0 : 1 }
        return (item as? PropertyNode)?.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? PropertyNode { return node.children![index] }
        return root!
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? PropertyNode)?.children?.isEmpty == false
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? PropertyNode, let id = column?.identifier else { return nil }
        let field = makeView(withIdentifier: id, owner: self) as? NSTextField ?? NSTextField(labelWithString: "")
        field.identifier = id
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.usesSingleLineMode = true
        let secondary = id.rawValue == "Type" || (id.rawValue == "Value" && node.children != nil)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        switch id.rawValue {
        case "Key": field.stringValue = node.key
        case "Type": field.stringValue = node.type
        default: field.stringValue = node.value
        }
        field.toolTip = field.stringValue
        return field
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard index >= 0, let node = item(atRow: index) as? PropertyNode else { return nil }
        selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        let menu = NSMenu()
        for (title, text) in [("复制键名", node.key), ("复制值", node.value)] {
            let entry = menu.addItem(withTitle: title, action: #selector(copyField(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = text
        }
        return menu
    }

    @objc private func copyField(_ sender: NSMenuItem) {
        if let text = sender.representedObject as? String { copyText(text) }
    }
}
