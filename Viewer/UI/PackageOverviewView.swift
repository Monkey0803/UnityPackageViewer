import SwiftUI

struct PackageOverviewView: View {
    @ObservedObject var session: Session
    let archive: Archive
    @State private var expanded = false
    private let colors: [Color] = [.blue, .teal, .orange, .purple, .pink, .gray]

    var body: some View {
        if let info = session.overview {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Image(systemName: "shippingbox.fill").font(.largeTitle).foregroundStyle(.tint)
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
                    HStack(spacing: 0) {
                        metric("文件数量", archive.fileCount.formatted())
                        Divider()
                        metric("包体积", sizeText(archive.packageSize))
                        Divider()
                        metric("展开后", sizeText(archive.fileSize))
                    }.padding(.vertical, 12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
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
                    let permissions = info.permissions
                    LazyVStack(alignment: .leading, spacing: 8) {
                        Label("权限与用途说明", systemImage: "hand.raised").font(.headline)
                        if permissions.isEmpty {
                            Text("未读取到权限声明").foregroundStyle(.secondary)
                        }
                        ForEach(0..<(expanded ? permissions.count : min(4, permissions.count)), id: \.self) { i in
                            Text(permissions[i]).font(.callout)
                        }
                        if permissions.count > 4 {
                            Button(expanded ? "收起" : "查看全部 \(permissions.count) 项") {
                                expanded.toggle()
                            }.buttonStyle(.link)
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
                    let work = Task.detached(priority: .userInitiated) { try PackageOverview(archive) }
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
