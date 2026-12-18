import Foundation

struct PackageInfoDifference: Sendable {
    struct Row: Sendable, Identifiable {
        // LazyVStack shares identity across sections. Keep each row's ID when filtering.
        let id = UUID()
        let label: String
        let old: String?
        let new: String?

        var confirmedKind: ChangeKind?

        var kind: ChangeKind {
            if let confirmedKind { return confirmedKind }
            if old == new { return .unchanged }
            if old == nil { return .added }
            if new == nil { return .removed }
            return .modified
        }
    }

    struct Section: Sendable {
        let title: String
        let rows: [Row]
        let changes: [Row]

        init(_ title: String, _ rows: [Row]) {
            self.title = title
            self.rows = rows
            changes = rows.filter { $0.kind != .unchanged }
        }
    }

    let sections: [Section]
    let notices: [String]
    let sources: [String]
    var count: Int { sections.reduce(0) { $0 + $1.changes.count } }

    init(_ comparison: PackageComparison) throws {
        try self.init(old: PackageOverview(comparison.old, includeSDKs: true),
                      new: PackageOverview(comparison.new, includeSDKs: true))
    }

    init(old: PackageOverview, new: PackageOverview) throws {
        try Task.checkCancellation()
        sources = Set(old.sources + new.sources).sorted()
        var warnings = [old.manifestNotice.map { "旧版 · " + $0 }, new.manifestNotice.map { "新版 · " + $0 }].compactMap { $0 }
        let comparePermissions = warnings.isEmpty
        if !comparePermissions { warnings.append("清单不完整，已跳过权限对比。") }

        func signatures(_ info: PackageOverview) -> [String: String] {
            var fields = Dictionary(grouping: info.signatures, by: \.label).mapValues { $0.map(\.value) }
            if !info.chainFingerprints.isEmpty { fields["签名链 SHA-256"] = info.chainFingerprints }
            return fields.mapValues { Set($0).sorted().joined(separator: "\n") }
        }
        func fields(_ left: [String: String], _ right: [String: String]) -> [Row] {
            Set(left.keys).union(right.keys).sorted().map { Row(label: $0, old: left[$0], new: right[$0]) }
        }
        func membership(_ left: [String], _ right: [String]) -> [Row] {
            let a = Set(left), b = Set(right)
            return a.union(b).sorted().map {
                Row(label: $0, old: a.contains($0) ? "有" : nil, new: b.contains($0) ? "有" : nil)
            }
        }
        let identity = [
            Row(label: "应用名称", old: old.name, new: new.name),
            Row(label: "包名", old: old.identifier, new: new.identifier),
            Row(label: "版本", old: old.version, new: new.version),
            Row(label: "最低 SDK", old: old.minimumSDK, new: new.minimumSDK),
            Row(label: "目标 SDK", old: old.targetSDK, new: new.targetSDK),
            Row(label: "最低系统", old: old.minimumOS, new: new.minimumOS)
        ].filter { $0.old != nil || $0.new != nil }

        var groups = [Section]()
        if !old.missingMainManifest && !new.missingMainManifest {
            groups.append(Section("应用信息", identity))
        }
        groups.append(Section("架构", membership(old.architectures, new.architectures)))
        if let left = old.sdks, let right = new.sdks {
            let canAdd = !left.incomplete && old.manifestNotice == nil
            let canRemove = !right.incomplete && new.manifestNotice == nil
            if !canAdd { warnings.append("旧版 SDK 扫描不完整，已跳过新增判断。") }
            if !canRemove { warnings.append("新版 SDK 扫描不完整，已跳过移除判断。") }
            groups += Self.sdkSections(left, right, canAdd: canAdd, canRemove: canRemove)
        }
        groups.append(Section("签名信息", fields(signatures(old), signatures(new))))
        if comparePermissions {
            let rows = fields(old.usageDescriptions, new.usageDescriptions) + membership(old.permissionNames, new.permissionNames)
            let permissions = Dictionary(grouping: rows) { PermissionCategory.classify($0.label) }
            for category in PermissionCategory.allCases {
                if let items = permissions[category] {
                    groups.append(Section("权限 · " + category.rawValue, items))
                }
            }
        }
        notices = warnings
        try Task.checkCancellation()
        sections = groups.filter { !$0.rows.isEmpty }
    }

    private static func sdkSections(_ old: SDKReport, _ new: SDKReport, canAdd: Bool, canRemove: Bool) -> [Section] {
        let left = Dictionary(uniqueKeysWithValues: old.matches.map { ($0.name, $0) })
        let right = Dictionary(uniqueKeysWithValues: new.matches.map { ($0.name, $0) })
        var rows = [ChangeKind: [Row]]()

        func describe(_ sdk: SDKReport.Match, modules: [String]? = nil) -> String {
            let source = sdk.hasCode ? "代码特征" : "仅配置或资源"
            let lines = (modules ?? sdk.versions.keys.sorted()).map { module in
                let versions = sdk.versions[module, default: []].sorted().joined(separator: "、")
                return module + " · " + versions
            }
            return lines.isEmpty ? source + " · 版本未知" : ([source] + lines).joined(separator: "\n")
        }

        for name in Set(left.keys).union(right.keys).sorted() {
            switch (left[name], right[name]) {
            case (nil, let sdk?) where canAdd:
                rows[.added, default: []].append(Row(label: name, old: nil, new: describe(sdk)))
            case (let sdk?, nil) where canRemove:
                rows[.removed, default: []].append(Row(label: name, old: describe(sdk), new: nil))
            case (let a?, let b?):
                // Missing, conflicting or unrelated module metadata cannot prove a version change.
                let changed = a.versions.keys.filter { module in
                    guard let x = a.versions[module], let y = b.versions[module] else { return false }
                    return x.count == 1 && y.count == 1 && x != y
                }.sorted()
                if changed.isEmpty {
                    rows[.unchanged, default: []].append(Row(label: name, old: describe(a), new: describe(b),
                                                            confirmedKind: .unchanged))
                } else {
                    rows[.modified, default: []].append(Row(label: name, old: describe(a, modules: changed),
                                                           new: describe(b, modules: changed)))
                }
            default: break
            }
        }
        return [Section("第三方 SDK · 新增", rows[.added] ?? []),
                Section("第三方 SDK · 移除", rows[.removed] ?? []),
                Section("第三方 SDK · 版本变化", rows[.modified] ?? []),
                Section("第三方 SDK · 未发现可确认的版本变化", rows[.unchanged] ?? [])]
    }
}
