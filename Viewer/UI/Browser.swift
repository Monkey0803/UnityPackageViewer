import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class Session: ObservableObject {
    @Published var archive: Archive?
    @Published var nodes: [Node] = []
    @Published var selection: String?
    @Published var busy: String?
    @Published var error: String?
    @Published var result: URL?
    @Published var count = 0
    @Published var query = ""
    var operation: Task<Void,Never>?

    struct Location {
        let archive: Archive
        let nodes: [Node]
        let selection: String?
        let query: String
        let expanded: Set<String>
    }
    @Published var parents = [Location]()
    @Published var expanded = Set<String>()

    @Published private(set) var loadingName: String?
    private(set) var loadingStarted = ContinuousClock.now

    func copyForWindow() -> Session {
        let copy = Session()
        copy.archive = archive
        copy.nodes = nodes
        copy.selection = selection
        copy.parents = parents
        copy.expanded = expanded
        copy.query = query
        return copy
    }

    func back(to index: Int) {
        guard busy == nil, parents.indices.contains(index) else { return }
        let location = parents[index]
        parents.removeSubrange(index...)
        archive = location.archive
        nodes = location.nodes
        selection = location.selection
        query = location.query
        expanded = location.expanded
    }

    func reveal(_ path: String) {
        query = ""
        selection = path
        var parent = path
        while parent.contains("/") {
            parent = (parent as NSString).deletingLastPathComponent
            expanded.insert(parent)
        }
    }

    func enter(_ path: String) {
        guard let archive, let item = archive.entries.first(where: { $0.path == path }) else { return }
        load(archive.source, nested: item)
    }

    func load(_ url: URL, nested: Resource? = nil) {
        guard busy == nil else { return }
        error = nil
        loadingStarted = .now
        loadingName = nested?.name ?? url.lastPathComponent
        busy = "正在读取资源…"
        let current = archive
        let work = Task.detached(priority: .userInitiated) {
            let a: Archive
            if let current, let nested { a = try current.nested(nested) }
            else { a = try Archive(url) }
            return (a, Node.tree(a.entries))
        }
        operation = Task {
            defer { busy = nil; loadingName = nil; operation = nil }
            do {
                let (a,tree) = try await withTaskCancellationHandler { try await work.value }
                    onCancel: { work.cancel() }
                try Task.checkCancellation()
                if let current, let nested {
                    parents.append(Location(archive: current, nodes: nodes, selection: nested.path,
                                            query: query, expanded: expanded))
                } else {
                    parents.removeAll()
                    NSDocumentController.shared.noteNewRecentDocumentURL(url)
                }
                nodes = tree
                archive = a
                expanded.removeAll()
                query = ""
                selection = nil
                let primary = a.entries.first {
                    (a.format == .ipa && $0.path.hasPrefix("Payload/") && $0.path.hasSuffix(".app/Info.plist") &&
                        $0.path.split(separator: "/").count == 3) ||
                    ([.apk, .aar].contains(a.format) && $0.path == "AndroidManifest.xml") ||
                    (a.format == .tgz && $0.path == "package/package.json")
                }
                if let item = primary ?? a.entries.first(where: { !$0.folder }) { reveal(item.path) }
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }

    func export(_ path: String?) {
        guard let a = archive, busy == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出"
        panel.message = "选择目标文件夹，将保留包内原始路径"
        let meta = NSButton(checkboxWithTitle: "同时导出 .meta", target: nil, action: nil)
        let policy = NSPopUpButton()
        policy.addItems(withTitles: Conflict.allCases.map(\.rawValue))
        let row = NSStackView(views: [NSTextField(labelWithString: "同名文件"),policy])
        if a.format == .unitypackage { row.insertArrangedSubview(meta, at: 0) }
        row.spacing = 12
        panel.accessoryView = row
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let include = meta.state == .on
        let conflict = Conflict.allCases[policy.indexOfSelectedItem]
        busy = "正在导出…"
        let work = Task.detached(priority: .userInitiated) {
            try a.export(a.selection(path), to: url, metadata: include, conflict: conflict)
        }
        operation = Task {
            defer { busy = nil; operation = nil }
            do {
                count = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                result = url
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
}

struct ArchiveSummary: View {
    let archive: Archive

    var body: some View {
        HStack {
            Text("\(archive.fileCount) 个文件  ·  \(sizeText(archive.fileSize))")
            if archive.skippedCount > 0 {
                Text("·  已跳过 \(archive.skippedCount) 个链接或特殊文件")
                    .help("跳过的条目不会被打开或导出")
            }
        }.foregroundStyle(.secondary)
    }
}

struct PackLensLogo: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct Browser: View {
    @ObservedObject var session: Session
    let open: () -> Void
    @State private var hovering = false


    var body: some View {
        VStack(spacing: 0) {
            if let a = session.archive {
                ArchiveTrail(session: session)
                NavigationSplitView {
                    ResourceList(session: session, a: a)
                    .frame(minWidth: 250, idealWidth: 300, maxWidth: 460)
                    .navigationSplitViewColumnWidth(min: 250, ideal: 300, max: 460)
                    .searchable(text: $session.query, placement: .toolbar, prompt: "搜索路径")
                } detail: {
                    ResourceDetail(session: session, a: a)
                        .frame(minWidth: 460,maxWidth: .infinity,maxHeight: .infinity)
                }.id(ObjectIdentifier(a))
                Divider()
                HStack {
                    ArchiveSummary(archive: a)
                    Spacer()
                    Button("导出所选") { session.export(session.selection) }.disabled(session.selection == nil)
                }.padding(.horizontal,16).padding(.vertical,8)
            } else {
                VStack(spacing: 14) {
                    PackLensLogo(size: 110)
                    Text("PackLens").font(.largeTitle.bold())
                    Text("包镜 · 拖入 Unity、Android、iOS 开发包或 ZIP、TAR 归档").foregroundStyle(.secondary)
                    Button("打开文件…", action: open).buttonStyle(.borderedProminent).controlSize(.large).padding(.top,10)
                    Text("⌘O").foregroundStyle(.tertiary)
                }.frame(maxWidth: .infinity,maxHeight: .infinity)
            }
        }
        .frame(minWidth: 730,minHeight: 440)
        .background { InitialWindowFocus().allowsHitTesting(false) }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(action: open) { Label("打开",systemImage: "folder") }.help("打开文件 (⌘O)")
            }
            ToolbarItem {
                if session.archive != nil {
                    Button { session.export(nil) } label: { Label("导出全部",systemImage: "square.and.arrow.up") }
                        .help("导出全部")
                }
            }
        }
        .disabled(session.busy != nil)
        .overlay {
            if hovering { RoundedRectangle(cornerRadius: 14).stroke(.tint,lineWidth: 3).padding(8).allowsHitTesting(false) }
            if let title = session.busy {
                HStack { ProgressView().controlSize(.small); Text(title); Button("取消") { session.operation?.cancel() } }
                    .padding(24).background(.regularMaterial,in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: $hovering) { providers in
            guard session.busy == nil, providers.count == 1, let provider = providers.first else { return false }
            PackageDrop.receive(provider) { result in
                switch result {
                case .success(let url): session.load(url)
                case .failure(let error): session.error = error.message
                }
            }
            return true
        }
        .alert("操作失败",isPresented: present($session.error)) { Button("好") {} }
            message: { Text(session.error ?? "") }
        .alert("已导出 \(session.count) 个文件",isPresented: present($session.result)) {
            Button("在 Finder 中显示") { if let url = session.result { NSWorkspace.shared.open(url) } }
            Button("完成", role: .cancel) {}
        }
    }

    func present<T>(_ binding: Binding<T?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil },set: { if !$0 { binding.wrappedValue = nil } })
    }
}

struct ArchiveTrail: View {
    @ObservedObject var session: Session

    var body: some View {
        if let a = session.archive, !session.parents.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(session.parents.indices, id: \.self) { i in
                        Button(session.parents[i].archive.displayName) { session.back(to: i) }
                            .buttonStyle(.link)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    Text(a.displayName).bold()
                }.padding(.horizontal).padding(.vertical, 6)
            }
            Divider()
        }
    }
}

struct ResourceDetail: View {
    @ObservedObject var session: Session
    let a: Archive

    var body: some View {
        if let path = session.selection, let item = a.entries.first(where: { $0.path == path }) {
            Inspector(archive: a, item: item, reveal: session.reveal).id(item.id)
        } else if let path = session.selection {
            ContentUnavailableView((path as NSString).lastPathComponent, systemImage: "folder",
                description: Text("\(a.selection(path).filter { !$0.folder }.count) 个文件"))
        } else { ContentUnavailableView("选择资源以预览", systemImage: "doc.text.magnifyingglass") }
    }
}

struct ResourceList: View {
    @ObservedObject var session: Session
    let a: Archive
    var allowsExport = true

    var body: some View {
        List(selection: $session.selection) {
            if session.query.isEmpty {
                ForEach(session.nodes) { node in branch(node) }
            } else {
                ForEach(a.entries.filter { $0.path.localizedCaseInsensitiveContains(session.query) }) { entry in
                    row(entry.name, entry.path, entry.folder)
                }
            }
        }
        .listStyle(.sidebar)
    }

    func branch(_ node: Node) -> AnyView {
        if let children = node.children {
            return AnyView(DisclosureGroup(isExpanded: Binding(get: { session.expanded.contains(node.id) }, set: {
                if $0 { session.expanded.insert(node.id) } else { session.expanded.remove(node.id) }
            })) {
                ForEach(children) { child in branch(child) }
            } label: { row(node.name,node.id,true) }.tag(node.id))
        }
        return AnyView(row(node.name,node.id,false))
    }

    func row(_ name: String,_ path: String,_ folder: Bool) -> some View {
        let ext = (name as NSString).pathExtension
        let nested = !folder && ArchiveFormat.detect(name) != nil
        return HStack {
            Image(nsImage: NSWorkspace.shared.icon(for: folder ? .folder : (UTType(filenameExtension: ext) ?? .data)))
                .resizable().frame(width: 17,height: 17)
            Text(verbatim: name).lineLimit(1).truncationMode(.middle)
            if nested {
                Spacer()
                Button { session.enter(path) } label: { Image(systemName: "chevron.right.circle") }
                    .buttonStyle(.borderless).help("进入归档").accessibilityLabel("进入归档")
            }
        }.contentShape(Rectangle()).simultaneousGesture(TapGesture(count: 2).onEnded {
            if nested { session.enter(path) }
        }).tag(path).help(path).contextMenu {
            if nested { Button("进入归档") { session.enter(path) } }
            if allowsExport { Button("导出…") { session.export(path) } }
            Button("复制原始路径") { copyText(path) }
        }
    }
}

@MainActor
func choosePackage(_ action: (URL) -> Void) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = ArchiveFormat.types
    if panel.runModal() == .OK, let url = panel.url { action(url) }
}

// Let Tab enter the key view loop without preselecting an action on presentation.
struct InitialWindowFocus: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let window, self?.window === window, !NSWorkspace.shared.isVoiceOverEnabled,
                      let responder = window.firstResponder as? NSView,
                      !(responder is NSText), !(responder is NSTextField), !(responder is NSTableView)
                else { return }
                window.makeFirstResponder(nil)
            }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}
