import SwiftUI

enum PreviewMotion {
    static let hover = 0.16
    static let receive = 0.22
    static let reveal = 0.32
    static let fade = 0.18
    static let delay = Duration.milliseconds(80)
    static let progressDelay = Duration.milliseconds(250)
}

@MainActor
final class MenuBar: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private var item: NSStatusItem?
    private var keyMonitor: Any?
    private var revealTask: Task<Void, Never>?
    private(set) var session = Session()
    let settings: AppSettings
    let openWindow: (Session?) -> Void

    init(settings: AppSettings, openWindow: @escaping (Session?) -> Void) {
        self.settings = settings
        self.openWindow = openWindow
        super.init()
        popover.behavior = .transient
        popover.delegate = self
    }

    func setVisible(_ visible: Bool) {
        guard visible != (item != nil) else { return }
        if !visible, let item {
            if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
            dragMonitor = nil
            target?.orderOut(nil)
            target = nil
            hide()
            reset()
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
            return
        }
        let item = NSStatusBar.system.statusItem(withLength: 32)
        self.item = item
        guard let button = item.button else { return }
        button.setAccessibilityLabel("PackLens")
        button.target = self
        button.action = #selector(toggle)
        let icon = PackageIcon(frame: button.bounds)
        icon.autoresizingMask = [.width, .height]
        icon.available = { [weak self] in self?.session.busy == nil }
        icon.accept = { [weak self] url in self?.receive(url) }
        button.addSubview(icon)
        if #available(macOS 26, *) { trackDrag(over: button, icon: icon) }
    }

    // Recent menu bar hosts can omit drag callbacks. Place a local destination over
    // our button only during a nearby drag, leaving ordinary clicks to AppKit.
    private var dragMonitor: Any?
    private var target: NSPanel?

    private func trackDrag(over button: NSStatusBarButton, icon: PackageIcon) {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        // Fully clear windows are excluded from drag hit testing.
        panel.backgroundColor = NSColor.black.withAlphaComponent(0.02)
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let receiver = DropReceiver()
        receiver.icon = icon
        panel.contentView = receiver
        target = panel
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) {
            [weak button, weak panel] event in
            guard let panel, let button, let window = button.window else { return }
            let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
            // Mouse-up can arrive before Finder delivers performDragOperation.
            if event.type == .leftMouseUp {
                if panel.isVisible {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak panel] in
                        if NSEvent.pressedMouseButtons & 1 == 0 { panel?.orderOut(nil) }
                    }
                }
                return
            }
            guard rect.insetBy(dx: -24, dy: -60).contains(NSEvent.mouseLocation) else {
                if panel.isVisible { panel.orderOut(nil) }
                return
            }
            if !panel.isVisible && NSPasteboard(name: .drag).availableType(from: [.fileURL]) == nil { return }
            if panel.frame != rect { panel.setFrame(rect, display: false) }
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    @objc private func toggle() {
        if popover.isShown || revealTask != nil { hide() } else { show() }
    }

    func hide() {
        revealTask?.cancel()
        revealTask = nil
        popover.performClose(nil)
    }

    func reset() {
        session.operation?.cancel()
        session = Session()
        if popover.isShown { render(animated: false) }
    }

    func choose() {
        hide()
        NSApp.activate()
        choosePackage { session.load($0) }
        show()
    }

    func presentWindow(_ source: Session?) {
        hide()
        NSApp.activate()
        openWindow(source?.copyForWindow())
    }

    func receive(_ url: URL) {
        guard session.busy == nil else { return }
        session.load(url)
        guard !popover.isShown else { return }
        revealTask?.cancel()
        revealTask = Task { [weak self] in
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                try? await Task.sleep(for: PreviewMotion.delay)
            }
            guard !Task.isCancelled else { return }
            self?.revealTask = nil
            self?.show(animated: true)
        }
    }

    private func render(animated: Bool) {
        let screen = item?.button?.window?.screen ?? NSScreen.main
        let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 650)
        let size = NSSize(width: min(820, frame.width - 32), height: min(540, frame.height - 48))
        // Keep the point of origin aligned even when AppKit shifts the popover near a screen edge.
        let center = item?.button?.window?.frame.midX ?? frame.midX
        let left = min(max(center - size.width / 2, frame.minX + 16), frame.maxX - size.width - 16)
        let anchor = UnitPoint(x: min(1, max(0, (center - left) / size.width)), y: 0)
        let view = QuickPreview(session: session, settings: settings, menu: self,
                                animated: animated, anchor: anchor)
            .frame(width: size.width, height: size.height)
        popover.contentViewController = NSHostingController(rootView: view)
        popover.contentSize = size
    }

    private func show(animated: Bool = false) {
        guard let button = item?.button, !popover.isShown else { return }
        settings.refresh()
        render(animated: animated)
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        installKeyMonitor()
    }

    // Capture command keys before the app menu can target a background document.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.popover.isShown,
                  let window = self.popover.contentViewController?.view.window,
                  window.isKeyWindow, event.window == nil || event.window === window,
                  let action = BrowserShortcut.match(event) else { return event }
            if !event.isARepeat { self.perform(action, in: window) }
            return nil
        }
    }

    func perform(_ action: BrowserShortcut, in window: NSWindow) {
        if action == .cancel {
            session.operation?.cancel()
            return
        }
        guard session.busy == nil else { return }
        if action == .open {
            choose()
            return
        }
        guard session.source != nil else { return }
        switch action {
        case .closeFile: reset()
        case .openInWindow: presentWindow(session)
        case .search, .fullText: session.focusSearch.send(action == .fullText)
        case .find: DocumentFind.show(in: window)
        case .copyPath:
            if let path = session.selection { copyText(path) }
        case .back: session.goBack()
        case .enter:
            if let path = session.selectedArchivePath { session.enter(path) }
        case .compare, .exportAll, .exportSelection, .open, .cancel: break
        }
    }

    func popoverDidClose(_ notification: Notification) {
        guard !popover.isShown else { return }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        popover.contentViewController = nil
    }
}

final class PackageIcon: NSView {
    var available: () -> Bool = { true }
    var accept: (URL) -> Void = { _ in }
    private let symbol = NSImageView()
    private let halo = CALayer()
    private(set) var hovering = false
    private var restoreSymbol: Task<Void, Never>?
    private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        wantsLayer = true
        layer?.cornerRadius = 6
        halo.opacity = 0
        halo.cornerRadius = 9
        halo.backgroundColor = NSColor.controlAccentColor.cgColor
        layer?.addSublayer(halo)
        symbol.wantsLayer = true
        symbol.symbolConfiguration = .init(pointSize: 15, weight: .medium)
        addSubview(symbol)
        setSymbol("shippingbox")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        symbol.frame = NSRect(x: bounds.midX - 11, y: bounds.midY - 10, width: 22, height: 20)
        halo.frame = bounds.insetBy(dx: (bounds.width - 18) / 2, dy: (bounds.height - 18) / 2)
    }

    override func mouseDown(with event: NSEvent) { (superview as? NSButton)?.performClick(nil) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func setSymbol(_ name: String) {
        symbol.image = NSImage(systemSymbolName: name, accessibilityDescription: "PackLens")
    }

    private func candidate(_ info: NSDraggingInfo) -> URL? {
        let items = info.draggingPasteboard.pasteboardItems
        guard available(), info.draggingSourceOperationMask.contains(.copy),
              items?.count == 1, let string = items?.first?.string(forType: .fileURL),
              let url = URL(string: string), PackageDrop.accepts(url) else { return nil }
        return url
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        highlight(candidate(sender) != nil)
        return hovering ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { highlight(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { highlight(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { candidate(sender) != nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let url = candidate(sender)
        highlight(false)
        guard let url else { return false }
        setSymbol("checkmark.circle.fill")
        restoreSymbol?.cancel()
        restoreSymbol = Task { [weak self] in
            try? await Task.sleep(for: .seconds(PreviewMotion.receive))
            if !Task.isCancelled { self?.setSymbol("shippingbox") }
        }
        if !reduced {
            let bounce = CAKeyframeAnimation(keyPath: "transform.scale")
            bounce.values = [1.12, 0.88, 1.06, 1]
            bounce.keyTimes = [0, 0.36, 0.73, 1]
            bounce.duration = PreviewMotion.receive
            bounce.calculationMode = .cubic
            symbol.layer?.add(bounce, forKey: "scale")
            let pulse = CABasicAnimation(keyPath: "transform.scale")
            pulse.fromValue = 0.55
            pulse.toValue = 1.7
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.55
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [pulse, fade]
            group.duration = PreviewMotion.reveal
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            halo.add(group, forKey: "pulse")
        }
        accept(url)
        return true
    }

    private func highlight(_ value: Bool) {
        guard hovering != value else { return }
        restoreSymbol?.cancel()
        hovering = value
        setSymbol(value ? "shippingbox.fill" : "shippingbox")
        let tint = NSColor.controlAccentColor.withAlphaComponent(value ? 0.24 : 0).cgColor
        let background = CABasicAnimation(keyPath: "backgroundColor")
        background.fromValue = layer?.presentation()?.backgroundColor ?? NSColor.clear.cgColor
        background.toValue = tint
        background.duration = PreviewMotion.hover
        layer?.backgroundColor = tint
        layer?.add(background, forKey: "tint")
        guard let icon = symbol.layer else { return }
        let scale = value && !reduced ? 1.12 : 1.0
        let motion = CABasicAnimation(keyPath: "transform.scale")
        motion.fromValue = icon.presentation()?.value(forKeyPath: "transform.scale") ?? 1
        motion.toValue = scale
        motion.duration = PreviewMotion.hover
        motion.timingFunction = CAMediaTimingFunction(name: .easeOut)
        icon.transform = CATransform3DMakeScale(scale, scale, 1)
        if !reduced { icon.add(motion, forKey: "scale") }
    }
}

private final class DropReceiver: NSView {
    weak var icon: PackageIcon?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        icon?.draggingEntered(sender) ?? []
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        icon?.draggingUpdated(sender) ?? []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { icon?.draggingExited(sender) }
    override func draggingEnded(_ sender: NSDraggingInfo) {
        icon?.draggingEnded(sender)
    }
    override func mouseDown(with event: NSEvent) {
        window?.orderOut(nil)
        icon?.mouseDown(with: event)
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        icon?.prepareForDragOperation(sender) ?? false
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        icon?.performDragOperation(sender) ?? false
    }
}
