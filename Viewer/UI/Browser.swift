import SwiftUI
import UniformTypeIdentifiers

struct BrowserActions {
    let search: @MainActor () -> Void
    var fullText: (@MainActor () -> Void)?
    let path: String?
    let enter: (@MainActor () -> Void)?
}

extension FocusedValues {
    @Entry var browserActions: BrowserActions?
}

extension Session {
    var canGoBack: Bool {
        busy == nil && (comparisons.isEmpty ? !parents.isEmpty : comparisons.count > 1)
    }

    func goBack() {
        guard canGoBack else { return }
        if comparisons.isEmpty { back(to: parents.count - 1) }
        else { comparisons.removeLast() }
    }

    var selectedArchivePath: String? {
        guard comparison == nil, let selection, ArchiveFormat.detect(selection) != nil,
              let item = archive?.entries.first(where: { $0.path == selection }), !item.folder else { return nil }
        return selection
    }

    func exportReport(_ format: ReportFormat) {
        guard let current = comparison?.new ?? archive, busy == nil else { return }
        let pair = comparison
        let panel = NSSavePanel()
        panel.title = "导出分析报告"
        panel.prompt = "导出"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: format.suffix) ?? .plainText]
        let stem = (current.displayName as NSString).deletingPathExtension
        let kind = pair == nil ? "分析报告" : "双包对比报告"
        panel.nameFieldStringValue = "\(stem)-\(kind).\(format.suffix)"
        panel.message = pair == nil ? "包含当前层包信息、体积分布、签名信息及权限。" :
            "包含两侧包信息和当前层全部变更路径，不受筛选影响。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runExport(title: "正在生成分析报告…", destination: url) {
            try AnalysisReport.export(format, archive: current, comparison: pair, to: url)
            return 1
        }
    }

    func export(_ path: String?) {
        guard let a = comparison?.new ?? archive, busy == nil else { return }
        let changes = comparison?.exports
        let protectedSource = comparison?.old.source
        guard changes?.isEmpty != true else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出"
        panel.message = changes == nil ? "选择目标文件夹，将保留包内原始路径" :
            "导出当前层新版全部新增和修改的文件，保留原始路径，不删除目标中的文件。"
        let meta = NSButton(checkboxWithTitle: "同时导出 .meta", target: nil, action: nil)
        if changes != nil { meta.state = .on }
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
        runExport(title: "正在导出…", destination: url) {
            try a.export(changes ?? a.selection(path), to: url, metadata: include, conflict: conflict,
                         protectedSource: protectedSource)
        }
    }

    private func runExport(title: String, destination url: URL, action: @escaping @Sendable () throws -> Int) {
        busy = title
        let work = Task.detached(priority: .userInitiated, operation: action)
        operation = Task {
            defer { busy = nil; operation = nil }
            do {
                count = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                result = url
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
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
    @State private var showingSize = false
    @State private var columns = NavigationSplitViewVisibility.all
    private func focusSearch(_ contents: Bool) {
        if columns == .detailOnly {
            withAnimation(.default, completionCriteria: .removed) {
                columns = .all
            } completion: { session.focusSearch.send(contents) }
        } else { session.focusSearch.send(contents) }
    }

    private var archiveActions: BrowserActions {
        var enter: (@MainActor () -> Void)?
        if let path = session.selectedArchivePath { enter = { session.enter(path) } }
        return BrowserActions(search: { focusSearch(false) }, fullText: { focusSearch(true) },
                              path: session.selection, enter: enter)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let level = session.comparisons.last {
                ComparisonView(session: session, level: level)
                    .id(ObjectIdentifier(level))
            } else if let signing = session.signing {
                SigningView(document: signing.document).id(signing.document.id)
            } else if let a = session.archive {
                ArchiveTrail(session: session)
                NavigationSplitView(columnVisibility: $columns) {
                    ArchiveSidebar(session: session, archive: a, export: session.export)
                    .frame(minWidth: 250, idealWidth: 300, maxWidth: 460)
                    .navigationSplitViewColumnWidth(min: 250, ideal: 300, max: 460)
                } detail: {
                    ResourceDetail(session: session, a: a)
                        .frame(minWidth: 460,maxWidth: .infinity,maxHeight: .infinity)
                }.id(ObjectIdentifier(a))
                .focusedSceneValue(\.browserActions, archiveActions)
                Divider()
                HStack {
                    ArchiveSummary(archive: a)
                    Spacer()
                    Button { session.export(session.selection) } label: {
                        Text("导出所选").shortcutHint(.exportSelection)
                    }.disabled(session.selection == nil)
                        .help("导出所选")
                }.padding(.horizontal,16).padding(.vertical,8)
            } else {
                VStack(spacing: 14) {
                    PackLensLogo(size: 110)
                    Text("PackLens").font(.largeTitle.bold())
                    Text("包镜 · 拖入开发包、归档、二进制库、签名描述文件或证书").foregroundStyle(.secondary)
                    Button(action: open) { Text("打开文件…").shortcutHint(.open) }
                        .buttonStyle(.borderedProminent).controlSize(.large).padding(.top,10)
                    Button { session.chooseComparison() } label: { Text("对比两个包…").shortcutHint(.compare) }
                    Text("也可同时拖入两个包进行对比").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity,maxHeight: .infinity)
            }
        }
        .frame(minWidth: 730,minHeight: 440)
        .background { InitialWindowFocus().allowsHitTesting(false) }
        .toolbar {
            ToolbarItem {
                if session.comparison != nil || session.archive != nil {
                    Button { showingSize = true } label: {
                        Label("体积分析", systemImage: "chart.pie")
                    }.help("分析当前层包体积")
                }
            }
            ToolbarItem {
                if session.comparison != nil || session.archive != nil {
                    Menu {
                        ForEach(ReportFormat.allCases, id: \.self) { format in
                            Button("\(format.rawValue) (.\(format.suffix))…") { session.exportReport(format) }
                        }
                    } label: {
                        Label("导出分析报告", systemImage: "doc.badge.arrow.up")
                    }.help("导出分析报告 · HTML、Markdown、JSON")
                }
            }
            ToolbarItem(placement: .navigation) {
                Button(action: open) { Label("打开", systemImage: "folder").shortcutHint(.open) }.help("打开文件")
            }
            ToolbarItem {
                Button { session.chooseComparison() } label: { Label("对比", systemImage: "arrow.left.arrow.right").shortcutHint(.compare) }
                    .help("对比开发包")
            }
            ToolbarItem {
                if let comparison = session.comparison {
                    Button { session.export(nil) } label: { Text("导出变更…").shortcutHint(.exportAll) }
                        .disabled(comparison.exports.isEmpty)
                } else if session.archive != nil {
                    Button { session.export(nil) } label: { Label("导出全部", systemImage: "square.and.arrow.up").shortcutHint(.exportAll) }
                        .help("导出全部")
                }
            }
        }
        .disabled(session.busy != nil)
        .sheet(isPresented: $showingSize) {
            if let archive = session.comparison?.new ?? session.archive {
                PackageSizeView(archive: archive, comparison: session.comparison) { path in
                    if let level = session.comparisons.last { level.reveal(path) }
                    else { session.reveal(path) }
                }
            }
        }
        .overlay {
            if hovering { RoundedRectangle(cornerRadius: 14).stroke(.tint,lineWidth: 3).padding(8).allowsHitTesting(false) }
            if let title = session.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(title)
                    Button { session.operation?.cancel() } label: { Text("取消").shortcutHint(.cancel) }
                }
                    .padding(24).background(.regularMaterial,in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: $hovering) { providers in
            guard session.busy == nil, (1...2).contains(providers.count) else { return false }
            session.receive(providers)
            return true
        }
        .alert("操作失败",isPresented: present($session.error)) { Button("好") {} }
            message: { Text(session.error ?? "") }
        .alert("已导出 \(session.count) 个文件",isPresented: present($session.result)) {
            Button("在 Finder 中显示") {
                guard let url = session.result else { return }
                if url.hasDirectoryPath { NSWorkspace.shared.open(url) }
                else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Button("完成", role: .cancel) {}
        }
    }

    func present<T>(_ binding: Binding<T?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil },set: { if !$0 { binding.wrappedValue = nil } })
    }
}

@MainActor
func choosePackage(_ action: (URL) -> Void) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = ViewerFile.types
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

// AppKit owns the entire mouse sequence, including cancellation outside the window.
struct ResourceDrag: NSViewRepresentable {
    let archive: Archive
    let item: Resource
    let session: Session

    func makeNSView(context: Context) -> Source { Source() }
    func updateNSView(_ view: Source, context: Context) { view.resource = self }

    final class Source: NSView {
        var resource: ResourceDrag?
        private var origin: NSPoint?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .leftMouseDown,
                  !event.modifierFlags.contains(.control) else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard let resource else { return }
            origin = event.locationInWindow
            resource.session.selection = resource.item.path
            if event.clickCount == 2, ArchiveFormat.detect(resource.item.name) != nil {
                origin = nil
                resource.session.enter(resource.item.path)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let origin, let resource, let slice = resource.item.asset else { return }
            let point = event.locationInWindow
            guard hypot(point.x - origin.x, point.y - origin.y) >= 5 else { return }
            self.origin = nil
            ResourcePromise(archive: resource.archive, name: resource.item.name, slice: slice)
                .begin(in: self, event: event)
        }

        override func mouseUp(with event: NSEvent) { origin = nil }
    }
}

final class ResourcePromise: NSObject, NSFilePromiseProviderDelegate, NSDraggingSource {
    let archive: Archive
    let name: String
    let slice: Slice
    private static let queue = OperationQueue()

    init(archive: Archive, name: String, slice: Slice) {
        self.archive = archive
        self.name = name
        self.slice = slice
    }

    @MainActor func begin(in view: NSView, event: NSEvent) {
        let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? .data
        let provider = NSFilePromiseProvider(fileType: type.conforms(to: .data) ? type.identifier : UTType.data.identifier,
                                             delegate: self)
        provider.userInfo = self // The provider's delegate is weak. Retain the archive until delivery.
        let drag = NSDraggingItem(pasteboardWriter: provider)
        let point = view.convert(event.locationInWindow, from: nil)
        drag.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32),
                              contents: NSWorkspace.shared.icon(for: type))
        view.beginDraggingSession(with: [drag], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }

    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { Self.queue }

    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                                         completionHandler: @escaping (Error?) -> Void) {
        do {
            try archive.write(slice, to: url)
            completionHandler(nil)
        } catch { completionHandler(error) }
    }
}
