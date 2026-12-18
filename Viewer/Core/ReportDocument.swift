import Foundation

// HTML and Markdown share section order, columns and value formatting.
struct ReportDocument {
    let html: Bool
    private var output = ""

    init(html: Bool) { self.html = html }

    mutating func render(_ report: AnalysisReport) throws -> Data {
        let title = report.comparison == nil ? "包分析报告" : "双包对比报告"
        let timestamp = report.generatedAt.ISO8601Format()
        if html {
            output = """
            <!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'">
            <title>PackLens · \(title)</title><style>\(Self.css)</style></head>
            <body><main><header><small>PACKLENS &nbsp; / &nbsp; \(timestamp)</small><h1>\(title)</h1>
            <p>\(report.scope)</p></header>
            """
        } else {
            output = "# PackLens · \(title)\n\n\(timestamp)\n\n\(report.scope)\n\n"
        }
        if let diff = report.comparison {
            try changes(diff, packages: report.packages)
        }
        for package in report.packages {
            try Task.checkCancellation()
            try details(package)
        }
        if let diff = report.comparison {
            heading("文件变更（\(diff.files.count)）")
            if diff.files.isEmpty { note("没有文件变更") }
            else {
                try table(["路径", "变更", "旧版字节", "新版字节", "变化字节", "附带 .meta"], diff.files) { row in
                    [row.path, row.kind.rawValue, row.oldBytes.map(String.init), row.newBytes.map(String.init),
                     Self.signed(row.deltaBytes), row.metaChanged ? "已变化" : nil]
                }
            }
        }
        if html { output += "</main></body></html>\n" }
        return Data(output.utf8)
    }

    private static func signed(_ value: Int) -> String { value > 0 ? "+\(value)" : String(value) }

    private static func size(_ bytes: Int) -> String {
        if bytes < 1000 { return "\(bytes) B" }
        return sizeText(bytes) + " (\(bytes) B)"
    }

    private mutating func changes(_ diff: AnalysisReport.Difference, packages: [AnalysisReport.Package]) throws {
        heading("变化摘要")
        try table(["版本", "文件名", "文件数", "包体积", "展开体积"], packages) { item in
            [item.role == "old" ? "旧版" : "新版", item.filename, String(item.fileCount),
             Self.size(item.packageBytes), Self.size(item.expandedBytes)]
        }
        note("包体积 \(Self.signed(diff.packageDeltaBytes)) B　展开体积 \(Self.signed(diff.expandedDeltaBytes)) B")
        note(ChangeKind.allCases.map { "\($0.rawValue) \(diff.counts[$0.rawValue, default: 0])" }.joined(separator: "　"))
        for warning in diff.notices { note(warning) }
        if !diff.notices.isEmpty { note("清单不完整，已跳过权限对比。") }
        heading("包信息变更（\(diff.fields.count)）", level: 3)
        if diff.fields.isEmpty { note("已比较的字段没有变化") }
        else {
            try table(["类别", "字段", "变更", "旧版", "新版"], diff.fields) {
                [$0.section, $0.field, $0.kind.rawValue, $0.old, $0.new]
            }
        }
        heading("按文件类型统计变化", level: 3)
        if diff.distributionChanges.isEmpty { note("各类型的文件数和展开体积没有变化") }
        else {
            try table(["文件类型", "文件数变化", "旧版字节", "新版字节", "变化字节"], diff.distributionChanges) {
                [$0.type, Self.signed($0.deltaCount), String($0.oldBytes), String($0.newBytes), Self.signed($0.deltaBytes)]
            }
        }
    }

    private mutating func details(_ item: AnalysisReport.Package) throws {
        let prefix = item.role == "old" ? "旧版 · " : item.role == "new" ? "新版 · " : ""
        heading(prefix + item.filename)
        for warning in item.notices { note(warning) }
        let fields: [(String, String?)] = [
            ("格式", item.format.uppercased()), ("应用名称", item.name), ("包名", item.identifier),
            ("版本", item.version), ("最低 SDK", item.minimumSDK), ("目标 SDK", item.targetSDK),
            ("最低系统", item.minimumOS), ("架构", item.architectures.isEmpty ? nil : item.architectures.joined(separator: "、")),
            ("文件数量", String(item.fileCount)), ("包体积", Self.size(item.packageBytes)),
            ("展开体积", Self.size(item.expandedBytes))
        ]
        try table(["包信息", "值"], fields.filter { $0.1 != nil }) { [$0.0, $0.1] }
        heading("体积分布", level: 3)
        if item.distribution.isEmpty { note("没有普通文件") }
        else {
            try table(["文件类型", "文件数", "展开字节", "占比"], item.distribution, percent: { $0.percent }) {
                [$0.type, String($0.count), String($0.bytes), String(format: "%.2f%%", $0.percent)]
            }
        }
        heading("签名信息", level: 3)
        if item.signatures.isEmpty { note("未读取到签名信息") }
        else { try table(["字段", "值"], item.signatures) { [$0.label, $0.value] } }
        heading("权限与用途说明", level: 3)
        if item.permissions.isEmpty && item.usageDescriptions.isEmpty { note("未读取到权限声明") }
        if !item.permissions.isEmpty { try table(["权限与授权项"], item.permissions) { [$0] } }
        if !item.usageDescriptions.isEmpty {
            try table(["用途", "说明"], item.usageDescriptions.keys.sorted()) { [$0, item.usageDescriptions[$0]] }
        }
    }

    private mutating func heading(_ text: String, level: Int = 2) {
        output += html ? "<h\(level)>\(escape(text))</h\(level)>\n" : String(repeating: "#", count: level) + " " + escape(text) + "\n\n"
    }

    private mutating func note(_ text: String) {
        output += html ? "<p>\(escape(text))</p>\n" : escape(text) + "\n\n"
    }

    private mutating func table<T>(_ headers: [String], _ rows: [T], percent: ((T) -> Double)? = nil,
                                   cells: (T) -> [String?]) throws {
        if html {
            output += "<div><table><thead><tr>" + headers.map { "<th>\($0)</th>" }.joined() + "</tr></thead><tbody>\n"
        } else {
            output += "| " + headers.joined(separator: " | ") + " |\n|" + String(repeating: " --- |", count: headers.count) + "\n"
        }
        for row in rows {
            try Task.checkCancellation()
            let values = cells(row).map { escape($0 ?? "—") }
            if html {
                output += "<tr>"
                for (index, value) in values.enumerated() {
                    output += "<td>"
                    if index == values.count - 1, let percent {
                        output += "<meter min=\"0\" max=\"100\" value=\"\(percent(row))\"></meter> "
                    }
                    output += value + "</td>"
                }
                output += "</tr>\n"
            } else {
                output += "| " + values.joined(separator: " | ") + " |\n"
            }
        }
        output += html ? "</tbody></table></div>\n" : "\n"
    }

    private func escape(_ text: String) -> String {
        var result = ""
        for character in text.unicodeScalars {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "|": result += html ? "|" : "&#124;"
            case "\\", "`", "*", "_", "[", "]", "~", "!":
                if !html { result += "\\" }
                result.unicodeScalars.append(character)
            default:
                if CharacterSet.newlines.contains(character) { result += "<br>" }
                else { result.unicodeScalars.append(character) }
            }
        }
        return result
    }

    private static let css = """
    *{box-sizing:border-box}body{margin:0;background:#f3f6fa;color:#16283e;font:15px/1.55 system-ui,sans-serif}
    main{max-width:1000px;margin:auto;padding:32px 4% 64px;overflow-wrap:anywhere}
    header{background:#113050;color:white;border-radius:16px;padding:26px 30px}
    small{color:#90e2de;letter-spacing:.1em;font-weight:600}h1{font-size:30px;margin:12px 0 6px}
    header p{margin:0;color:#d9e7f4}h2{font-size:22px;margin:36px 0 14px;border-left:4px solid #087b7b;padding-left:12px}
    h3{font-size:17px;margin:24px 0 10px}div{overflow:auto;border:1px solid #dce4ec;border-radius:10px;margin:10px 0}
    table{background:white;width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums;text-align:left}
    th,td{padding:9px 14px;vertical-align:top}th{background:#e4edf5;white-space:nowrap;color:#324f6c}
    tbody tr:nth-child(even){background:#f8fafc}tbody tr:hover{background:#e2f4f4}
    meter{width:90px;vertical-align:middle;accent-color:#087b7b}meter::-webkit-meter-optimum-value{background:#087b7b}
    @media(max-width:640px){th,td{padding:7px}meter{display:none}table{font-size:13px}header{padding:18px}}
    @media print{body,header,header p,small{background:white;color:black}main,header{padding:0}div{overflow:visible}
    th{white-space:normal}h2,h3{break-after:avoid}tr{break-inside:avoid}}
    """
}
