import SwiftUI

struct PropertyTable: NSViewRepresentable {
    let root: PropertyNode
    var match: [PropertyNode] = []

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let outline = PropertyOutline(frame: scroll.contentView.bounds)
        scroll.documentView = outline
        outline.display(root, match: match)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? PropertyOutline)?.display(root, match: match)
    }
}

final class PropertyOutline: NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private var root: PropertyNode?
    private weak var revealed: PropertyNode?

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

    func display(_ node: PropertyNode, match: [PropertyNode] = []) {
        if root !== node {
            root = node
            revealed = nil
            reloadData()
            expandItem(node)
        }
        guard let target = match.last else { revealed = nil; return }
        guard revealed !== target else { return }
        for parent in match.dropLast() { expandItem(parent) }
        let index = row(forItem: target)
        guard index >= 0 else { return }
        revealed = target
        selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        scrollRowToVisible(index)
    }

    @objc func copy(_ sender: Any?) {
        guard selectedRow >= 0, let node = item(atRow: selectedRow) as? PropertyNode else { return }
        copyText(node.copyValue)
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
        for (title, text) in [("复制键名", node.key), ("复制值", node.copyValue)] {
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

struct JSONTreeView: View {
    let text: String
    let lines: Bool
    let truncated: Bool
    @State private var root: PropertyNode?
    @State private var error: String?
    @State private var query = ""
    @State private var matches = [[PropertyNode]]()
    @State private var index = 0

    var body: some View {
        VStack(spacing: 0) {
            if let root {
                #if !QUICK_LOOK
                HStack {
                    TextField("搜索字段名", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { move(1) }
                    if !query.isEmpty {
                        Text(matches.isEmpty ? "无匹配" : "\(index + 1) / \(matches.count)")
                            .foregroundStyle(.secondary).monospacedDigit()
                        Button { move(-1) } label: { ActionIcon("chevron.up") }
                            .disabled(matches.isEmpty).accessibilityLabel("上一个字段")
                        Button { move(1) } label: { ActionIcon("chevron.down") }
                            .disabled(matches.isEmpty).accessibilityLabel("下一个字段")
                        Button { query = "" } label: { ActionIcon("xmark.circle") }
                            .accessibilityLabel("清除搜索")
                    }
                }
                .buttonStyle(.borderless).padding(8)
                .task(id: query) {
                    let term = query
                    matches = []
                    index = 0
                    guard !term.isEmpty else { return }
                    do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                    let work = Task.detached(priority: .userInitiated) { root.fieldMatches(term) }
                    let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                    if !Task.isCancelled { matches = found }
                }
                Divider()
                #endif
                PropertyTable(root: root, match: matches.indices.contains(index) ? matches[index] : [])
            } else if let error {
                ContentUnavailableView("无法显示树形结构", systemImage: "list.bullet.indent",
                                       description: Text(error))
            } else { ProgressView() }
        }.task {
            let work = Task.detached(priority: .userInitiated) { [text, lines, truncated] in
                try JSONTree.parse(text, lines: lines, truncated: truncated)
            }
            do {
                root = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
    }

    private func move(_ offset: Int) {
        guard !matches.isEmpty else { return }
        index = (index + offset + matches.count) % matches.count
    }
}
