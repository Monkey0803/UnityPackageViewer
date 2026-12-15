import SwiftUI

struct QuickPreview: View {
    @ObservedObject var session: Session
    @ObservedObject var settings: AppSettings
    weak var menu: MenuBar?
    let animated: Bool
    let anchor: UnitPoint
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var presented = false
    @State private var progress = false
    @State private var recent = NSDocumentController.shared.recentDocumentURLs

    private var entering: Bool { animated && !presented }
    private var fade: Animation { .easeOut(duration: reduced ? 0.1 : PreviewMotion.fade) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let error = session.error {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).lineLimit(3).help(error)
                    Spacer()
                    Button("关闭") { session.error = nil }
                }.padding(10).background(.orange.opacity(0.09))
            }
            ZStack {
                if let archive = session.archive {
                    browser(archive).id(ObjectIdentifier(archive)).transition(.opacity)
                } else if session.busy == nil {
                    welcome.transition(.opacity)
                }
                if progress, let name = session.loadingName {
                    HStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text(name).lineLimit(1).truncationMode(.middle)
                        Button("取消") { session.operation?.cancel() }
                    }.padding(18).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .padding(24).transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(fade, value: session.archive.map(ObjectIdentifier.init))
            .animation(fade, value: progress)
        }
        .background(.regularMaterial)
        .environment(\.colorScheme, settings.scheme ?? systemScheme)
        .scaleEffect(entering && !reduced ? 0.94 : 1, anchor: anchor)
        .offset(y: entering && !reduced ? -8 : 0)
        .opacity(entering ? 0 : 1)
        .onAppear {
            withAnimation(reduced ? fade : .spring(duration: PreviewMotion.reveal, bounce: 0.1)) {
                presented = true
            }
        }
        .task(id: session.loadingName) {
            progress = false
            guard session.loadingName != nil else { return }
            try? await Task.sleep(until: session.loadingStarted + PreviewMotion.progressDelay, clock: .continuous)
            if !Task.isCancelled { progress = true }
        }
        .animation(fade, value: session.error)
        .onExitCommand { menu?.hide() }
    }

    @Environment(\.colorScheme) private var systemScheme

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "shippingbox").foregroundStyle(.tint)
            Text(session.loadingName ?? session.archive?.displayName ?? "PackLens")
                .font(.headline).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button { menu?.choose() } label: { Label("打开…", systemImage: "folder") }
                .disabled(session.busy != nil)
            if session.archive != nil {
                Button { menu?.reset() } label: { Image(systemName: "xmark.circle") }
                    .help("关闭文件").accessibilityLabel("关闭文件").disabled(session.busy != nil)
            }
            Menu {
                Button("新建主窗口") { menu?.presentWindow(nil) }
                Divider()
                PreferenceItems(settings: settings)
                Divider()
                Button("清除最近打开记录") {
                    NSDocumentController.shared.clearRecentDocuments(nil)
                    recent = []
                }
                Button("退出 PackLens") { NSApp.terminate(nil) }
            } label: { Image(systemName: "gearshape") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("设置")
        }.buttonStyle(.borderless).padding(.horizontal, 16).frame(height: 46)
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "shippingbox").font(.system(size: 48, weight: .light))
                .foregroundStyle(.secondary)
            Text("拖到菜单栏图标即可预览").font(.title3.weight(.medium))
            Button("打开文件…") { menu?.choose() }.buttonStyle(.borderedProminent).controlSize(.large)
            Spacer()
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("最近打开").font(.caption).foregroundStyle(.secondary)
                    ForEach(recent.prefix(5), id: \.self) { url in
                        Button { session.load(url) } label: {
                            Label(url.lastPathComponent, systemImage: "doc.zipper")
                                .lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(url.path)
                    }
                }.padding(16).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: 440).padding(.bottom, 24)
            }
        }.padding(.horizontal)
    }

    private func browser(_ archive: Archive) -> some View {
        VStack(spacing: 0) {
            ArchiveTrail(session: session)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    TextField("搜索路径", text: $session.query)
                        .textFieldStyle(.roundedBorder).padding(10)
                    ResourceList(session: session, a: archive, allowsExport: false)
                }.frame(width: 236)
                Divider()
                ResourceDetail(session: session, a: archive)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(entering ? 0 : 1)
                    .animation(fade.delay(reduced ? 0 : 0.04), value: presented)
            }
            Divider()
            HStack {
                ArchiveSummary(archive: archive)
                Spacer()
                Button { menu?.presentWindow(session) } label: {
                    Label("在主窗口打开", systemImage: "arrow.up.forward.app")
                }
            }.padding(.horizontal, 14).frame(height: 42)
        }.disabled(session.busy != nil)
    }
}
