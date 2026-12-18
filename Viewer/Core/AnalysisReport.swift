import Foundation

enum ReportFormat: String, CaseIterable, Sendable {
    case html = "HTML", markdown = "Markdown", json = "JSON"

    var suffix: String {
        switch self {
        case .html: "html"
        case .markdown: "md"
        case .json: "json"
        }
    }
}

// Only project display metadata into the report. Never encode source URLs, archive data or certificate bodies.
struct AnalysisReport: Encodable, Sendable {
    struct FileType: Encodable, Sendable {
        let type: String
        let count: Int
        let bytes: Int
        let percent: Double
    }

    struct Package: Encodable, Sendable {
        let role: String
        let filename: String
        let format: String
        let name: String?
        let identifier: String?
        let version: String?
        let minimumSDK: String?
        let targetSDK: String?
        let minimumOS: String?
        let architectures: [String]
        let signatures: [SigningField]
        let permissions: [String]
        let permissionGroups: [PermissionGroup]
        let usageDescriptions: [String: String]
        let fileCount: Int
        let packageBytes: Int
        let expandedBytes: Int
        let distribution: [FileType]
        let notices: [String]

        init(_ archive: Archive, info: PackageOverview, role: String) throws {
            self.role = role
            filename = archive.displayName
            format = archive.format.rawValue
            name = info.name
            identifier = info.identifier
            version = info.version
            minimumSDK = info.minimumSDK
            targetSDK = info.targetSDK
            minimumOS = info.minimumOS
            architectures = info.architectures
            signatures = info.signatures + info.chainFingerprints.map { SigningField("签名链 SHA-256", $0) }
            permissions = info.permissionNames
            permissionGroups = info.permissionGroups
            usageDescriptions = info.usageDescriptions
            fileCount = archive.fileCount
            packageBytes = archive.packageSize
            expandedBytes = archive.fileSize
            distribution = try info.distribution.map { row in
                try Task.checkCancellation()
                let share = archive.fileSize == 0 ? 0 : Double(row.bytes) * 100 / Double(archive.fileSize)
                return FileType(type: row.id, count: row.count, bytes: row.bytes, percent: share)
            }
            notices = [info.manifestNotice,
                       archive.skippedCount > 0 ? "已跳过 \(archive.skippedCount) 个链接或特殊文件" : nil,
                       archive.unexpandedCount > 0 ? "有 \(archive.unexpandedCount) 项未展开" : nil].compactMap { $0 }
        }
    }

    struct FieldChange: Encodable, Sendable {
        let section: String
        let field: String
        let kind: ChangeKind
        let old: String?
        let new: String?
    }

    struct PathChange: Encodable, Sendable {
        let path: String
        let kind: ChangeKind
        let oldBytes: Int?
        let newBytes: Int?
        let deltaBytes: Int
        let assetChanged: Bool
        let metaChanged: Bool
    }

    struct TypeChange: Encodable, Sendable {
        let type: String
        let oldBytes: Int
        let newBytes: Int
        let deltaBytes: Int
        let deltaCount: Int

        static func changes(from old: [FileType], to new: [FileType]) throws -> [Self] {
            let left = Dictionary(uniqueKeysWithValues: old.map { ($0.type, $0) })
            let right = Dictionary(uniqueKeysWithValues: new.map { ($0.type, $0) })
            let rows = try Set(left.keys).union(right.keys).compactMap { key -> Self? in
                try Task.checkCancellation()
                let a = left[key]?.bytes ?? 0, b = right[key]?.bytes ?? 0
                let count = (right[key]?.count ?? 0) - (left[key]?.count ?? 0)
                guard a != b || count != 0 else { return nil }
                return Self(type: key, oldBytes: a, newBytes: b, deltaBytes: b - a, deltaCount: count)
            }
            return rows.sorted {
                abs($0.deltaBytes) == abs($1.deltaBytes) ? $0.type < $1.type : abs($0.deltaBytes) > abs($1.deltaBytes)
            }
        }
    }

    struct Difference: Encodable, Sendable {
        let packageDeltaBytes: Int
        let expandedDeltaBytes: Int
        let counts: [String: Int]
        let fields: [FieldChange]
        let distributionChanges: [TypeChange]
        let files: [PathChange]
        let notices: [String]

        init(_ pair: PackageComparison, info: PackageInfoDifference, old: Package, new: Package) throws {
            distributionChanges = try TypeChange.changes(from: old.distribution, to: new.distribution)
            packageDeltaBytes = pair.new.packageSize - pair.old.packageSize
            expandedDeltaBytes = pair.new.fileSize - pair.old.fileSize
            counts = Dictionary(uniqueKeysWithValues: ChangeKind.allCases.map { ($0.rawValue, pair.counts[$0, default: 0]) })
            notices = info.notices
            fields = try info.sections.flatMap { section in
                try section.changes.map { row in
                    try Task.checkCancellation()
                    return FieldChange(section: section.title, field: row.label, kind: row.kind, old: row.old, new: row.new)
                }
            }
            files = try pair.files.compactMap { file in
                try Task.checkCancellation()
                guard file.kind != .unchanged else { return nil }
                let old = file.old?.asset?.size, new = file.new?.asset?.size
                return PathChange(path: file.id, kind: file.kind, oldBytes: old, newBytes: new,
                                  deltaBytes: (new ?? 0) - (old ?? 0), assetChanged: file.assetChanged,
                                  metaChanged: file.metaChanged)
            }
        }
    }

    let schemaVersion = 1
    let generatedAt: Date
    let packages: [Package]
    let comparison: Difference?
    let scope = "按当前层普通文件的展开字节统计，嵌套包按文件计。签名信息未验签，权限仅代表包内声明。"

    init(archive: Archive, generatedAt: Date = Date()) throws {
        self.generatedAt = generatedAt
        let info = try PackageOverview(archive, summarizeDistribution: false)
        packages = [try Package(archive, info: info, role: "current")]
        comparison = nil
    }

    init(comparison pair: PackageComparison, generatedAt: Date = Date()) throws {
        self.generatedAt = generatedAt
        let old = try PackageOverview(pair.old, summarizeDistribution: false, includeSDKs: true)
        let new = try PackageOverview(pair.new, summarizeDistribution: false, includeSDKs: true)
        let left = try Package(pair.old, info: old, role: "old")
        let right = try Package(pair.new, info: new, role: "new")
        packages = [left, right]
        comparison = try Difference(pair, info: PackageInfoDifference(old: old, new: new), old: left, new: right)
    }

    func data(_ format: ReportFormat) throws -> Data {
        try Task.checkCancellation()
        switch format {
        case .json:
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(self)
        case .html, .markdown:
            var document = ReportDocument(html: format == .html)
            return try document.render(self)
        }
    }

    static func export(_ format: ReportFormat, archive: Archive, comparison: PackageComparison?, to url: URL) throws {
        let target = url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let sources = [archive.source, comparison?.old.source, comparison?.new.source].compactMap { $0 }
        guard url.isFileURL, !sources.contains(where: {
            $0.resolvingSymlinksInPath().standardizedFileURL.path.lowercased() == target
        }) else { throw ViewerError("报告不能覆盖正在分析的源文件") }
        let report = try comparison.map { try Self(comparison: $0) } ?? Self(archive: archive)
        let output = try report.data(format)
        try Task.checkCancellation()
        try output.write(to: url, options: .atomic)
    }
}
