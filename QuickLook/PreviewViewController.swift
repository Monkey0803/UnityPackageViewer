import QuickLookUI
import SwiftUI

final class PreviewViewController: NSViewController, QLPreviewingController {
    private var session: Session?

    private func cancelPreview() {
        session?.operation?.cancel()
        session = nil
    }

    private func show<Content: View>(_ content: Content) {
        let host = NSHostingView(rootView: content)
        host.frame = view.bounds
        host.autoresizingMask = [.width, .height]
        view.subviews = [host]
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 560))
        preferredContentSize = view.frame.size
    }

    func preparePreviewOfFile(at url: URL) async throws {
        cancelPreview()
        guard ViewerFile.accepts(url) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let next = Session(limit: 1 << 30)
        session = next
        show(FinderPreview(session: next))
        next.load(url)
        let operation = next.operation
        await withTaskCancellationHandler {
            await operation?.value
        } onCancel: {
            operation?.cancel()
        }
        try Task.checkCancellation()
        guard session === next else { throw CancellationError() }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        cancelPreview()
    }
}

private struct FinderPreview: View {
    @ObservedObject var session: Session

    var body: some View {
        VStack(spacing: 0) {
            if let signing = session.signing {
                SigningView(document: signing.document).id(signing.document.id)
            } else if let archive = session.archive {
                if let error = session.error {
                    HStack {
                        Label(error, systemImage: "exclamationmark.triangle")
                        Spacer()
                        Button("关闭") { session.error = nil }
                    }.padding(10).background(.orange.opacity(0.09))
                }
                // Finder also hosts the extension in its narrow preview pane.
                GeometryReader { geometry in
                    CompactArchiveBrowser(session: session, archive: archive,
                                          showsDetail: geometry.size.width >= 620, allowsTyping: false) { EmptyView() }
                        .id(ObjectIdentifier(archive))
                }
            } else if let error = session.error {
                ContentUnavailableView("无法预览此包", systemImage: "exclamationmark.triangle",
                    description: Text(error + "。可在 PackLens 主窗口中打开。"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if let busy = session.busy {
                ProgressView(busy).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}
