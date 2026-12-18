import AppKit
import SwiftUI
import XCTest

@MainActor
private final class DropInfoFixture: NSObject, NSDraggingInfo {
  let draggingDestinationWindow: NSWindow?
  let draggingSourceOperationMask: NSDragOperation = .copy
  var draggingLocation: NSPoint
  var draggedImageLocation: NSPoint { draggingLocation }
  nonisolated var draggedImage: NSImage? { nil }
  let draggingPasteboard = NSPasteboard.withUniqueName()
  var draggingSource: Any? { nil }
  private static var sequence = 0
  let draggingSequenceNumber: Int
  var draggingFormation: NSDraggingFormation = .default
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  var springLoadingHighlight: NSSpringLoadingHighlight = .none
  func resetSpringLoading() {}
  func slideDraggedImage(to screenPoint: NSPoint) {}
  override nonisolated func namesOfPromisedFilesDropped(atDestination dropDestination: URL)
    -> [String]?
  { nil }
  func enumerateDraggingItems(
    options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
    classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {
    var stop: ObjCBool = false
    let objects =
      draggingPasteboard.readObjects(forClasses: classArray, options: searchOptions) ?? []
    for (index, object) in objects.enumerated() {
      if let writer = object as? NSPasteboardWriting {
        block(NSDraggingItem(pasteboardWriter: writer), index, &stop)
        if stop.boolValue { break }
      }
    }
  }
  init(_ destination: NSWindow, point: NSPoint, url: URL) {
    Self.sequence += 1
    draggingSequenceNumber = Self.sequence
    draggingDestinationWindow = destination
    draggingLocation = point
    super.init()
    draggingPasteboard.clearContents()
    draggingPasteboard.setString(url.absoluteString, forType: .fileURL)
  }
}

@MainActor
final class WindowDropTests: XCTestCase {
  private func documentText(in node: NSView) -> NSTextView? {
    if let text = node as? NSTextView, !text.isFieldEditor { return text }
    for child in node.subviews {
      if let found = documentText(in: child) { return found }
    }
    return nil
  }

  private func visibleCenter<T: NSView>(of type: T.Type, in view: NSView) -> NSPoint? {
    guard !view.isHidden else { return nil }
    if view is T, !view.visibleRect.isEmpty {
      let rect = view.visibleRect
      return view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    }
    for child in view.subviews {
      if let center = visibleCenter(of: type, in: child) { return center }
    }
    return nil
  }

  private func destination(in view: NSView, at point: NSPoint) -> NSView? {
    guard !view.isHidden, view.bounds.contains(view.convert(point, from: nil)) else { return nil }
    for child in view.subviews.reversed() {
      if let match = destination(in: child, at: point) { return match }
    }
    let types = view.registeredDraggedTypes
    return types.contains(where: {
      [.fileURL, .init("public.item"), .init("public.data")].contains($0)
    }) ? view : nil
  }

  private func window() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    return window
  }

  func testWindowDrop() async throws {
    let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("mn_test1210.unitypackage")
    try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path))
    _ = NSApplication.shared
    let source = window()
    let receiver = window()
    defer {
      source.close()
      receiver.close()
    }
    source.representedURL = sample
    let session = Session()
    let host = NSHostingView(rootView: Browser(session: session, open: {}))
    receiver.contentView = host
    receiver.layoutIfNeeded()

    // Deliver AppKit's destination callbacks directly. No global mouse or shared clipboard.
    func drop(at point: NSPoint, cancel: Bool = false) async throws {
      let previous = session.archive
      for _ in 0..<100 where destination(in: host, at: point) == nil {
        try await Task.sleep(for: .milliseconds(20))
      }
      let target = try XCTUnwrap(destination(in: host, at: point))
      let info = DropInfoFixture(receiver, point: point, url: try XCTUnwrap(source.representedURL))
      defer { info.draggingPasteboard.releaseGlobally() }
      XCTAssertEqual(target.window, receiver)
      XCTAssertTrue(target.draggingEntered(info).contains(.copy))
      XCTAssertTrue(target.draggingUpdated(info).contains(.copy))
      if cancel {
        target.draggingExited(info)
        XCTAssertNil(session.operation)
        XCTAssertTrue(session.archive === previous)
        return
      }
      XCTAssertTrue(target.prepareForDragOperation(info))
      XCTAssertTrue(target.performDragOperation(info))
      target.concludeDragOperation(info)
      for _ in 0..<150 {
        if session.archive !== previous || session.error != nil { break }
        try await Task.sleep(for: .milliseconds(20))
      }
      XCTAssertNil(session.error)
      let loaded = try XCTUnwrap(session.archive)
      XCTAssertFalse(loaded === previous)
      XCTAssertEqual(loaded.source.path, sample.path)
      XCTAssertEqual(loaded.entries.count, 4)
      XCTAssertEqual(session.nodes.first?.name, "Assets")
      XCTAssertNil(session.selection)
      session.reveal("Assets/Plugins/Android/assets/google-services.json")
    }

    try await drop(at: NSPoint(x: 460, y: 280), cancel: true)
    try await drop(at: NSPoint(x: 460, y: 280))
    for _ in 0..<100 {
      receiver.layoutIfNeeded()
      if visibleCenter(of: NSTextView.self, in: host) != nil
        && visibleCenter(of: NSOutlineView.self, in: host) != nil
      {
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    try await drop(at: XCTUnwrap(visibleCenter(of: NSTextView.self, in: host)))
    try await drop(at: XCTUnwrap(visibleCenter(of: NSOutlineView.self, in: host)))
  }
}

extension WindowDropTests {
  func testIndependentWindowsInBothAppearances() async throws {
    _ = NSApplication.shared
    let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("mn_test1210.unitypackage")
    try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path))
    let first = Session(), second = Session()
    let left = window(), right = window()
    defer { left.close(); right.close() }
    for (window, session, appearance) in [(left, first, NSAppearance.Name.aqua),
                                         (right, second, NSAppearance.Name.darkAqua)] {
      window.appearance = NSAppearance(named: appearance)
      window.setContentSize(NSSize(width: 730, height: 440))
      let host = NSHostingView(rootView: Browser(session: session, open: {}))
      window.contentView = host
      session.load(sample)
      await session.operation?.value
      XCTAssertNil(session.selection)
      session.reveal("Assets/Plugins/Android/assets/google-services.json")
      for _ in 0..<100 {
        window.layoutIfNeeded()
        if visibleCenter(of: NSTextView.self, in: host) != nil { break }
        try await Task.sleep(for: .milliseconds(20))
      }
      XCTAssertEqual(host.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), appearance)
      XCTAssertNotNil(visibleCenter(of: NSTextView.self, in: host))
      XCTAssertNotNil(visibleCenter(of: NSOutlineView.self, in: host))
    }
    first.query = "sample"
    XCTAssertTrue(second.query.isEmpty)
    XCTAssertFalse(first.archive === second.archive)
  }
}

extension WindowDropTests {
  func testMenuBarDragAcceptanceAndExit() throws {
    _ = NSApplication.shared
    let target = window()
    defer { target.close() }
    let icon = PackageIcon(frame: NSRect(x: 0, y: 0, width: 32, height: 22))
    target.contentView = icon
    var accepted = [URL]()
    icon.accept = { accepted.append($0) }
    let file = URL(fileURLWithPath: "/tmp/test.aar")
    let info = DropInfoFixture(target, point: .zero, url: file)
    defer { info.draggingPasteboard.releaseGlobally() }
    XCTAssertEqual(icon.draggingEntered(info), .copy)
    XCTAssertTrue(icon.hovering)
    icon.draggingExited(info)
    XCTAssertFalse(icon.hovering)
    XCTAssertTrue(accepted.isEmpty)
    XCTAssertTrue(icon.performDragOperation(info))
    XCTAssertFalse(icon.hovering)
    icon.available = { false }
    XCTAssertEqual(icon.draggingUpdated(info), [])
    XCTAssertFalse(icon.performDragOperation(info))
    icon.available = { true }
    info.draggingPasteboard.clearContents()
    info.draggingPasteboard.writeObjects([file as NSURL, file as NSURL])
    XCTAssertEqual(icon.draggingEntered(info), [])
    XCTAssertFalse(icon.performDragOperation(info))
    for bad in ["file:///tmp/test.txt", "file:///tmp/test.zip/", "https://example.org/test.zip"] {
      info.draggingPasteboard.clearContents()
      info.draggingPasteboard.setString(bad, forType: .fileURL)
      XCTAssertEqual(icon.draggingEntered(info), [])
      XCTAssertFalse(icon.performDragOperation(info))
    }
    XCTAssertEqual(accepted, [file])
  }

  func testQuickPreviewAndFailedReplacement() async throws {
    _ = NSApplication.shared
    let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("mn_test1210.unitypackage")
    try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path))
    let target = window()
    defer { target.close() }
    let session = Session()
    session.load(sample)
    await session.operation?.value
    XCTAssertNil(session.selection)
    session.reveal("Assets/Plugins/Android/assets/google-services.json")
    let original = try XCTUnwrap(session.archive)
    let host = NSHostingView(rootView: QuickPreview(session: session, settings: AppSettings(),
      menu: nil, animated: true, anchor: .top).frame(width: 820, height: 540))
    target.contentView = host
    for _ in 0..<100 {
      target.layoutIfNeeded()
      if visibleCenter(of: NSTextView.self, in: host) != nil { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertNotNil(visibleCenter(of: NSTextView.self, in: host))
    XCTAssertNotNil(visibleCenter(of: NSOutlineView.self, in: host))
    let text = try XCTUnwrap(documentText(in: host))
    let scroll = try XCTUnwrap(text.enclosingScrollView)
    let ruler = try XCTUnwrap(scroll.verticalRulerView as? LineRuler)
    for appearance in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
      target.appearance = NSAppearance(named: appearance)
      target.setContentSize(NSSize(width: 820, height: 540))
      text.scrollToEndOfDocument(nil)
      await Task.yield()
      target.layoutIfNeeded()
      let gutter = host.convert(ruler.viewport, from: ruler)
      let body = host.convert(scroll.contentView.bounds, from: scroll.contentView)
      XCTAssertEqual(gutter.minY, body.minY, accuracy: 1)
      XCTAssertEqual(gutter.maxY, body.maxY, accuracy: 1)
    }
    session.load(sample.appendingPathExtension("missing.zip"))
    await session.operation?.value
    XCTAssertNotNil(session.error)
    XCTAssertTrue(session.archive === original)
    XCTAssertNil(session.loadingName)
    XCTAssertNil(session.busy)
    session.load(sample)
    session.operation?.cancel()
    await session.operation?.value
    XCTAssertNil(session.error)
    XCTAssertTrue(session.archive === original)
  }
}

extension WindowDropTests {
  func testRulerClipsAndTracksWrappedText() async throws {
    _ = NSApplication.shared
    let target = window()
    defer { target.close() }
    let lines = (1...150).map { $0 == 25 ? String(repeating: "wrapped ", count: 50) : "line \($0)" }
    let host = NSHostingView(rootView: TextPane(content: lines.joined(separator: "\n")))
    target.contentView = host
    target.setContentSize(NSSize(width: 420, height: 210))
    target.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    let text = try XCTUnwrap(documentText(in: host))
    let scroll = try XCTUnwrap(text.enclosingScrollView)
    let ruler = try XCTUnwrap(scroll.verticalRulerView as? LineRuler)
    let layout = try XCTUnwrap(text.layoutManager)
    layout.ensureLayout(for: try XCTUnwrap(text.textContainer))
    XCTAssertTrue(scroll.clipsToBounds && ruler.clipsToBounds)
    XCTAssertEqual(ruler.labels(in: ruler.bounds).first?.0, 1)
    XCTAssertGreaterThanOrEqual(ruler.ruleThickness, 36)
    XCTAssertLessThan(ruler.ruleThickness, 60)
    for row in [21, 75, 22, 140, 1, 20] {
      let location = (text.string as NSString).range(of: "line \(row)\n").location
      guard location != NSNotFound else { return XCTFail("Missing test row") }
      let glyph = layout.glyphIndexForCharacter(at: location)
      let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
      text.scroll(NSPoint(x: 0, y: fragment.minY + 4))
      target.layoutIfNeeded()
      let labels = ruler.labels(in: ruler.bounds)
      XCTAssertFalse(labels.isEmpty)
      XCTAssertEqual(Set(labels.map(\.0)).count, labels.count)
      XCTAssertTrue(labels.allSatisfy { ruler.viewport.intersects($0.1) })
      let frame = try XCTUnwrap(labels.first { $0.0 == row }?.1)
      let actual = ruler.convert(frame, to: text)
      XCTAssertEqual(actual.minY, fragment.minY + text.textContainerOrigin.y, accuracy: 0.5)
      XCTAssertTrue(ruler.labels(in: ruler.bounds.offsetBy(dx: 0, dy: -ruler.bounds.height)).isEmpty)
    }
    host.rootView = TextPane(content: "one\ntwo\nthree")
    try await Task.sleep(for: .milliseconds(100))
    target.layoutIfNeeded()
    XCTAssertEqual(ruler.labels(in: ruler.bounds).map(\.0), [1, 2, 3])
    ruler.update(String(repeating: "x\n", count: 100000))
    XCTAssertGreaterThan(ruler.ruleThickness, 50)
  }
}

extension WindowDropTests {
  func testInitialWindowFocusDoesNotOverrideSubsequentNavigation() async throws {
    _ = NSApplication.shared
    try XCTSkipIf(NSWorkspace.shared.isVoiceOverEnabled)
    let target = window()
    defer { target.close() }
    let root = try XCTUnwrap(target.contentView)
    let action = NSButton(title: "设置", target: nil, action: nil)
    let editor = NSTextView(frame: root.bounds)
    root.addSubview(action)
    root.addSubview(editor)
    let anchor = InitialWindowFocus.Anchor()
    root.addSubview(anchor)
    XCTAssertTrue(target.makeFirstResponder(action))
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertFalse(target.firstResponder === action)
    XCTAssertTrue(target.makeFirstResponder(action))
    target.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertTrue(target.firstResponder === action)
    anchor.removeFromSuperview()
    root.addSubview(anchor)
    XCTAssertTrue(target.makeFirstResponder(editor))
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertTrue(target.firstResponder === editor)
  }
}

extension WindowDropTests {
  func testJSONFoldLineNumbersAndOffsets() throws {
    let original = #"""
    {
      "Plist": {
        "En": {
          "Camera": "📷 \" } [",
          "items": [
            true,
            null
          ]
        },
        "Jp": {
          "Camera": "写真"
        }
      }
    }
    """#
    var folds = JSONFolds(original, lines: false)
    XCTAssertEqual(Set(folds.regions.keys), [1, 2, 3, 5, 10])
    folds.toggle(5)
    folds.toggle(3)
    let compact = folds.render()
    XCTAssertTrue(compact.contains(#""En": { … },"#))
    XCTAssertEqual(folds.lineNumbers, [1, 2, 3, 10, 11, 12, 13, 14])
    let jp = (original as NSString).range(of: "写真")
    XCTAssertEqual(folds.visibleRange(jp), (compact as NSString).range(of: "写真"))
    XCTAssertEqual(folds.sourceRange(folds.visibleRange(jp)), jp)
    folds.toggle(3)
    XCTAssertTrue(folds.render().contains(#""items": [ … ]"#))
    folds.setAll(collapsed: true)
    XCTAssertEqual(folds.render(), "{ … }")
    XCTAssertEqual(folds.sourceRange(NSRange(location: 0, length: 5)).length, original.utf16.count)
    XCTAssertTrue(folds.reveal(jp))
    XCTAssertEqual(folds.collapsed, [3, 5])
    XCTAssertEqual(folds.render(), compact)
    folds.setAll(collapsed: false)
    XCTAssertEqual(folds.render(), original)
  }

  func testMalformedJSONLinesDoNotSwallowAdjacentFolds() throws {
    let raw = "{\"items\":[{},1]}\nnot JSON {\n[2,3]\n}\n\"[escaped]\"\n{\"incomplete\""
    let formatted = try XCTUnwrap(DocumentPreview.jsonLines(raw, truncated: true))
    var folds = JSONFolds(formatted, lines: true)
    XCTAssertEqual(folds.regions.count, 3)
    folds.setAll(collapsed: true)
    let compact = folds.render()
    XCTAssertEqual(compact, "{ … }\n\nnot JSON {\n\n[ … ]\n\n}\n\n\"[escaped]\"")
    let selection = (compact as NSString).range(of: "[ … ]")
    XCTAssertEqual((formatted as NSString).substring(with: folds.sourceRange(selection)), "[\n  2,\n  3\n]")
    XCTAssertEqual(folds.sourceRange(NSRange(location: 0, length: compact.utf16.count)).length, formatted.utf16.count)
  }

  func testJSONRulerInteractionAndCopy() async throws {
    _ = NSApplication.shared
    let target = window()
    defer { target.close() }
    let source = "{\n  \"En\": {\n    \"Camera\": \"" + String(repeating: "wrapped ", count: 30)
      + "\"\n  },\n  \"Jp\": [\n    \"写真\"\n  ]\n}"
    let pane = TextPane(content: source, language: "json", folding: true)
    let host = NSHostingView(rootView: pane)
    target.contentView = host
    target.setContentSize(NSSize(width: 460, height: 420))
    try await Task.sleep(for: .milliseconds(100))
    target.layoutIfNeeded()
    let view = try XCTUnwrap(documentText(in: host) as? FoldingTextView)
    let scroll = try XCTUnwrap(view.enclosingScrollView)
    let ruler = try XCTUnwrap(scroll.verticalRulerView as? LineRuler)
    let frame = try XCTUnwrap(ruler.labels(in: ruler.bounds).first { $0.0 == 2 }?.1)
    let point = NSPoint(x: ruler.bounds.maxX - 10, y: frame.midY)
    XCTAssertEqual(ruler.foldLine(at: point), 2)
    XCTAssertNil(ruler.foldLine(at: NSPoint(x: 4, y: point.y)))
    let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
      location: ruler.convert(point, to: nil), modifierFlags: [], timestamp: 0,
      windowNumber: target.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    ruler.mouseDown(with: event)
    target.layoutIfNeeded()
    XCTAssertTrue(view.string.contains(#""En": { … },"#))
    XCTAssertEqual(ruler.labels(in: ruler.bounds).map(\.0), [1, 2, 5, 6, 7, 8])
    host.rootView = pane
    await Task.yield()
    XCTAssertEqual(view.folds?.collapsed, [2])
    view.collapseAllFolds()
    view.selectAll(nil)
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    XCTAssertTrue(view.writeSelection(to: pasteboard, types: [.string]))
    XCTAssertEqual(pasteboard.string(forType: .string), source)
    view.revealMatch((source as NSString).range(of: "写真"))
    XCTAssertEqual(view.folds?.collapsed, [2])
    XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "写真")
    view.expandAllFolds()
    XCTAssertEqual(view.string, source)
    host.rootView = TextPane(content: source, language: "json")
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertNil(view.folds)
    XCTAssertNil(ruler.foldLine(at: point))
  }
}

extension WindowDropTests {
  func testFoldKeepsScrolledLineAndHighlight() async throws {
    _ = NSApplication.shared
    let target = window()
    defer { target.close() }
    let source = Array(repeating: "{\n  \"id\": 10\n}", count: 100).joined(separator: "\n\n")
    let host = NSHostingView(rootView: TextPane(content: source, language: "ndjson", folding: true))
    target.contentView = host
    target.setContentSize(NSSize(width: 400, height: 230))
    try await Task.sleep(for: .milliseconds(100))
    target.layoutIfNeeded()
    let text = try XCTUnwrap(documentText(in: host) as? FoldingTextView)
    let ruler = try XCTUnwrap(text.enclosingScrollView?.verticalRulerView as? LineRuler)
    text.scroll(NSPoint(x: 0, y: 1400))
    target.layoutIfNeeded()
    let (line, frame) = try XCTUnwrap(ruler.labels(in: ruler.bounds).first { ($0.0 - 1) % 4 == 0 })
    let key = (source as NSString).range(of: "\"id\"")
    let color = text.textStorage?.attribute(.foregroundColor, at: key.location, effectiveRange: nil) as? NSColor
    text.toggleFold(line)
    target.layoutIfNeeded()
    let folded = try XCTUnwrap(ruler.labels(in: ruler.bounds).first { $0.0 == line })
    XCTAssertEqual(folded.1.midY, frame.midY, accuracy: 1)
    XCTAssertEqual(text.textStorage?.attribute(.foregroundColor, at: key.location, effectiveRange: nil) as? NSColor, color)
    text.toggleFold(line)
    target.layoutIfNeeded()
    let restored = try XCTUnwrap(ruler.labels(in: ruler.bounds).first { $0.0 == line })
    XCTAssertEqual(restored.1.midY, frame.midY, accuracy: 1)
    XCTAssertEqual(text.string, source)
  }
}

extension WindowDropTests {
  func testSigningPreviewInBothAppearances() async throws {
    _ = NSApplication.shared
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".p7b")
    try Data(#"{"bundle-info":{"bundle-name":"org.example.demo"},"debug-info":{"device-ids":["TEST-ONLY"]}}"#.utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let target = window()
    defer { target.close() }
    let session = Session()
    session.load(file)
    await session.operation?.value
    XCTAssertNil(session.error)
    let doc = try XCTUnwrap(session.signing?.document)
    for appearance in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
      target.appearance = NSAppearance(named: appearance)
      for width: CGFloat in [280, 820] {
        let host = NSHostingView(rootView: SigningView(document: doc))
        target.contentView = host
        target.setContentSize(NSSize(width: width, height: 420))
        await Task.yield()
        target.layoutIfNeeded()
        XCTAssertEqual(host.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), appearance)
        XCTAssertNotNil(visibleCenter(of: NSScrollView.self, in: host))
        XCTAssertEqual(host.bounds.width, width, accuracy: 1)
        let center = try XCTUnwrap(visibleCenter(of: NSScrollView.self, in: host))
        XCTAssertEqual(host.convert(center, from: nil).x, width / 2, accuracy: 1)
      }
    }
    let menu = NSHostingView(rootView: QuickPreview(session: session, settings: AppSettings(),
      menu: nil, animated: false, anchor: .top).frame(width: 820, height: 540))
    target.contentView = menu
    target.layoutIfNeeded()
    XCTAssertNotNil(visibleCenter(of: NSScrollView.self, in: menu))
  }
}
