import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let unityPackage = UTType(importedAs: "local.unitypackageviewer.unitypackage", conformingTo: .data)
}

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

    func load(_ url: URL) {
        guard busy == nil else { return }
        busy = "正在读取资源…"
        let work = Task.detached(priority: .userInitiated) {
            let a = try Archive(url)
            return (a, Node.tree(a.entries))
        }
        operation = Task {
            defer { busy = nil; operation = nil }
            do {
                let (a,tree) = try await withTaskCancellationHandler { try await work.value }
                    onCancel: { work.cancel() }
                try Task.checkCancellation()
                query = ""
                nodes = tree
                archive = a
                selection = a.entries.first(where: { !$0.folder })?.path
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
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
        let row = NSStackView(views: [meta,NSTextField(labelWithString: "同名文件"),policy])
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

struct Browser: View {
    @ObservedObject var session: Session
    let open: () -> Void
    @State private var hovering = false
    @State private var expanded = Set<String>()

    var body: some View {
        VStack(spacing: 0) {
            if let a = session.archive {
                NavigationSplitView {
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
                    .frame(minWidth: 250, idealWidth: 300, maxWidth: 460)
                    .navigationSplitViewColumnWidth(min: 250, ideal: 300, max: 460)
                    .searchable(text: $session.query, placement: .toolbar, prompt: "搜索路径")
                } detail: {
                    Group {
                        if let path = session.selection, let item = a.entries.first(where: { $0.path == path }) {
                            Inspector(archive: a, item: item).id(item.id)
                        } else if let path = session.selection {
                            ContentUnavailableView((path as NSString).lastPathComponent, systemImage: "folder",
                                description: Text("\(a.selection(path).filter { !$0.folder }.count) 个文件"))
                        } else { ContentUnavailableView("选择资源以预览", systemImage: "doc.text.magnifyingglass") }
                    }.frame(minWidth: 460,maxWidth: .infinity,maxHeight: .infinity)
                }.id(ObjectIdentifier(a)).onChange(of: ObjectIdentifier(a), initial: true) { _,_ in
                    expanded.removeAll()
                    var path = session.selection ?? ""
                    while path.contains("/") {
                        path = (path as NSString).deletingLastPathComponent
                        expanded.insert(path)
                    }
                }
                Divider()
                HStack {
                    Text("\(a.entries.filter { !$0.folder }.count) 个文件  ·  \(sizeText(a.entries.reduce(0) { $0 + ($1.asset?.size ?? 0) }))")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("导出所选") { session.export(session.selection) }.disabled(session.selection == nil)
                }.padding(.horizontal,16).padding(.vertical,8)
            } else {
                VStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 110,height: 110)
                    Text("UnityPackage Viewer").font(.largeTitle.bold())
                    Text("拖入 .unitypackage 文件，浏览和导出资源").foregroundStyle(.secondary)
                    Button("打开文件…", action: open).buttonStyle(.borderedProminent).controlSize(.large).padding(.top,10)
                    Text("⌘O").foregroundStyle(.tertiary)
                }.frame(maxWidth: .infinity,maxHeight: .infinity)
            }
        }
        .frame(minWidth: 730,minHeight: 440)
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
            guard session.busy == nil, let provider = providers.first else { return false }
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

    func branch(_ node: Node) -> AnyView {
        if let children = node.children {
            return AnyView(DisclosureGroup(isExpanded: Binding(get: { expanded.contains(node.id) }, set: {
                if $0 { expanded.insert(node.id) } else { expanded.remove(node.id) }
            })) {
                ForEach(children) { child in branch(child) }
            } label: { row(node.name,node.id,true) }.tag(node.id))
        }
        return AnyView(row(node.name,node.id,false))
    }

    func row(_ name: String,_ path: String,_ folder: Bool) -> some View {
        let ext = (name as NSString).pathExtension
        return HStack {
            Image(nsImage: NSWorkspace.shared.icon(for: folder ? .folder : (UTType(filenameExtension: ext) ?? .data)))
                .resizable().frame(width: 17,height: 17)
            Text(verbatim: name).lineLimit(1).truncationMode(.middle)
        }.tag(path).help(path).contextMenu {
            Button("导出…") { session.export(path) }
            Button("复制原始路径") { copyPath(path) }
        }
    }
}
