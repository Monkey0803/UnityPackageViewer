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
      XCTAssertEqual(session.selection, "Assets/Plugins/Android/assets/google-services.json")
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
      let host = NSHostingView(rootView: Browser(session: session, open: {}))
      window.contentView = host
      session.load(sample)
      await session.operation?.value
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
