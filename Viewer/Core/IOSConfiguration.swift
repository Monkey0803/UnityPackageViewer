import Foundation

// Project only the two relevant entitlements. A profile describes allowed
// capabilities and must never supply a missing signed Universal Link.
struct IOSCapabilities: Sendable {
    let groups: [String]
    let domains: [String]

    init(_ values: [String: Any]) {
        groups = IOSConfiguration.strings(values["com.apple.security.application-groups"])
        domains = IOSConfiguration.strings(values["com.apple.developer.associated-domains"])
    }

    var universalLinks: [String] {
        domains.compactMap { value in
            let prefix = "applinks:"
            guard value.hasPrefix(prefix), value.count > prefix.count else { return nil }
            return String(value.dropFirst(prefix.count))
        }
    }
}

struct IOSConfiguration: Sendable {
    struct Section: Sendable {
        let title: String
        let items: [String]
    }

    let schemes: [String]
    let queries: [String]
    let ats: [String]
    var signed: IOSCapabilities?
    var profile: IOSCapabilities?

    init(info: [String: Any]) {
        let types = info["CFBundleURLTypes"] as? [Any] ?? []
        var seen = Set<String>()
        schemes = types.compactMap { $0 as? [String: Any] }
            .flatMap { Self.strings($0["CFBundleURLSchemes"]) }
            .filter { seen.insert($0.lowercased()).inserted }
        queries = Self.strings(info["LSApplicationQueriesSchemes"])
        ats = Self.transportSecurity(info["NSAppTransportSecurity"])
    }

    static func strings(_ value: Any?) -> [String] {
        guard let array = value as? [Any] else { return [] }
        var seen = Set<String>()
        return array.compactMap {
            guard let text = ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty, seen.insert(text).inserted else { return nil }
            return text
        }
    }

    // Show declared settings, not a guessed effective policy for a particular OS.
    private static func transportSecurity(_ value: Any?) -> [String] {
        guard let value else { return [] }
        guard let settings = value as? [String: Any] else { return ["NSAppTransportSecurity 格式无效"] }

        func flags(_ dictionary: [String: Any]) -> [String] {
            dictionary.keys.sorted().compactMap { key in
                guard key != "NSExceptionDomains", key != "NSPinnedDomains" else { return nil }
                if ["NSPinnedCAIdentities", "NSPinnedLeafIdentities"].contains(key),
                   let identities = dictionary[key] as? [Any] {
                    return key + " · " + String(identities.count) + " 项"
                }
                if let number = dictionary[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                    return key + (number.boolValue ? " = true" : " = false")
                }
                if let text = dictionary[key] as? String { return key + " = " + text }
                return key + " · 无法解析"
            }
        }

        var rows = flags(settings)
        for (key, title) in [("NSExceptionDomains", "例外域名"), ("NSPinnedDomains", "证书固定域名")] {
            guard let raw = settings[key] else { continue }
            guard let domains = raw as? [String: Any] else {
                rows.append(key + " 格式无效")
                continue
            }
            for domain in domains.keys.sorted() {
                let label = title + " · " + domain
                guard let options = domains[domain] as? [String: Any] else {
                    rows.append(label + " · 格式无效")
                    continue
                }
                let details = flags(options).joined(separator: "\n")
                rows.append(details.isEmpty ? label : label + "\n" + details)
            }
        }
        return rows
    }

    var plistSections: [Section] {
        var result = [Section(title: "URL Schemes", items: schemes)]
        if !queries.isEmpty { result.append(Section(title: "允许查询的 Scheme（非入口）", items: queries)) }
        result.append(Section(title: "ATS · 网络传输配置", items: ats))
        return result
    }

    var sections: [Section] {
        var result = plistSections
        result.insert(Section(title: "Universal Links", items: signed?.universalLinks ?? []), at: 1)
        result.append(Section(title: "App Groups", items: signed?.groups ?? []))
        result.append(Section(title: "Associated Domains", items: signed?.domains ?? []))
        if let profile {
            if !profile.groups.isEmpty { result.append(Section(title: "描述文件允许的 App Groups", items: profile.groups)) }
            if !profile.domains.isEmpty { result.append(Section(title: "描述文件允许的 Associated Domains", items: profile.domains)) }
        }
        return result
    }
}
