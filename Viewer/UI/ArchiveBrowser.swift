import SwiftUI
import Combine
import UniformTypeIdentifiers

@MainActor
final class Session: ObservableObject {
    @Published var archive: Archive? {
        didSet {
            overview = nil
            #if !QUICK_LOOK
            contentSearch = PackageSearch()
            searchingContents = false
            hit = nil
            #endif
        }
    }
    @Published private(set) var signing: (url: URL, document: SigningDocument)?
    var source: URL? { signing?.url ?? archive?.source }

    private enum Loaded: Sendable {
        case archive(Archive, [Node])
        case signing(SigningDocument)
    }
    #if !QUICK_LOOK
    let focusSearch = PassthroughSubject<Bool, Never>()
    @Published var contentSearch = PackageSearch()
    @Published var searchingContents = false
    @Published var hit: SearchHit?

    func selectHit(_ result: SearchHit) {
        selectPath(result.path)
        hit = result
    }

    @Published var comparisons = [ComparisonLevel]()
    var comparison: PackageComparison? { comparisons.last?.comparison }
    #endif
    @Published var nodes: [Node] = []
    @Published var overview: PackageOverview?
    @Published var selection: String?
    @Published var busy: String?
    @Published var error: String?
    @Published var result: URL?
    @Published var count = 0
    @Published var query = ""
    var operation: Task<Void,Never>?

    struct Location {
        let archive: Archive
        let nodes: [Node]
        let selection: String?
        let query: String
        let expanded: Set<String>
    }
    @Published var parents = [Location]()
    @Published var expanded = Set<String>()

    @Published private(set) var loadingName: String?
    private(set) var loadingStarted = ContinuousClock.now

    private let limit: Int

    init(limit: Int = Archive.defaultLimit) {
        self.limit = limit
    }

    func copyForWindow() -> Session {
        let copy = Session()
        copy.archive = archive
        copy.signing = signing
        copy.nodes = nodes
        copy.selection = selection
        copy.parents = parents
        copy.expanded = expanded
        copy.query = query
        #if !QUICK_LOOK
        copy.contentSearch = contentSearch
        copy.searchingContents = searchingContents
        copy.hit = hit
        #endif
        return copy
    }

    func back(to index: Int) {
        guard busy == nil, parents.indices.contains(index) else { return }
        let location = parents[index]
        parents.removeSubrange(index...)
        archive = location.archive
        nodes = location.nodes
        selection = location.selection
        query = location.query
        expanded = location.expanded
    }

    func showOverview() {
        #if !QUICK_LOOK
        searchingContents = false
        hit = nil
        #endif
        query = ""
        selection = nil
    }

    func reveal(_ path: String) {
        #if !QUICK_LOOK
        searchingContents = false
        hit = nil
        #endif
        selectPath(path)
    }

    private func selectPath(_ path: String) {
        query = ""
        selection = path
        var parent = path
        while parent.contains("/") {
            parent = (parent as NSString).deletingLastPathComponent
            expanded.insert(parent)
        }
    }

    func enter(_ path: String) {
        guard let archive, let item = archive.entries.first(where: { $0.path == path }) else { return }
        load(archive.source, nested: item)
    }

    func load(_ url: URL, nested: Resource? = nil) {
        guard busy == nil else { return }
        error = nil
        loadingStarted = .now
        loadingName = nested?.name ?? url.lastPathComponent
        busy = "正在读取资源…"
        let current = archive
        let limit = self.limit
        let work = Task.detached(priority: .userInitiated) { () throws -> Loaded in
            if nested == nil, SigningDocument.supports(url.lastPathComponent) {
                return .signing(try SigningDocument.load(url))
            }
            let a: Archive
            if let current, let nested { a = try current.nested(nested) }
            else { a = try Archive(url, limit: limit) }
            return .archive(a, Node.tree(a.entries))
        }
        operation = Task {
            defer { busy = nil; loadingName = nil; operation = nil }
            do {
                let loaded = try await withTaskCancellationHandler { try await work.value }
                    onCancel: { work.cancel() }
                try Task.checkCancellation()
                if let current, let nested {
                    parents.append(Location(archive: current, nodes: nodes, selection: nested.path,
                                            query: query, expanded: expanded))
                } else {
                    parents.removeAll()
                    #if !QUICK_LOOK
                    comparisons.removeAll()
                    NSDocumentController.shared.noteNewRecentDocumentURL(url)
                    #endif
                }
                expanded.removeAll()
                query = ""
                selection = nil
                let a: Archive
                switch loaded {
                case .signing(let document):
                    archive = nil
                    nodes = []
                    signing = (url, document)
                    return
                case .archive(let value, let tree):
                    signing = nil
                    nodes = tree
                    archive = value
                    a = value
                }
                if a.format == .binary, let item = a.entries.first(where: { !$0.folder }) {
                    reveal(item.path)
                }
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
}

struct ArchiveSummary: View {
    let archive: Archive

    var body: some View {
        HStack {
            Text("\(archive.fileCount) 个文件  ·  \(sizeText(archive.fileSize))")
            if archive.unexpandedCount > 0 {
                Text("·  \(archive.unexpandedCount) 项未展开").foregroundStyle(.orange)
                    .help("Payload 或 Scripts 编码不受支持，已保留原始文件")
            }
            if archive.skippedCount > 0 {
                Text("·  已跳过 \(archive.skippedCount) 个链接或特殊文件")
                    .help("跳过的条目不会被打开或导出")
            }
        }.foregroundStyle(.secondary)
    }
}

struct OverviewButton: View {
    @ObservedObject var session: Session

    var body: some View {
        if session.archive?.format != .binary {
            Button(action: session.showOverview) {
                Label("包信息总览", systemImage: "square.grid.2x2")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 9).padding(.vertical, 6).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(session.selection == nil ? Color.accentColor.opacity(0.15) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .padding(.horizontal, 9).padding(.top, 8)
        }
    }
}

struct ArchiveTrail: View {
    @ObservedObject var session: Session

    var body: some View {
        if let a = session.archive, !session.parents.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(session.parents.indices, id: \.self) { i in
                        Button { session.back(to: i) } label: {
                            Text(session.parents[i].archive.displayName)
                                .shortcutHint(.back, visible: i == session.parents.count - 1)
                        }
                            .buttonStyle(.link)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    Text(a.displayName).bold()
                }.padding(.horizontal).padding(.vertical, 6)
            }
            Divider()
        }
    }
}

struct ResourceDetail: View {
    @ObservedObject var session: Session
    let a: Archive

    var body: some View {
        #if !QUICK_LOOK
        if let hit = session.hit, hit.path == session.selection {
            SearchSource(archive: a, hit: hit) {
                session.hit = nil
                session.searchingContents = false
            }.id(hit.id)
        } else { detail }
        #else
        detail
        #endif
    }

    @ViewBuilder private var detail: some View {
        if let path = session.selection, let item = a.entries.first(where: { $0.path == path }) {
            Inspector(archive: a, item: item, reveal: session.reveal).id(item.id)
        } else if let path = session.selection {
            ContentUnavailableView((path as NSString).lastPathComponent, systemImage: "folder",
                description: Text("\(a.selection(path).filter { !$0.folder }.count) 个文件"))
        } else if a.format == .binary {
            ContentUnavailableView("选择资源以预览", systemImage: "doc.text.magnifyingglass")
        } else {
            PackageOverviewView(session: session, archive: a).id(ObjectIdentifier(a))
        }
    }
}

enum ResourceListing: String, CaseIterable {
    case tree = "目录", files = "文件", archives = "归档"

    func includes(_ item: Resource, query: String) -> Bool {
        switch self {
        case .tree: item.path.localizedCaseInsensitiveContains(query)
        case .files: !item.folder
        case .archives: !item.folder && ArchiveFormat.detect(item.name) != nil
        }
    }
}

struct PathSearchField: View {
    @Binding var query: String
    var searching: FocusState<Bool>.Binding

    var body: some View {
        TextField("搜索路径", text: $query)
            .focused(searching)
            .textFieldStyle(.roundedBorder)
            .padding(.trailing, query.isEmpty ? 0 : 20)
            .overlay(alignment: .trailing) {
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("清除搜索")
                }
            }
            .shortcutHint(.search)
            .onTapGesture { searching.wrappedValue = true }
            .padding(10)
    }
}

struct ResourceList: View {
    @ObservedObject var session: Session
    let a: Archive
    var listing: ResourceListing = .tree
    var export: ((String) -> Void)?

    var body: some View {
        List(selection: $session.selection) {
            if listing == .tree && session.query.isEmpty {
                ForEach(session.nodes) { node in branch(node) }
            } else {
                ForEach(a.entries.filter { listing.includes($0, query: session.query) }) { entry in
                    row(entry.name, entry.path, entry)
                }
            }
        }
        .listStyle(.sidebar)
    }

    func branch(_ node: Node) -> AnyView {
        if let children = node.children {
            return AnyView(DisclosureGroup(isExpanded: Binding(get: { session.expanded.contains(node.id) }, set: {
                if $0 { session.expanded.insert(node.id) } else { session.expanded.remove(node.id) }
            })) {
                ForEach(children) { child in branch(child) }
            } label: { row(node.name,node.id,nil) }.tag(node.id))
        }
        return AnyView(row(node.name,node.id,node.item))
    }

    func row(_ name: String, _ path: String, _ item: Resource?) -> some View {
        let folder = item?.asset == nil
        let ext = (name as NSString).pathExtension
        let nested = !folder && ArchiveFormat.detect(name) != nil
        return HStack {
            HStack {
                Image(nsImage: NSWorkspace.shared.icon(for: folder ? .folder : (UTType(filenameExtension: ext) ?? .data)))
                    .resizable().frame(width: 17,height: 17)
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
            }
            #if !QUICK_LOOK
            .overlay {
                if let item, !folder {
                    ResourceDrag(archive: a, item: item, session: session)
                        .accessibilityHidden(true)
                }
            }
            #endif
            if nested {
                Spacer()
                Button { session.enter(path) } label: {
                    Image(systemName: "chevron.right.circle")
                        .shortcutHint(.enter, visible: session.selection == path)
                }
                    .buttonStyle(.borderless).help("进入归档").accessibilityLabel("进入归档")
            }
        }.contentShape(Rectangle()).simultaneousGesture(TapGesture(count: 2).onEnded {
            if nested { session.enter(path) }
        }).tag(path).help(path).contextMenu {
            if nested { Button("进入归档") { session.enter(path) } }
            if let export { Button("导出…") { export(path) } }
            Button("复制原始路径") { copyText(path) }
        }
    }
}

struct CompactArchiveBrowser<Footer: View>: View {
    @ObservedObject var session: Session
    let archive: Archive
    var showsDetail = true
    @State private var listing = ResourceListing.tree
    var entering = false
    var detailAnimation: Animation?
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(spacing: 0) {
            ArchiveTrail(session: session)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    #if !QUICK_LOOK
                    ArchiveSidebar(session: session, archive: archive)
                    #else
                    OverviewButton(session: session)
                    Picker("显示内容", selection: $listing) {
                        ForEach(ResourceListing.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }.labelsHidden().pickerStyle(.segmented).padding(10)
                    if listing == .archives && !archive.entries.contains(where: { listing.includes($0, query: "") }) {
                        Text("没有嵌套归档").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ResourceList(session: session, a: archive, listing: listing)
                    }
                    #endif
                }.frame(width: showsDetail ? 236 : nil)
                if showsDetail {
                    Divider()
                    ResourceDetail(session: session, a: archive)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(entering ? 0 : 1)
                        .animation(detailAnimation, value: entering)
                }
            }
            Divider()
            HStack {
                ArchiveSummary(archive: archive)
                Spacer()
                footer()
            }.padding(.horizontal, 14).frame(height: 42)
        }.disabled(session.busy != nil)
    }
}
