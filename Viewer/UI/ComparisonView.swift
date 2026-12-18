import SwiftUI

extension Session {
    func enterComparison(_ file: FileChange) {
        guard let comparison, file.canEnter else { return }
        compare(nested: true) { try comparison.nested(file) }
    }

    func chooseComparison() {
        guard busy == nil else { return }
        let base = comparison?.old ?? archive
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ArchiveFormat.types
        panel.allowsMultipleSelection = base == nil
        panel.message = base.map { "以「\($0.displayName)」为旧版，选择新版" } ?? "请选择两个开发包，对比后可交换新旧版本"
        panel.prompt = "对比"
        guard panel.runModal() == .OK else { return }
        if let base, let url = panel.url {
            compare { try PackageComparison(old: base, new: Archive(url)) }
        } else if panel.urls.count == 2 {
            compare(panel.urls[0], panel.urls[1])
        } else { error = "请选择两个开发包" }
    }

    func receive(_ providers: [NSItemProvider]) {
        guard (1...2).contains(providers.count), let first = providers.first else { return }
        PackageDrop.receive(first) { [weak self] result in
            guard let self, self.busy == nil else { return }
            do {
                let url = try result.get()
                if providers.count == 2 {
                    PackageDrop.receive(providers[1]) { [weak self] second in
                        do { self?.compare(url, try second.get()) }
                        catch { self?.error = error.localizedDescription }
                    }
                } else if let base = self.comparison?.old, !SigningDocument.supports(url.lastPathComponent) {
                    self.compare { try PackageComparison(old: base, new: Archive(url)) }
                } else { self.load(url) }
            } catch { self.error = error.localizedDescription }
        }
    }

    func compare(_ old: URL, _ new: URL) {
        guard !SigningDocument.supports(old.lastPathComponent), !SigningDocument.supports(new.lastPathComponent) else {
            error = "双包对比仅支持归档，请单独打开签名文件"
            return
        }
        compare { try PackageComparison(old: Archive(old), new: Archive(new)) }
    }

    func compare(nested: Bool = false, _ build: @escaping @Sendable () throws -> PackageComparison) {
        guard busy == nil else { return }
        busy = "正在对比文件内容…"
        error = nil
        let work = Task.detached(priority: .userInitiated, operation: build)
        operation = Task {
            defer { busy = nil; operation = nil }
            do {
                let value = try await withTaskCancellationHandler { try await work.value }
                    onCancel: { work.cancel() }
                try Task.checkCancellation()
                if nested { comparisons.append(ComparisonLevel(value)) }
                else {
                    comparisons = [ComparisonLevel(value)]
                    NSDocumentController.shared.noteNewRecentDocumentURL(value.old.source)
                    NSDocumentController.shared.noteNewRecentDocumentURL(value.new.source)
                }
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
}

extension ChangeKind {
    var color: Color {
        switch self {
        case .added: .green
        case .removed: .red
        case .modified: .orange
        case .unchanged: .secondary
        }
    }

    var symbol: String {
        switch self {
        case .added: "plus.circle.fill"
        case .removed: "minus.circle.fill"
        case .modified: "pencil.circle.fill"
        case .unchanged: "equal.circle"
        }
    }
}

@MainActor
final class ComparisonLevel: ObservableObject {
    let comparison: PackageComparison
    @Published var filter: ChangeKind?
    @Published var query = ""
    @Published var selection: String?

    func reveal(_ path: String) {
        guard let target = comparison.files.first(where: { $0.id == path }) else { return }
        query = ""
        filter = target.kind == .unchanged ? .unchanged : nil
        selection = path
    }

    init(_ value: PackageComparison) {
        comparison = value
        selection = value.files.first { $0.kind != .unchanged }?.id
    }
}

struct ComparisonView: View {
    @ObservedObject var session: Session
    @ObservedObject var level: ComparisonLevel
    @FocusState private var searching: Bool
    @State private var showingInfo = false
    private var comparison: PackageComparison { level.comparison }

    private func actions(for selected: FileChange?) -> BrowserActions {
        var enter: (@MainActor () -> Void)?
        if let selected, selected.canEnter { enter = { session.enterComparison(selected) } }
        return BrowserActions(search: { searching = true }, path: selected?.id, enter: enter)
    }

    private var rows: [FileChange] {
        comparison.files.filter { row in
            (level.filter.map { row.kind == $0 } ?? (row.kind != .unchanged)) &&
                (level.query.isEmpty || row.id.localizedCaseInsensitiveContains(level.query))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if session.comparisons.count > 1 {
                    Button { session.goBack() } label: { Label("返回上层", systemImage: "chevron.left").shortcutHint(.back) }
                }
                version("旧版", comparison.old)
                if session.comparisons.count == 1 {
                    Button {
                        session.compare { [comparison] in
                            try PackageComparison(old: comparison.new, new: comparison.old)
                        }
                    } label: { ActionIcon("arrow.left.arrow.right") }
                        .buttonStyle(.borderless).help("交换新旧版本").accessibilityLabel("交换新旧版本")
                } else { Image(systemName: "arrow.right") }
                version("新版", comparison.new)
                Button("包信息对比") { showingInfo = true }
                    .sheet(isPresented: $showingInfo) {
                        PackageInfoDifferenceView(comparison: comparison, reveal: level.reveal)
                    }
                Button("结束对比") { session.comparisons.removeAll() }
            }.padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            HStack {
                Picker("筛选", selection: $level.filter) {
                    Text("变更").tag(nil as ChangeKind?)
                    ForEach(ChangeKind.allCases, id: \.self) { kind in
                        Text("\(kind.rawValue) \(comparison.counts[kind, default: 0])").tag(Optional(kind))
                    }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                let delta = comparison.new.packageSize - comparison.old.packageSize
                Text(delta == 0 ? "包大小不变" : "包大小 " + (delta > 0 ? "+" : "−") + sizeText(abs(delta)))
                    .foregroundStyle(.secondary).help("当前层归档文件大小变化")
            }.padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
            let files = rows
            let selected = files.first(where: { $0.id == level.selection }) ?? files.first
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    PathSearchField(query: $level.query, searching: $searching)
                    List(files, selection: $level.selection) { row in
                        HStack(spacing: 8) {
                            Image(systemName: row.kind.symbol).foregroundStyle(row.kind.color)
                                .accessibilityLabel(row.kind.rawValue)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: (row.id as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                                let folder = (row.id as NSString).deletingLastPathComponent
                                Text(verbatim: folder.isEmpty ? "根目录" : folder).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                            if row.canEnter { Image(systemName: "archivebox").foregroundStyle(.secondary) }
                        }.help(row.id).tag(row.id)
                    }.listStyle(.sidebar)
                }.frame(width: 265)
                Divider()
                if let file = selected {
                    ComparisonDetail(comparison: comparison, file: file) { path in
                        level.reveal(path)
                    }.id(file.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .environmentObject(session)
                } else {
                    ContentUnavailableView(comparison.files.allSatisfy { $0.kind == .unchanged } &&
                        level.filter == nil && level.query.isEmpty ? "没有文件变更" : "没有匹配的文件",
                        systemImage: "doc.text.magnifyingglass")
                }
            }
            .focusedSceneValue(\.browserActions, actions(for: selected))
            .onChange(of: level.filter) { selectFirstIfNeeded(files) }
            .onChange(of: level.query) { selectFirstIfNeeded(files) }
        }
    }

    private func selectFirstIfNeeded(_ files: [FileChange]) {
        if !files.contains(where: { $0.id == level.selection }) { level.selection = files.first?.id }
    }

    private func version(_ title: String, _ archive: Archive) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: archive.displayName).font(.headline).lineLimit(1).truncationMode(.middle)
                .help(archive.source.path)
            Text("\(archive.fileCount) 个文件 · \(sizeText(archive.packageSize))" +
                 (archive.unexpandedCount > 0 ? " · \(archive.unexpandedCount) 项未展开" : "") +
                 (archive.skippedCount > 0 ? " · 跳过 \(archive.skippedCount) 项" : ""))
                .font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ComparisonDetail: View {
    @EnvironmentObject private var session: Session
    let comparison: PackageComparison
    let file: FileChange
    let reveal: (String) -> Void
    @State private var mode = 0
    @State private var diff: String?
    @State private var message: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(file.kind.rawValue, systemImage: file.kind.symbol).foregroundStyle(file.kind.color)
                Text(verbatim: file.id).lineLimit(1).truncationMode(.middle).help(file.id)
                Spacer()
                Button { copyText(file.id) } label: { ActionIcon("doc.on.doc").shortcutHint(.copyPath) }
                    .buttonStyle(.borderless).help("复制路径").accessibilityLabel("复制路径")
            }.padding(.horizontal, 12).padding(.top, 8)
            HStack {
                Text(fileSize(file.old) + " → " + fileSize(file.new))
                    .foregroundStyle(.secondary).font(.caption)
                if file.metaChanged {
                    Text(file.assetChanged ? ".meta 变更" : "仅 .meta 变更")
                        .foregroundStyle(.orange).font(.caption)
                }
                Spacer()
                if file.canEnter {
                    Button { session.enterComparison(file) } label: {
                        Text("进入对比").shortcutHint(.enter)
                    }
                }
            }.padding(.horizontal, 12).padding(.vertical, 6)
            Picker("显示方式", selection: $mode) {
                Text(file.metaChanged && !file.assetChanged ? ".meta 差异" : "差异").tag(0)
                if file.metaChanged && file.assetChanged { Text(".meta 差异").tag(1) }
                if file.old != nil { Text("旧版").tag(2) }
                if file.new != nil { Text("新版").tag(3) }
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 12).padding(.bottom, 8)
            Divider()
            if mode == 2, let old = file.old {
                inspector(comparison.old, old).id(2)
            } else if mode == 3, let new = file.new {
                inspector(comparison.new, new).id(3)
            } else if file.kind == .unchanged {
                ContentUnavailableView("文件内容相同", systemImage: "equal.circle")
            } else if let message {
                ContentUnavailableView(message, systemImage: "doc.viewfinder")
            } else if let diff {
                HStack {
                    Text("− 旧版").foregroundStyle(.red)
                    Text("+ 新版").foregroundStyle(.green)
                    Text("左列为旧行号，右列为新行号").foregroundStyle(.secondary)
                    Spacer()
                    DocumentFindButton()
                }.font(.caption).padding(8)
                TextPane(content: diff, language: "diff", numbered: false)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: mode) {
            guard mode < 2, file.kind != .unchanged else { return }
            diff = nil
            message = nil
            let metadata = mode == 1 || !file.assetChanged
            let work = Task.detached(priority: .userInitiated) { [comparison, file] in
                try comparison.difference(file, metadata: metadata)
            }
            do {
                let result = try await withTaskCancellationHandler { try await work.value }
                    onCancel: { work.cancel() }
                try Task.checkCancellation()
                diff = result
            } catch is CancellationError {} catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    private func fileSize(_ item: Resource?) -> String {
        guard let size = item?.asset?.size else { return "—" }
        return size == 0 ? "0 B" : sizeText(size)
    }

    private func inspector(_ archive: Archive, _ item: Resource) -> some View {
        Inspector(archive: archive, item: item, reveal: reveal)
    }
}
