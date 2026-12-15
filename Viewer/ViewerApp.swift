import SwiftUI

@main
struct ViewerApp: App {
    @AppStorage("appearance") private var appearance = "system"
    @FocusedValue(\.currentSession) var active
    @Environment(\.openWindow) var openWindow

    var body: some Scene {
        WindowGroup("UnityPackage Viewer", for: URL.self) { $url in
            ViewerWindow(initial: url)
                .preferredColorScheme(appearance == "dark" ? .dark : (appearance == "light" ? .light : nil))
        }
        .defaultSize(width: 1080,height: 700)
        .commands {
            CommandGroup(after: .toolbar) {
                Picker("外观", selection: $appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
            }
            CommandGroup(after: .newItem) {
                Button("打开…") {
                    choosePackage { url in
                        if let active, active.archive == nil { active.load(url) }
                        else { openWindow(value: url) }
                    }
                }.keyboardShortcut("o")
                Menu("最近打开") {
                    ForEach(NSDocumentController.shared.recentDocumentURLs,id: \.self) { file in
                        Button(file.lastPathComponent) { openWindow(value: file) }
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

@MainActor
func choosePackage(_ action: (URL) -> Void) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.unityPackage]
    if panel.runModal() == .OK, let url = panel.url { action(url) }
}

struct ViewerWindow: View {
    let initial: URL?
    @StateObject private var session = Session()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Browser(session: session) {
            choosePackage { url in
                if session.archive == nil { session.load(url) } else { openWindow(value: url) }
            }
        }
        .focusedSceneValue(\.currentSession,session)
        .navigationTitle(session.archive?.source.lastPathComponent ?? "UnityPackage Viewer")
        .onOpenURL { url in
            if session.archive == nil { session.load(url) } else { openWindow(value: url) }
        }
        .onAppear { if let initial, session.archive == nil { session.load(initial) } }
        .onDisappear { session.operation?.cancel() }
    }
}
