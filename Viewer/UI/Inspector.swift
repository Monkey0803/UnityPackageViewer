import SwiftUI
import UniformTypeIdentifiers

func sizeText(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

struct Inspector: View {
    let archive: Archive
    let item: Resource
    @State private var tab = 0
    @State private var raw = false
    @State private var preview: Preview?
    @State private var zoom = 1.0

    private var slice: Slice? {
        switch tab {
        case 1: item.meta
        case 2: item.thumbnail
        default: item.asset
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(nsImage: NSWorkspace.shared.icon(for: item.folder ? .folder : (UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data)))
                    .resizable().frame(width: 36,height: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(item.path).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(item.path)
                }
                Spacer()
                if let slice { Text(sizeText(slice.size)).foregroundStyle(.secondary) }
                Button { copyPath(item.path) } label: { Image(systemName: "doc.on.doc") }
                    .help("复制原始路径").accessibilityLabel("复制原始路径")
            }.padding()
            Divider()
            HStack {
                Picker("内容",selection: $tab) {
                    Text(item.folder ? "目录" : "资源").tag(0)
                    if item.meta != nil { Text(".meta").tag(1) }
                    if item.thumbnail != nil { Text("缩略图").tag(2) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                switch preview {
                case .text(_, .some, _): toggle("格式化", "原文")
                case .plist: toggle("属性树", "XML")
                case .image(_,let w,let h):
                    Text("\(w) × \(h)").foregroundStyle(.secondary)
                    Button { zoom = max(0.25, zoom/1.25) } label: { Image(systemName: "minus.magnifyingglass") }.help("缩小")
                    Button("\(Int(zoom*100))%") { zoom = 1 }.help("恢复原始尺寸")
                    Button { zoom = min(8,zoom*1.25) } label: { Image(systemName: "plus.magnifyingglass") }.help("放大")
                default: EmptyView()
                }
            }.controlSize(.small).padding(.horizontal,16).padding(.vertical,9)
            Divider()
            Group {
                switch preview {
                case .image(let image,_,_):
                    GeometryReader { area in
                        ScrollView([.horizontal,.vertical]) {
                            Image(decorative: image, scale: 1).resizable()
                                .frame(width: CGFloat(image.width)*zoom,height: CGFloat(image.height)*zoom)
                                .frame(minWidth: area.size.width,minHeight: area.size.height)
                        }
                    }
                case .text(let text, let pretty, let truncated):
                    if truncated { Text("仅显示前 1 MiB").foregroundStyle(.secondary).padding(6) }
                    TextPane(content: raw ? text : (pretty ?? text))
                case .hex(let hex, let truncated):
                    Text(truncated ? "十六进制 · 仅显示前 4 KiB" : "十六进制").padding(6)
                    TextPane(content: hex, numbered: false)
                case .plist(let tree,let xml):
                    if raw { TextPane(content: xml) }
                    else {
                        List(tree.children ?? [tree], children: \.children) { node in
                            Text(verbatim: node.label).textSelection(.enabled)
                        }
                    }
                case nil:
                    if slice == nil { ContentUnavailableView("文件夹", systemImage: "folder") }
                    else { ProgressView() }
                }
            }.frame(maxWidth: .infinity,maxHeight: .infinity)
        }
        .task(id: tab) {
            preview = nil
            raw = false
            zoom = 1
            guard let slice else { return }
            let name = tab == 0 ? item.name : (tab == 1 ? "asset.meta" : "preview.png")
            let a = archive
            let result = await Task.detached { Preview.load(a,slice,name:name) }.value
            if !Task.isCancelled { preview = result }
        }
    }

    private func toggle(_ a: String, _ b: String) -> some View {
        Picker("显示方式",selection: $raw) {
            Text(a).tag(false)
            Text(b).tag(true)
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
    }
}

func copyPath(_ path: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(path, forType: .string)
}
