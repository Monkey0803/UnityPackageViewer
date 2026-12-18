import SwiftUI

struct PackageSizeView: View {
    let archive: Archive
    let comparison: PackageComparison?
    let reveal: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var section: SizeSection = .directory
    @State private var directory = ""
    @State private var loaded: (key: String, report: SizeReport)?
    private var requestKey: String { section.rawValue + "/" + directory }
    @State private var failure: String?

    private var sections: [SizeSection] {
        SizeSection.allCases.filter { comparison != nil || $0 != .changes }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("包体积分析").font(.title2.bold())
                Text((comparison == nil ? "" : "新版 · ") + archive.displayName)
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 28) {
                metric("包文件", archive.packageSize, old: comparison?.old.packageSize)
                metric("展开资源", archive.fileSize, old: comparison?.old.fileSize)
                VStack(alignment: .leading) {
                    Text("文件数").foregroundStyle(.secondary)
                    Text(archive.fileCount, format: .number).font(.title3.bold())
                }
            }.monospacedDigit()
            Picker("统计方式", selection: $section) {
                ForEach(sections, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if let loaded, loaded.key == requestKey {
                let report = loaded.report
                results(report)
            } else if let failure {
                ContentUnavailableView(failure, systemImage: "exclamationmark.triangle")
            } else {
                ProgressView(section == .duplicates ? "正在校验同大小文件的内容…" : "正在统计…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text("仅统计当前层普通文件。嵌套包按文件计，Unity 附带的 .meta 和缩略图不计入展开资源。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20).frame(width: 700, height: 540).background(.background)
        .task(id: requestKey) { [requestKey, section, directory] in
            loaded = nil
            failure = nil
            let work = Task.detached(priority: .userInitiated) { [section, archive, directory, comparison] in
                try SizeReport.build(section, archive: archive, directory: directory, comparison: comparison)
            }
            do {
                let value = try await withTaskCancellationHandler { try await work.value }
                    onCancel: { work.cancel() }
                try Task.checkCancellation()
                loaded = (requestKey, value)
            } catch is CancellationError {} catch { failure = error.localizedDescription }
        }
    }

    private func signed(_ bytes: Int) -> String {
        (bytes > 0 ? "+" : bytes < 0 ? "−" : "") + sizeText(abs(bytes))
    }

    private func metric(_ title: String, _ bytes: Int, old: Int?) -> some View {
        VStack(alignment: .leading) {
            Text(title).foregroundStyle(.secondary)
            HStack {
                Text(sizeText(bytes)).font(.title3.bold()).help("\(bytes) 字节")
                if let old { Text(signed(bytes - old)).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private func results(_ report: SizeReport) -> some View {
        switch section {
        case .directory:
            HStack {
                Button("上一级", systemImage: "chevron.left") {
                    directory = (directory as NSString).deletingLastPathComponent
                }.disabled(directory.isEmpty)
                Text(directory.isEmpty ? "根目录" : directory).lineLimit(1).truncationMode(.head).help(directory)
                Spacer()
                Text(sizeText(report.total))
            }
            if report.total > 0 { map(report).frame(height: 116) }
        case .duplicates:
            Text("相同内容共 \(report.rows.count) 组 · 每组保留一份后重复占用 \(sizeText(report.total))")
        case .changes:
            Text("展开资源净变化 \(signed(report.total)) · 按文件变化绝对值排序")
        case .largest:
            Text("最大的 \(report.rows.count) 个文件 · 占比按全部展开资源计算")
        case .types:
            Text("按扩展名分组 · 共 \(report.rows.count) 类")
        }
        if report.rows.isEmpty {
            ContentUnavailableView(section == .duplicates ? "没有重复的非空文件" :
                section == .changes ? "没有文件体积变化" : "没有可统计的文件", systemImage: "chart.bar")
        } else {
            List(report.rows) { row in
                if section == .duplicates {
                    DisclosureGroup {
                        ForEach(row.paths, id: \.self) { path in
                            Button { open(path) } label: {
                                Text(verbatim: path).lineLimit(1).truncationMode(.middle)
                            }.buttonStyle(.link).help(path)
                        }
                    } label: { label(row, total: report.total) }
                } else if section == .types {
                    label(row, total: report.total)
                } else {
                    Button { select(row) } label: { label(row, total: report.total).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                }
            }.listStyle(.inset).id(section.rawValue + directory)
        }
    }

    private func label(_ row: SizeRow, total: Int) -> some View {
        HStack {
            Image(systemName: row.folder ? "folder.fill" : section == .types ? "tag" : "doc")
                .foregroundStyle(.secondary)
            Text(verbatim: section == .directory ? (row.id as NSString).lastPathComponent : row.id)
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            if row.folder || section == .types || section == .duplicates {
                Text("\(row.count) 个").foregroundStyle(.secondary)
            }
            if section != .changes {
                let ratio = total == 0 ? 0 : Double(row.bytes) / Double(total)
                ProgressView(value: ratio).frame(width: 84)
                Text(ratio, format: .percent.precision(.fractionLength(1))).frame(width: 62, alignment: .trailing)
            }
            Text(section == .changes ? signed(row.bytes) : sizeText(row.bytes))
                .frame(width: 104, alignment: .trailing).help("\(row.bytes) 字节")
        }.monospacedDigit().padding(.vertical, 3).help(row.id)
    }

    private func select(_ row: SizeRow) {
        if row.folder { directory = row.id } else { open(row.id) }
    }

    private func open(_ path: String) {
        reveal(path)
        dismiss()
    }

    private func map(_ report: SizeReport) -> some View {
        let top = report.rows.prefix(12).filter { $0.bytes > 0 }
        let rest = report.total - top.reduce(0) { $0 + $1.bytes }
        let tiles = top + (rest > 0 ? [SizeRow(id: "其他", bytes: rest)] : [])
        return GeometryReader { proxy in
            let frames = SizeMap.layout(tiles.map(\.bytes), in: CGRect(origin: .zero, size: proxy.size))
            ForEach(tiles.indices, id: \.self) { index in
                tile(tiles[index], frame: frames[index], index: index, isOther: index == top.count)
            }
        }
    }

    private func tile(_ row: SizeRow, frame: CGRect, index: Int, isOther: Bool) -> some View {
        let palette: [Color] = [.blue, .teal, .indigo, .orange, .purple, .green]
        let color = isOther ? Color.secondary.opacity(0.15) : palette[index % palette.count].opacity(0.25)
        let title = (row.id as NSString).lastPathComponent
        let size = sizeText(row.bytes)
        let width: CGFloat = max(0, frame.width - 2)
        let height: CGFloat = max(0, frame.height - 2)
        return Button { select(row) } label: {
            RoundedRectangle(cornerRadius: 5).fill(color).overlay {
                tileLabel(title, size: size, frame: frame)
            }
        }
        .buttonStyle(.plain)
        .disabled(isOther)
        .frame(width: width, height: height)
        .position(x: frame.midX, y: frame.midY)
        .accessibilityLabel(title + " " + size)
        .help(row.id + " · " + size)
    }

    @ViewBuilder private func tileLabel(_ title: String, size: String, frame: CGRect) -> some View {
        if frame.width > 54 && frame.height > 22 {
            VStack(spacing: 3) {
                Text(verbatim: title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                if frame.height > 42 { Text(size).font(.caption) }
            }.padding(.horizontal, 5)
        }
    }
}
