import SwiftUI

struct SigningView: View {
    let document: SigningDocument
    var showName = true
    @State private var page = Page.overview
    @State private var selected = 0
    @State private var query = ""
    @State private var mode = 0

    private enum Page: String, Hashable {
        case overview = "概览", certificates = "证书", permissions = "权限", devices = "设备", source = "原文"
    }
    private var pages: [Page] {
        var values: [Page] = [.overview]
        if !document.certificates.isEmpty { values.append(.certificates) }
        if let profile = document.profile {
            if !profile.permissions.isEmpty { values.append(.permissions) }
            if !profile.devices.isEmpty { values.append(.devices) }
            if profile.source != nil { values.append(.source) }
        } else { values.append(.source) }
        return values
    }

    var body: some View {
        VStack(spacing: 0) {
            if showName {
                HStack {
                    Image(systemName: "doc.text").font(.title2).foregroundStyle(.tint)
                    Text(verbatim: document.name).font(.headline).lineLimit(1).truncationMode(.middle)
                        .frame(minWidth: 0, idealWidth: 180, maxWidth: .infinity, alignment: .leading)
                }.padding(12)
            }
            HStack {
                Picker("签名详情", selection: $page) {
                    ForEach(pages, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
                    .onChange(of: page) { query = "" }
                #if !QUICK_LOOK
                if page == .source && (document.profile == nil || mode != 0) {
                    DocumentFindButton()
                }
                #endif
            }.padding(10)
            Divider()
            if page == .certificates || (page == .source && document.profile == nil) {
                if document.certificates.count > 1 {
                    Picker("证书", selection: $selected) {
                        ForEach(document.certificates.indices, id: \.self) { index in
                            Text("\(index + 1) · \(document.certificates[index].name)").tag(index)
                        }
                    }.padding(10)
                }
            }
            Group {
                switch page {
                case .overview: overview
                case .certificates:
                    if document.certificates.indices.contains(selected) {
                        let certificate = document.certificates[selected]
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                validity(certificate.validity)
                                fields(certificate.fields)
                            }.padding()
                        }
                    }
                case .permissions: searchable(document.profile?.permissions ?? [], prompt: "搜索权限")
                case .devices:
                    searchable((document.profile?.devices ?? []).map { SigningField("UDID", $0) }, prompt: "搜索设备 UDID")
                case .source: source
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            Text("仅解析内容，未验证签名完整性或证书信任。")
                .font(.caption).foregroundStyle(.secondary).padding(8)
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(document.kind).font(.title3.bold())
                if document.skippedKey {
                    Label("已忽略私钥，仅显示公开证书", systemImage: "lock.fill").foregroundStyle(.orange)
                }
                if let profile = document.profile {
                    validity(profile.validity)
                    fields(profile.fields)
                } else if document.certificates.count == 1, let first = document.certificates.first {
                    Text(verbatim: first.name).font(.headline)
                    validity(first.validity)
                }
                Divider()
                Text("证书 · \(document.certificates.count) 张").font(.headline)
                ForEach(document.certificates.indices, id: \.self) { i in
                    Button {
                        selected = i
                        page = .certificates
                    } label: {
                        HStack {
                            Image(systemName: "doc.badge.ellipsis")
                            Text(verbatim: document.certificates[i].name)
                            Spacer()
                            if document.certificates.count > 1,
                               let status = document.certificates[i].validity.status(at: .now) {
                                Text(status.rawValue).font(.caption).foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right")
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding().frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
        }
    }

    private func validity(_ range: SigningValidity) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(alignment: .leading, spacing: 6) {
                if let status = range.status(at: context.date) {
                    let colors: [SigningValidity.Status: Color] = [.pending: .yellow, .expired: .red, .soon: .orange, .valid: .green]
                    HStack {
                        Circle().fill(colors[status] ?? .secondary).frame(width: 9, height: 9)
                        Text(status.rawValue).bold()
                        if let end = range.end, end > context.date {
                            Text("剩余 \(Int(ceil(end.timeIntervalSince(context.date) / 86400))) 天")
                        }
                    }
                }
                if let start = range.start { Text("生效时间  \(start.formatted(date: .numeric, time: .standard))") }
                if let end = range.end { Text("过期时间  \(end.formatted(date: .numeric, time: .standard))") }
            }.textSelection(.enabled)
        }
    }

    private func fields(_ values: [SigningField]) -> some View {
        ForEach(values.indices, id: \.self) { i in
            let field = values[i]
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: field.label).font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: field.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button { copyText(field.value) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).help("复制\(field.label)").accessibilityLabel("复制\(field.label)")
            }
        }
    }

    private func searchable(_ values: [SigningField], prompt: String) -> some View {
        let filtered = query.isEmpty ? values : values.filter {
            $0.label.localizedCaseInsensitiveContains(query) || $0.value.localizedCaseInsensitiveContains(query)
        }
        return VStack {
            #if !QUICK_LOOK
            TextField(prompt, text: $query).textFieldStyle(.roundedBorder).padding([.top, .horizontal])
            #endif
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if filtered.isEmpty { Text("无匹配结果").foregroundStyle(.secondary) }
                    fields(filtered)
                }.padding()
            }
        }
    }

    @ViewBuilder private var source: some View {
        switch document.profile?.source {
        case .json(let raw, let pretty):
            VStack {
                Picker("内容", selection: $mode) {
                    Text("属性树").tag(0)
                    Text("格式化").tag(1)
                    Text("原文").tag(2)
                }.labelsHidden().pickerStyle(.segmented).padding(8)
                if mode == 0 { JSONTreeView(text: raw, lines: false, truncated: false) }
                else { TextPane(content: mode == 1 ? pretty : raw, language: "json", folding: mode == 1) }
            }
        case .plist(let tree, let xml):
            VStack {
                Picker("内容", selection: $mode) {
                    Text("属性树").tag(0)
                    Text("XML").tag(1)
                }.labelsHidden().pickerStyle(.segmented).padding(8)
                if mode == 0 { PropertyTable(root: tree) }
                else { TextPane(content: xml, language: "xml") }
            }
        case nil:
            if document.profile == nil, document.certificates.indices.contains(selected) {
                TextPane(content: document.certificates[selected].pem, numbered: false)
            }
        }
    }
}
