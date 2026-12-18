import SwiftUI
import UniformTypeIdentifiers

struct PackageOverviewView: View {
    @ObservedObject var session: Session
    let archive: Archive
    private let colors: [Color] = [.blue, .teal, .orange, .purple, .pink, .gray]

    var body: some View {
        if let info = session.overview {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        if let icon = info.icon {
                            OverviewIcon(image: icon)
                        } else {
                            Image(systemName: "shippingbox.fill").font(.largeTitle).foregroundStyle(.tint)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(info.name ?? archive.displayName).font(.title2.bold()).lineLimit(2)
                            Text([archive.format.rawValue.uppercased(), info.version.map { "版本 " + $0 }]
                                .compactMap { $0 }.joined(separator: "   ·   ")).foregroundStyle(.secondary)
                        }
                    }
                    if info.identifier != nil || !info.architectures.isEmpty || !info.sources.isEmpty {
                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                            field("包名", info.identifier ?? "未识别")
                            if let sdk = info.minimumSDK { field("最低 SDK", sdk) }
                            if let sdk = info.targetSDK { field("目标 SDK", sdk) }
                            if let os = info.minimumOS { field("最低系统", os) }
                            let fallback = archive.format == .aab ? "未发现原生库" : "未识别"
                            field("架构", info.architectures.isEmpty ? fallback : info.architectures.joined(separator: "、"))
                        }
                    }
                    if let notice = info.manifestNotice {
                        Label(notice, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    }
                    let groups = info.permissionGroups
                    HStack(spacing: 0) {
                        metric("文件数量", archive.fileCount.formatted())
                        Divider()
                        metric("包体积", sizeText(archive.packageSize))
                        Divider()
                        metric("展开后", sizeText(archive.fileSize))
                        Divider()
                        metric("权限与用途", info.missingMainManifest ? "—" : groups.reduce(0) { $0 + $1.items.count }.formatted())
                    }.padding(.vertical, 12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                    if archive.format == .apk || archive.format == .aab || !info.components.isEmpty {
                        AndroidComponentsView(components: info.components, launchers: info.launchers,
                                              incomplete: info.manifestNotice != nil)
                    }
                    if let ios = info.ios { IOSConfigurationView(configuration: ios) }
                    if let sdks = info.sdks { SDKReportView(report: sdks, reveal: session.reveal) }
                    distribution(info.distribution)
                    Divider()
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Label("签名信息", systemImage: "signature").font(.headline)
                            if !info.signatures.isEmpty { Text("未验签").font(.caption).foregroundStyle(.secondary) }
                        }
                        if info.signatures.isEmpty {
                            Text("未发现可识别的签名信息").foregroundStyle(.secondary)
                        } else {
                            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                                ForEach(info.signatures.indices, id: \.self) { i in
                                    field(info.signatures[i].label, info.signatures[i].value)
                                }
                            }
                        }
                    }
                    Divider()
                    LazyVStack(alignment: .leading, spacing: 8) {
                        Label("权限与用途说明", systemImage: "hand.raised").font(.headline)
                        if groups.isEmpty {
                            Text("未读取到权限声明").foregroundStyle(.secondary)
                        }
                        ForEach(groups, id: \.category) { group in
                            DisclosureGroup("\(group.category.rawValue) (\(group.items.count))") {
                                OverviewRows(items: group.items) { item in
                                    Text(verbatim: item).font(.callout).fixedSize(horizontal: false, vertical: true)
                                }.padding(.top, 6)
                            }
                        }
                    }
                    if !info.sources.isEmpty {
                        Divider()
                        Text("相关文件").font(.headline)
                        ForEach(info.sources, id: \.self) { path in
                            Button { session.reveal(path) } label: {
                                Label(path, systemImage: "doc.text").lineLimit(2).truncationMode(.middle)
                            }.buttonStyle(.link)
                        }
                    }
                }.textSelection(.enabled).padding(22).frame(maxWidth: 800, alignment: .leading)
            }
        } else {
            ProgressView("正在汇总包信息…").frame(maxWidth: .infinity, maxHeight: .infinity)
                .task {
                    let work = Task.detached(priority: .userInitiated) { try PackageOverview(archive, includeIcon: true, includeSDKs: true) }
                    let info = try? await withTaskCancellationHandler { try await work.value }
                        onCancel: { work.cancel() }
                    if !Task.isCancelled, session.archive === archive { session.overview = info }
                }
        }
    }

    private func field(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).fixedSize()
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        }.frame(maxWidth: .infinity)
    }

    private func distribution(_ rows: [SizeRow]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("体积分布", systemImage: "chart.bar.xaxis").font(.headline)
            if archive.fileSize == 0 {
                Text("展开后的文件总大小为零").foregroundStyle(.secondary)
            } else {
                GeometryReader { proxy in
                    HStack(spacing: 0) {
                        ForEach(rows.indices, id: \.self) { i in
                            colors[i].frame(width: proxy.size.width * Double(rows[i].bytes) / Double(archive.fileSize))
                        }
                    }.clipShape(Capsule())
                }.frame(height: 12).accessibilityHidden(true)
                ForEach(rows.indices, id: \.self) { i in
                    let row = rows[i]
                    HStack {
                        Circle().fill(colors[i]).frame(width: 8, height: 8)
                        Text(row.id).lineLimit(1)
                        Text("× \(row.count)").foregroundStyle(.secondary)
                        Spacer()
                        Text(sizeText(row.bytes))
                        Text(Double(row.bytes) / Double(archive.fileSize), format: .percent.precision(.fractionLength(1)))
                            .foregroundStyle(.secondary).frame(width: 56, alignment: .trailing)
                    }.font(.callout).monospacedDigit()
                }
            }
        }
    }
}

private struct OverviewIcon: View {
    let image: CGImage
    @State private var enlarged = false
    @State private var failure: String?

    private var artwork: some View {
        Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
    }

    var body: some View {
        Button { enlarged.toggle() } label: {
            artwork.frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("放大应用图标")
        .help("放大应用图标")
        .popover(isPresented: $enlarged) {
            VStack(spacing: 12) {
                artwork.frame(width: 256, height: 256)
                Text("\(image.width) × \(image.height) px").foregroundStyle(.secondary)
                #if !QUICK_LOOK
                HStack {
                    Button("复制图标") {
                        guard let png else { failure = "无法生成 PNG"; return }
                        let board = NSPasteboard.general
                        board.clearContents()
                        if !board.setData(png, forType: .png) { failure = "无法复制图标" }
                    }
                    Button("导出 PNG…") {
                        let panel = NSSavePanel()
                        panel.nameFieldStringValue = "AppIcon.png"
                        panel.allowedContentTypes = [.png]
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        guard let png else { failure = "无法生成 PNG"; return }
                        do { try png.write(to: url, options: .atomic) }
                        catch { failure = error.localizedDescription }
                    }
                }
                if let failure { Text(failure).foregroundStyle(.red) }
                #endif
            }.padding()
        }
    }

    #if !QUICK_LOOK
    private var png: Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
    #endif
}

private struct AndroidComponentsView: View {
    let components: [AndroidComponent]
    let launchers: [AndroidComponent]
    let incomplete: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Launcher Activity · 启动入口", systemImage: "play.circle").font(.headline)
            if launchers.isEmpty {
                Text(incomplete ? "无法确认启动入口" : "未声明桌面启动入口").foregroundStyle(.secondary)
            } else {
                ComponentRows(items: launchers)
            }
            if !components.isEmpty {
                Divider()
                Label("Android 组件 · \(components.count)", systemImage: "square.grid.2x2").font(.headline)
                ForEach(AndroidComponent.Kind.allCases, id: \.self) { kind in
                    let items = components.filter { $0.kind == kind }
                    if !items.isEmpty {
                        DisclosureGroup("\(kind.title) (\(items.count))") {
                            ComponentRows(items: items).padding(.top, 6)
                        }
                    }
                }
            }
        }
    }
}

private struct ComponentRows: View {
    let items: [AndroidComponent]

    var body: some View {
        OverviewRows(items: items) { item in
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: item.displayName).font(.callout).fixedSize(horizontal: false, vertical: true)
                if let module = item.module {
                    Text(verbatim: module).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct OverviewRows<Item, Content: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Content
    @State private var limit = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(0..<min(limit, items.count), id: \.self) { index in
                row(items[index])
            }
            if limit < items.count {
                Button("继续显示（剩余 \(items.count - limit) 项）") { limit += 30 }.buttonStyle(.link)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct IOSConfigurationView: View {
    let configuration: IOSConfiguration

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("iOS 配置与 Deep Link", systemImage: "link").font(.headline)
            ForEach(configuration.sections, id: \.title) { section in
                if section.items.isEmpty {
                    HStack {
                        Text(section.title)
                        Spacer()
                        Text("未读取到声明").foregroundStyle(.secondary)
                    }
                } else {
                    DisclosureGroup("\(section.title) (\(section.items.count))") {
                        OverviewRows(items: section.items) { value in
                            Text(verbatim: value).font(.callout.monospaced())
                                .fixedSize(horizontal: false, vertical: true)
                        }.padding(.top, 6)
                    }
                }
            }
            Text(configuration.signed == nil
                 ? "未读取到主程序的 XML 授权信息。描述文件仅表示允许范围。"
                 : "Universal Links、App Groups 和 Associated Domains 来自主程序签名。未验签或联网验证域名。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SDKReportView: View {
    let report: SDKReport
    let reveal: (String) -> Void

    var body: some View {
        let matches = report.matches
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Label("第三方 SDK · \(matches.count)", systemImage: "shippingbox").font(.headline)
            if matches.isEmpty {
                Text("未匹配到已知 SDK 特征").foregroundStyle(.secondary)
            }
            ForEach(matches, id: \.name) { match in
                DisclosureGroup {
                    OverviewRows(items: match.evidence) { evidence in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: evidence.detail).font(.callout).fixedSize(horizontal: false, vertical: true)
                            Button { reveal(evidence.path) } label: {
                                Label(evidence.path, systemImage: "doc.text").lineLimit(1).truncationMode(.middle)
                            }.buttonStyle(.link).help(evidence.path)
                        }
                    }.padding(.top, 6)
                } label: {
                    HStack {
                        Text(match.name)
                        Spacer()
                        Text(match.hasCode ? "代码特征" : "仅配置或资源").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if report.incomplete {
                Label("部分二进制文件损坏、不支持或超出扫描上限，结果可能不完整。", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("基于包内静态特征识别。混淆或加密可能影响结果，命中不代表运行时已启用。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
