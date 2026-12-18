import Foundation

struct PackageInfoDifference: Sendable {
    struct Row: Sendable {
        let label: String
        let old: String?
        let new: String?

        var kind: ChangeKind {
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
        try self.init(old: PackageOverview(comparison.old), new: PackageOverview(comparison.new))
    }

    init(old: PackageOverview, new: PackageOverview) throws {
        try Task.checkCancellation()
        sources = Set(old.sources + new.sources).sorted()
        notices = [old.manifestNotice.map { "旧版 · " + $0 }, new.manifestNotice.map { "新版 · " + $0 }].compactMap { $0 }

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
        groups.append(Section("签名信息", fields(signatures(old), signatures(new))))
        // Incomplete manifests cannot establish that a permission was removed or added.
        if notices.isEmpty {
            groups.append(Section("用途说明", fields(old.usageDescriptions, new.usageDescriptions)))
            groups.append(Section("权限与授权项", membership(old.permissionNames, new.permissionNames)))
        }
        try Task.checkCancellation()
        sections = groups.filter { !$0.rows.isEmpty }
    }
}
