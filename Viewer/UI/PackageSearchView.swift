import SwiftUI

struct ArchiveSidebar: View {
    @ObservedObject var session: Session
    let archive: Archive
    var export: ((String) -> Void)?
    @FocusState private var pathFocus: Bool
    @FocusState private var textFocus: Bool
    @State private var results: PackageSearch.Results?
    @State private var message: String?
    @State private var selectedID: Int?

    var body: some View {
        VStack(spacing: 0) {
            OverviewButton(session: session)
            if session.searchingContents {
                controls($session.contentSearch)
                Divider()
                matches(session.contentSearch)
                    .task(id: session.contentSearch) { [query = session.contentSearch] in
                        await search(query)
                    }
            } else {
                HStack(spacing: 0) {
                    PathSearchField(query: $session.query, searching: $pathFocus)
                    Button("全文") { focus(true) }
                        .controlSize(.small).padding(.trailing, 10)
                        .help("包内全文搜索 " + BrowserShortcut.fullText.symbols)
                }
                ResourceList(session: session, a: archive, export: export)
            }
        }
        .onReceive(session.focusSearch) { focus($0) }
    }

    private func focus(_ contents: Bool) {
        session.searchingContents = contents
        if !contents {
            selectedID = nil
            session.hit = nil
        }
        DispatchQueue.main.async {
            if contents { textFocus = true } else { pathFocus = true }
        }
    }

    private func controls(_ options: Binding<PackageSearch>) -> some View {
        VStack(spacing: 8) {
            HStack {
                Button { focus(false) } label: { Label("目录", systemImage: "chevron.left") }
                    .buttonStyle(.plain).help("返回路径搜索")
                Spacer()
                Text("全文搜索").font(.headline).shortcutHint(.fullText)
            }
            TextField("搜索当前包内的文本", text: options.query)
                .focused($textFocus)
                .onExitCommand { focus(false) }
            TextField("文件类型，如 swift, json", text: options.extensions)
                .help("按扩展名筛选，支持 .cs、*.xml 等，留空搜索全部文本")
            HStack {
                Toggle("正则表达式", isOn: options.regex)
                Spacer()
                Toggle("区分大小写", isOn: options.caseSensitive)
            }.controlSize(.small)
        }.textFieldStyle(.roundedBorder).padding(10)
        .onChange(of: session.contentSearch) { _, _ in
            selectedID = nil
            results = nil
            message = nil
            session.hit = nil
        }
    }

    @ViewBuilder private func matches(_ query: PackageSearch) -> some View {
        VStack(spacing: 0) {
            if query.query.isEmpty {
                status("输入关键词，搜索当前层的 UTF-8 文件")
            } else if let message {
                status(message)
            } else if let results {
                HStack {
                    Text("\(results.hits.count) 处匹配 · 已搜 \(results.searched) 个文件")
                    Spacer()
                }.font(.caption).foregroundStyle(.secondary).padding(10)
                if results.limited || results.oversized > 0 {
                    Text(results.limited ? "仅列出前 \(PackageSearch.maxHits) 条，请缩小范围" :
                        "已跳过 \(results.oversized) 个超过 32 MiB 的文件")
                        .font(.caption).foregroundStyle(.orange).padding(.bottom, 6)
                }
                if results.hits.isEmpty {
                    status("没有匹配的内容")
                } else {
                    List(results.hits, selection: $selectedID) { hit in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(verbatim: (hit.name as NSString).lastPathComponent)
                                    .fontWeight(.medium).truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text("第 \(hit.line) 行").font(.caption).monospacedDigit().fixedSize()
                            }
                            Text("\(hit.before)\(Text(verbatim: hit.match).bold().underline())\(hit.after)")
                                .font(.system(.caption, design: .monospaced))
                            Text(verbatim: hit.name).font(.caption2).foregroundStyle(.secondary).truncationMode(.middle)
                        }.lineLimit(1).padding(.vertical, 3).tag(hit.id).help(hit.name + "\n" + hit.snippet)
                    }.listStyle(.sidebar)
                    .onAppear { selectedID = session.hit?.id }
                    .onChange(of: selectedID) { _, id in
                        guard let id, results.hits.indices.contains(id), session.hit?.id != id else { return }
                        session.selectHit(results.hits[id])
                    }
                }
            } else {
                ProgressView("正在搜索…").controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func status(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
    }

    private func search(_ query: PackageSearch) async {
        guard !query.query.isEmpty else { return }
        do {
            try await Task.sleep(for: .milliseconds(240))
            let work = Task.detached(priority: .userInitiated) { [archive] in try query.run(in: archive) }
            let value = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            try Task.checkCancellation()
            results = value
        } catch is CancellationError {} catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }
}

struct SearchSource: View {
    let archive: Archive
    let hit: SearchHit
    let close: () -> Void
    @State private var context: SearchHit.Context?
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: hit.name).lineLimit(1).truncationMode(.middle).help(hit.name)
                    Text("第 \(hit.line) 行 · " + (context?.clipped == true ? "命中位置附近的原文" : "原文"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                DocumentFindButton()
                Button("返回浏览", action: close)
            }.padding(12)
            Divider()
            if let context {
                TextPane(content: context.text, language: (hit.name as NSString).pathExtension.lowercased(),
                         firstLine: context.firstLine, initialMatch: context.selection)
            } else if let failure {
                Text(failure).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.task {
            let work = Task.detached(priority: .userInitiated) { [archive, hit] in try hit.context(in: archive) }
            do {
                let value = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                try Task.checkCancellation()
                context = value
            } catch is CancellationError {} catch { failure = error.localizedDescription }
        }
    }
}
