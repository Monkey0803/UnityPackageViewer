import SwiftUI
import UniformTypeIdentifiers

func sizeText(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

struct Inspector: View {
    let archive: Archive
    let item: Resource
    let reveal: (String) -> Void
    @State private var analysis = [AnalysisNode]()
    @State private var showAnalysis = true
    @State private var tab = 0
    @State private var raw = false
    private enum JSONMode { case formatted, tree, original }
    @State private var jsonMode = JSONMode.formatted

    private var language: String {
        tab == 1 ? "meta" : (item.name as NSString).pathExtension.lowercased()
    }

    private var isJSON: Bool {
        DocumentPreview.jsonExtensions.contains(language) || DocumentPreview.jsonLinesExtensions.contains(language)
    }
    @State private var preview: Preview?
    @State private var zoom = 1.0

    private var slice: Slice? {
        switch tab {
        case 1: item.meta
        case 2: item.thumbnail
        default: item.asset
        }
    }

    private var hasControls: Bool {
        if item.meta != nil || item.thumbnail != nil || !analysis.isEmpty { return true }
        switch preview {
        case .image, .markdown, .table, .plist: return true
        case .text: return isJSON
        default: return false
        }
    }

    #if !QUICK_LOOK
    private var showsTextPane: Bool {
        guard analysis.isEmpty || !showAnalysis else { return false }
        switch preview {
        case .text: return jsonMode != .tree
        case .hex: return true
        case .markdown, .table, .plist: return raw
        default: return false
        }
    }
    #endif

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(
                    nsImage: NSWorkspace.shared.icon(
                        for: item.folder
                            ? .folder : (UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data))
                )
                .resizable().frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(item.path).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(item.path)
                }
                Spacer()
                if let slice { Text(sizeText(slice.size)).foregroundStyle(.secondary).fixedSize() }
                #if !QUICK_LOOK
                if showsTextPane { DocumentFindButton() }
                #endif
                Button {
                    copyText(item.path)
                } label: {
                    ActionIcon("doc.on.doc").shortcutHint(.copyPath)
                }
                .buttonStyle(.borderless)
                .help("复制原始路径").accessibilityLabel("复制原始路径")
            }.padding()
            Divider()
            if hasControls {
                HStack {
                    if !analysis.isEmpty {
                        Picker("分析", selection: $showAnalysis) {
                            Text("分析").tag(true)
                            Text("内容").tag(false)
                        }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    if item.meta != nil || item.thumbnail != nil {
                        Picker("内容", selection: $tab) {
                            Text(item.folder ? "目录" : "资源").tag(0)
                            if item.meta != nil { Text(".meta").tag(1) }
                            if item.thumbnail != nil { Text("缩略图").tag(2) }
                        }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    Spacer()
                    if analysis.isEmpty || !showAnalysis {
                        switch preview {
                        case .text(_, let pretty, _) where isJSON:
                            Picker("显示方式", selection: $jsonMode) {
                                if pretty != nil { Text("格式化").tag(JSONMode.formatted) }
                                Text("树形").tag(JSONMode.tree)
                                Text("原文").tag(JSONMode.original)
                            }.labelsHidden().pickerStyle(.segmented).fixedSize()
                        case .table: toggle("表格", "原文")
                        case .markdown: toggle("渲染", "原文")
                        case .plist: toggle("属性树", "XML")
                        case .image(_, let w, let h):
                            Text("\(w) × \(h)").foregroundStyle(.secondary)
                            Button {
                                zoom = max(0.25, zoom / 1.25)
                            } label: {
                                ActionIcon("minus.magnifyingglass")
                            }.buttonStyle(.borderless).help("缩小").accessibilityLabel("缩小")
                            Button("\(Int(zoom*100))%") { zoom = 1 }.help("恢复原始尺寸")
                            Button {
                                zoom = min(8, zoom * 1.25)
                            } label: {
                                ActionIcon("plus.magnifyingglass")
                            }.buttonStyle(.borderless).help("放大").accessibilityLabel("放大")
                        default: EmptyView()
                        }
                    }
                }.controlSize(.small).padding(.horizontal, 16).padding(.vertical, 9)
                Divider()
            }
            VStack(spacing: 0) {
                if showAnalysis && !analysis.isEmpty {
                    List(analysis, children: \.children) { node in
                        if let target = node.target {
                            Button {
                                reveal(target)
                            } label: {
                                Label(node.label, systemImage: "arrow.turn.down.right")
                            }.buttonStyle(.link).help(target)
                        } else {
                            Text(verbatim: node.label).textSelection(.enabled)
                        }
                    }
                } else {
                    content
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: tab) {
            preview = nil
            analysis = []
            showAnalysis = true
            raw = false
            jsonMode = .formatted
            zoom = 1
            guard let slice else { return }
            let name = tab == 0 ? item.name : (tab == 1 ? "asset.meta" : "preview.png")
            let a = archive
            let resource = item
            let analyze = tab == 0
            let work = Task.detached(priority: .userInitiated) {
                (Preview.load(a, slice, name: name), analyze ? a.analysis(for: resource) : [])
            }
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            if !Task.isCancelled {
                if case .text(_, nil, _) = result.0 { jsonMode = .original }
                (preview, analysis) = result
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch preview {
        case .signing(let document):
            SigningView(document: document, showName: false).id(document.id)
        case .restricted(let message):
            ContentUnavailableView("无法预览", systemImage: "lock.doc", description: Text(message))
        case .image(let image, _, _):
            GeometryReader { area in
                ScrollView([.horizontal, .vertical]) {
                    Image(decorative: image, scale: 1).resizable()
                        .frame(width: CGFloat(image.width) * zoom, height: CGFloat(image.height) * zoom)
                        .frame(minWidth: area.size.width, minHeight: area.size.height)
                }
            }
        case .text(let text, let pretty, let truncated):
            if truncated { previewNotice("仅显示前 1 MiB") }
            if jsonMode == .tree {
                JSONTreeView(text: text, lines: DocumentPreview.jsonLinesExtensions.contains(language),
                             truncated: truncated)
            } else {
                TextPane(content: jsonMode == .original ? text : (pretty ?? text), language: language,
                         folding: isJSON && jsonMode == .formatted && pretty != nil)
            }
        case .markdown(let rendered, let text):
            if raw {
                TextPane(content: text)
            } else {
                ScrollView {
                    Text(rendered).textSelection(.enabled).lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                }
            }
        case .table(let rows, let text):
            if raw { TextPane(content: text) } else { DataGrid(rows: rows) }
        case .hex(let hex, let truncated):
            previewNotice(truncated ? "十六进制 · 仅显示前 4 KiB" : "十六进制")
            TextPane(content: hex, numbered: false)
        case .plist(let tree, let xml):
            if raw {
                TextPane(content: xml, language: "xml")
            } else {
                PropertyTable(root: tree)
            }
        case nil:
            if slice == nil { ContentUnavailableView("文件夹", systemImage: "folder") } else { ProgressView() }
        }
    }

    @ViewBuilder private func previewNotice(_ title: String) -> some View {
        Text(title)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 28)
        Divider()
    }

    private func toggle(_ a: String, _ b: String) -> some View {
        Picker("显示方式", selection: $raw) {
            Text(a).tag(false)
            Text(b).tag(true)
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
    }
}

func copyText(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

private struct DataGrid: View {
    let rows: [[String]]
    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(rows.indices, id: \.self) { i in
                    HStack(spacing: 1) {
                        ForEach(rows[i].indices, id: \.self) { j in
                            Text(verbatim: rows[i][j]).textSelection(.enabled)
                                .frame(width: 150, alignment: .leading).padding(6)
                        }
                    }
                    .background(i.isMultiple(of: 2) ? Color.secondary.opacity(0.09) : .clear)
                }
            }
        }
    }
}

// Keep the native button/menu press and keyboard feedback.
struct ActionIcon: View {
    private let symbol: String
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    init(_ symbol: String) { self.symbol = symbol }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13))
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
            .background(.primary.opacity(enabled && hovering ? 0.09 : 0),
                        in: RoundedRectangle(cornerRadius: 6))
            .onHover { hovering = $0 }
    }
}
