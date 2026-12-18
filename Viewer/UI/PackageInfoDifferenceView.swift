import SwiftUI

struct PackageInfoDifferenceView: View {
    let comparison: PackageComparison
    let reveal: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var report: PackageInfoDifference?
    @State private var changesOnly = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Text("包信息对比").font(.title2.bold())
                if let report {
                    Text("\(report.count) 项变化").foregroundStyle(.secondary)
                    Spacer()
                    Toggle("仅看变化", isOn: $changesOnly).toggleStyle(.checkbox)
                    if !report.sources.isEmpty {
                        Menu("相关文件") {
                            ForEach(report.sources, id: \.self) { path in
                                Button(path) { dismiss(); reveal(path) }
                            }
                        }.fixedSize()
                    }
                } else { Spacer() }
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let report {
                ForEach(report.notices, id: \.self) { notice in
                    Label(notice, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    Text("字段").frame(width: 205, alignment: .leading)
                    column("旧版", comparison.old.displayName)
                    column("新版", comparison.new.displayName)
                }.padding(.horizontal, 10).font(.headline)
                Divider()
                if report.sections.isEmpty {
                    ContentUnavailableView("未读取到可对比的包信息", systemImage: "shippingbox",
                        description: Text("可返回双包对比查看文件变化。"))
                } else if changesOnly && report.count == 0 {
                    ContentUnavailableView("已读取的字段没有变化", systemImage: "equal.circle")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(report.sections, id: \.title) { section in
                                let rows = changesOnly ? section.changes : section.rows
                                if !rows.isEmpty {
                                    HStack {
                                        Text(section.title).font(.headline)
                                        if !section.changes.isEmpty {
                                            Text("\(section.changes.count) 项变化").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.padding(.horizontal, 10).padding(.vertical, 7)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                                    ForEach(rows, id: \.label) { row in
                                        line(row)
                                        Divider()
                                    }
                                }
                            }
                        }.textSelection(.enabled)
                    }
                }
                Text(report.notices.isEmpty
                     ? "“—”表示该侧未读取到对应值。仅比较当前层已解析的字段，未验证签名。"
                     : "清单不完整，已跳过权限对比。“—”表示该侧未读取到对应值。未验证签名。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let failure {
                ContentUnavailableView(failure, systemImage: "exclamationmark.triangle")
            } else {
                ProgressView("正在读取两侧包信息…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20).frame(width: 700, height: 560).background(.background)
        .task {
            let work = Task.detached(priority: .userInitiated) { [comparison] in
                try PackageInfoDifference(comparison)
            }
            do {
                let value = try await withTaskCancellationHandler { try await work.value }
                    onCancel: { work.cancel() }
                try Task.checkCancellation()
                report = value
            } catch is CancellationError {} catch { failure = error.localizedDescription }
        }
    }

    private func column(_ label: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
            Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(name)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ row: PackageInfoDifference.Row) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: row.kind.symbol).foregroundStyle(row.kind.color)
                    .accessibilityLabel(row.kind.rawValue).help(row.kind.rawValue)
                Text(row.label).fixedSize(horizontal: false, vertical: true)
            }.frame(width: 205, alignment: .leading)
            value(row.old, color: row.kind == .unchanged ? .primary : .red)
            value(row.new, color: row.kind == .unchanged ? .primary : .green)
        }.padding(.horizontal, 10).padding(.vertical, 9)
    }

    private func value(_ text: String?, color: Color) -> some View {
        Text(text ?? "—").foregroundStyle(text == nil ? Color.secondary : color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
