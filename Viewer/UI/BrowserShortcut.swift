import SwiftUI

enum BrowserShortcut: CaseIterable {
    case open, compare, search, fullText, find, copyPath, back, enter, exportSelection, exportAll, cancel
    case openInWindow, closeFile

    var binding: KeyboardShortcut {
        switch self {
        case .open: KeyboardShortcut("o")
        case .compare: KeyboardShortcut("d", modifiers: [.shift, .command])
        case .search: KeyboardShortcut("f", modifiers: [.shift, .command])
        case .fullText: KeyboardShortcut("f", modifiers: [.option, .command])
        case .find: KeyboardShortcut("f")
        case .copyPath: KeyboardShortcut("c", modifiers: [.option, .command])
        case .back: KeyboardShortcut("[")
        case .enter: KeyboardShortcut("]")
        case .exportSelection: KeyboardShortcut("e", modifiers: [.option, .command])
        case .exportAll: KeyboardShortcut("e", modifiers: [.shift, .command])
        case .cancel: KeyboardShortcut(".")
        case .openInWindow: KeyboardShortcut(.return, modifiers: .command)
        case .closeFile: KeyboardShortcut("w")
        }
    }

    var symbols: String {
        let shortcut = binding
        let key = shortcut.key == .return ? "↩" : String(shortcut.key.character).uppercased()
        return (shortcut.modifiers.contains(.option) ? "⌥" : "")
            + (shortcut.modifiers.contains(.shift) ? "⇧" : "") + "⌘" + key
    }

    #if !QUICK_LOOK
    static func match(_ event: NSEvent) -> Self? {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.contains(.command), !flags.contains(.control),
              let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        return allCases.first { action in
            let shortcut = action.binding
            return flags.contains(.shift) == shortcut.modifiers.contains(.shift)
                && flags.contains(.option) == shortcut.modifiers.contains(.option)
                && key == String(shortcut.key.character)
        }
    }
    #endif
}

extension View {
    @ViewBuilder
    func shortcutHint(_ action: BrowserShortcut, visible: Bool = true) -> some View {
        #if QUICK_LOOK
        self
        #else
        HStack(spacing: 6) {
            if visible {
                Text(verbatim: action.symbols)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.85))
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            self
        }.contentShape(Rectangle())
        #endif
    }
}

#if !QUICK_LOOK
struct DocumentFindButton: View {
    var body: some View {
        Button { DocumentFind.show(in: NSApp.keyWindow) } label: {
            ActionIcon("magnifyingglass").shortcutHint(.find)
        }
        .buttonStyle(.borderless)
        .help("查找文本").accessibilityLabel("查找文本")
    }
}

@MainActor
enum DocumentFind {
    static func show(in window: NSWindow?) {
        guard let root = window?.contentView, let text = document(in: root) else { return }
        window?.makeFirstResponder(text)
        let sender = NSMenuItem()
        sender.tag = NSTextFinder.Action.showFindInterface.rawValue
        text.performFindPanelAction(sender)
    }

    private static func document(in view: NSView) -> NSTextView? {
        guard !view.isHidden else { return nil }
        if let text = view as? NSTextView, !text.isFieldEditor { return text }
        for child in view.subviews {
            if let found = document(in: child) { return found }
        }
        return nil
    }
}
#endif
