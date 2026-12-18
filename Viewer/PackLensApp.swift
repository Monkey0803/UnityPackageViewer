import SwiftUI

@main
struct PackLensApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var settings = AppSettings()
    @FocusedValue(\.browserActions) private var actions
    @FocusedObject var active: Session?
    @Environment(\.openWindow) var openWindow

    var body: some Scene {
        WindowGroup("PackLens", id: "viewer", for: WindowRequest.self) { $request in
            ViewerWindow(initial: request?.url, transfer: { delegate.take(request?.transfer) })
                .preferredColorScheme(settings.scheme)
        }
        .defaultSize(width: 1080,height: 700)
        .onChange(of: settings.showMenuBar, initial: true) { _, visible in
            delegate.configure(settings: settings, visible: visible, open: openWindow)
        }
        .commands {
            CommandGroup(after: .toolbar) {
                PreferenceItems(settings: settings)
            }
            CommandGroup(after: .newItem) {
                Button("打开…") {
                    choosePackage { url in
                        if let active, active.source == nil, active.comparison == nil { active.load(url) }
                        else { openWindow(value: WindowRequest(url: url)) }
                    }
                }.keyboardShortcut(BrowserShortcut.open.binding)
                Menu("最近打开") {
                    ForEach(NSDocumentController.shared.recentDocumentURLs,id: \.self) { file in
                        Button(file.lastPathComponent) { openWindow(value: WindowRequest(url: file)) }
                    }
                    Divider()
                    Button("清除菜单") { NSDocumentController.shared.clearRecentDocuments(nil) }
                }
                Divider()
                Button("对比开发包…") { active?.chooseComparison() }
                    .keyboardShortcut(BrowserShortcut.compare.binding)
                    .disabled(active == nil || active?.busy != nil)
                Button("导出所选…") {
                    if let path = actions?.path, active?.comparison == nil { active?.export(path) }
                }
                .keyboardShortcut(BrowserShortcut.exportSelection.binding)
                .disabled(active?.busy != nil || active?.comparison != nil || actions?.path == nil)
                Button(active?.comparison == nil ? "导出全部…" : "导出变更…") { active?.export(nil) }
                    .keyboardShortcut(BrowserShortcut.exportAll.binding)
                    .disabled(active?.busy != nil || (active?.comparison?.exports.isEmpty ?? (active?.archive == nil)))
                Button("取消当前任务") { active?.operation?.cancel() }
                    .keyboardShortcut(BrowserShortcut.cancel.binding)
                    .disabled(active?.busy == nil)
            }
            CommandMenu("浏览") {
                Button("搜索路径") { actions?.search() }
                    .keyboardShortcut(BrowserShortcut.search.binding)
                    .disabled(active?.busy != nil || actions == nil)
                Button("包内全文搜索") { actions?.fullText?() }
                    .keyboardShortcut(BrowserShortcut.fullText.binding)
                    .disabled(active?.busy != nil || actions?.fullText == nil)
                Button("复制原始路径") {
                    if let path = actions?.path { copyText(path) }
                }
                .keyboardShortcut(BrowserShortcut.copyPath.binding)
                .disabled(active?.busy != nil || actions?.path == nil)
                Divider()
                Button("返回上层") { active?.goBack() }
                    .keyboardShortcut(BrowserShortcut.back.binding)
                    .disabled(active?.canGoBack != true)
                Button(active?.comparison == nil ? "进入归档" : "进入对比") { actions?.enter?() }
                    .keyboardShortcut(BrowserShortcut.enter.binding)
                    .disabled(active?.busy != nil || actions?.enter == nil)
            }
            CommandGroup(after: .pasteboard) {
                Button("查找…") {
                    DocumentFind.show(in: NSApp.keyWindow)
                }.keyboardShortcut(BrowserShortcut.find.binding)
            }
        }
    }
}

struct ViewerWindow: View {
    let initial: URL?
    @StateObject private var session: Session

    init(initial: URL?, transfer: @escaping @MainActor () -> Session?) {
        self.initial = initial
        _session = StateObject(wrappedValue: transfer() ?? Session())
    }

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Browser(session: session) {
            choosePackage { url in
                if session.source == nil && session.comparison == nil { session.load(url) } else { openWindow(value: WindowRequest(url: url)) }
            }
        }
        .focusedSceneObject(session)
        .navigationTitle(session.comparison == nil ? session.source?.lastPathComponent ?? "PackLens" : "双包对比")
        .onOpenURL { url in
            if session.source == nil && session.comparison == nil { session.load(url) } else { openWindow(value: WindowRequest(url: url)) }
        }
        .onAppear {
            if let initial, session.source == nil { session.load(initial) }
        }
        .onDisappear { session.operation?.cancel() }
    }
}

struct WindowRequest: Codable, Hashable {
    let url: URL
    var transfer: UUID?
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menu: MenuBar?
    private var transfers = [UUID: Session]()

    func configure(settings: AppSettings, visible: Bool, open: OpenWindowAction) {
        if menu == nil {
            menu = MenuBar(settings: settings) { [weak self] copy in
                if let copy, let url = copy.source {
                    let id = UUID()
                    self?.transfers[id] = copy
                    open(value: WindowRequest(url: url, transfer: id))
                } else {
                    open(id: "viewer")
                }
            }
        }
        menu?.setVisible(visible)
    }

    func take(_ id: UUID?) -> Session? {
        guard let id else { return nil }
        return transfers.removeValue(forKey: id)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task.detached(priority: .utility) { DiskImageReader.recoverInterruptedReads() }
        let event = NSAppleEventManager.shared().currentAppleEvent
        guard event?.eventID == kAEOpenApplication,
              event?.paramDescriptor(forKeyword: keyAELaunchedAsLogInItem) != nil else { return }
        // SwiftUI has already created its default window by this point.
        for window in NSApp.windows where window.canBecomeMain { window.close() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        menu?.settings.refresh()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let window = sender.windows.first(where: { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }) {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            menu?.presentWindow(nil)
        }
        return false
    }
}
