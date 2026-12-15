import SwiftUI

@main
struct PackLensApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var settings = AppSettings()
    @FocusedValue(\.currentSession) var active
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
                        if let active, active.archive == nil { active.load(url) }
                        else { openWindow(value: WindowRequest(url: url)) }
                    }
                }.keyboardShortcut("o")
                Menu("最近打开") {
                    ForEach(NSDocumentController.shared.recentDocumentURLs,id: \.self) { file in
                        Button(file.lastPathComponent) { openWindow(value: WindowRequest(url: file)) }
                    }
                    Divider()
                    Button("清除菜单") { NSDocumentController.shared.clearRecentDocuments(nil) }
                }
                Divider()
                Button("导出全部…") { active?.export(nil) }
                    .keyboardShortcut("e",modifiers: [.command,.shift])
                    .disabled(active?.archive == nil)
            }
            CommandGroup(after: .pasteboard) {
                Button("查找…") {
                    guard let root = NSApp.keyWindow?.contentView, let text = findText(in: root) else { return }
                    text.window?.makeFirstResponder(text)
                    let sender = NSMenuItem()
                    sender.tag = NSTextFinder.Action.showFindInterface.rawValue
                    text.performFindPanelAction(sender)
                }.keyboardShortcut("f")
            }
        }
    }
    private func findText(in view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, !text.isFieldEditor { return text }
        for child in view.subviews {
            if let found = findText(in: child) { return found }
        }
        return nil
    }
}

private struct SessionKey: FocusedValueKey { typealias Value = Session }
extension FocusedValues {
    var currentSession: Session? {
        get { self[SessionKey.self] }
        set { self[SessionKey.self] = newValue }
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
                if session.archive == nil { session.load(url) } else { openWindow(value: WindowRequest(url: url)) }
            }
        }
        .focusedSceneValue(\.currentSession,session)
        .navigationTitle(session.archive?.source.lastPathComponent ?? "PackLens")
        .onOpenURL { url in
            if session.archive == nil { session.load(url) } else { openWindow(value: WindowRequest(url: url)) }
        }
        .onAppear {
            if let initial, session.archive == nil { session.load(initial) }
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
                if let copy, let url = copy.archive?.source {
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
