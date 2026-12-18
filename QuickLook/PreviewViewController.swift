import QuickLookUI
import SwiftUI

final class PreviewViewController: NSViewController, QLPreviewingController {
    private var session: Session?
    private var imageTask: Task<DiskImageSummary, Error>?

    private func cancelPreview() {
        imageTask?.cancel()
        imageTask = nil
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
        if url.pathExtension.lowercased() == "dmg" {
            show(ProgressView("正在读取镜像信息…"))
            let task = Task.detached(priority: .userInitiated) { try DiskImageSummary.load(url) }
            imageTask = task
            defer { if imageTask == task { imageTask = nil } }
            let summary = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            try Task.checkCancellation()
            guard imageTask == task else { throw CancellationError() }
            show(DiskImagePreview(summary: summary))
            return
        }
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
                if archive.format == .pkg {
                    HStack {
                        Image(systemName: "shippingbox.fill").foregroundStyle(.secondary)
                        Text(verbatim: archive.displayName).font(.headline).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text("PKG · \(sizeText(archive.packageSize))").foregroundStyle(.secondary).fixedSize()
                    }.padding(.horizontal, 14).padding(.vertical, 9)
                    Divider()
                }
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

private struct DiskImagePreview: View {
    let summary: DiskImageSummary

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 460
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 14 : 22) {
                    HStack(spacing: 14) {
                        Image(systemName: "externaldrive.fill")
                            .font(.system(size: compact ? 28 : 42))
                            .symbolRenderingMode(.hierarchical).foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: summary.name).font(compact ? .headline : .title2.bold())
                                .lineLimit(2).truncationMode(.middle)
                            Text("DMG 磁盘镜像").foregroundStyle(.secondary)
                        }
                    }
                    GroupBox {
                        VStack(spacing: 10) {
                            if let size = summary.fileSize { LabeledContent("文件大小", value: sizeText(size)) }
                            if let size = summary.capacity { LabeledContent("镜像容量", value: sizeText(size)) }
                            if !summary.compression.isEmpty {
                                LabeledContent("压缩方式", value: summary.compression.joined(separator: "、"))
                            }
                        }.padding(6)
                    }
                    if !summary.partitions.isEmpty {
                        Text("分区").font(.headline)
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(summary.partitions.indices, id: \.self) { index in
                                let partition = summary.partitions[index]
                                LabeledContent {
                                    Text(sizeText(partition.bytes)).fixedSize()
                                } label: {
                                    Text(verbatim: partition.name).fixedSize(horizontal: false, vertical: true)
                                }
                                Divider()
                            }
                        }
                    }
                    if let notice = summary.notice {
                        Label(notice, systemImage: "info.circle").foregroundStyle(.secondary)
                    } else {
                        Text("镜像未挂载。在 PackLens 主窗口中打开可浏览文件。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 620, alignment: .leading)
                .padding(compact ? 14 : 32)
                .frame(maxWidth: .infinity)
            }
        }
    }
}
