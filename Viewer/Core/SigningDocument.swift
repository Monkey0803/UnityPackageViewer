import Foundation
import Security
import CryptoKit
import UniformTypeIdentifiers

struct SigningValidity: Sendable {
    let start: Date?
    let end: Date?

    enum Status: String { case pending = "尚未生效", expired = "已过期", soon = "即将过期", valid = "有效" }

    func status(at now: Date) -> Status? {
        if let start, now < start { return .pending }
        guard let end else { return nil }
        if now >= end { return .expired }
        return end.timeIntervalSince(now) <= 30 * 86400 ? .soon : .valid
    }
}

struct SigningField: Sendable, Encodable {
    let label: String
    let value: String
    init(_ label: String, _ value: String) { self.label = label; self.value = value }
}

struct CertificateInfo: Sendable {
    let name: String
    let fields: [SigningField]
    let validity: SigningValidity
    let pem: String
    let sha256: String

    init(_ cert: SecCertificate) {
        let data = SecCertificateCopyData(cert) as Data
        let values = SecCertificateCopyValues(cert, nil, nil) as? [String: [String: Any]] ?? [:]
        func value(_ key: CFString) -> Any? { values[key as String]?[kSecPropertyKeyValue as String] }
        func date(_ key: CFString) -> Date? {
            (value(key) as? NSNumber).map { Date(timeIntervalSinceReferenceDate: $0.doubleValue) }
        }
        func attributes(_ key: CFString) -> [(String, String)] {
            (value(key) as? [[String: Any]] ?? []).compactMap { field in
                guard let label = field[kSecPropertyKeyLabel as String] as? String,
                      let text = field[kSecPropertyKeyValue as String] as? String else { return nil }
                return (label, text)
            }
        }
        func algorithm(_ key: CFString) -> String {
            guard let oid = attributes(key).first?.1 else { return "未知" }
            let names = ["1.2.840.113549.1.1.1": "RSA", "1.2.840.10045.2.1": "EC",
                         "1.2.840.113549.1.1.11": "SHA-256 / RSA", "1.2.840.113549.1.1.12": "SHA-384 / RSA",
                         "1.2.840.113549.1.1.13": "SHA-512 / RSA", "1.2.840.10045.4.3.2": "SHA-256 / ECDSA",
                         "1.2.840.10045.4.3.3": "SHA-384 / ECDSA", "1.2.840.10045.4.3.4": "SHA-512 / ECDSA"]
            return names[oid] ?? oid
        }
        func hex(_ bytes: some Sequence<UInt8>) -> String {
            bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
        }
        let subject = attributes(kSecOIDX509V1SubjectName)
        name = SecCertificateCopySubjectSummary(cert) as String? ?? "X.509"
        validity = SigningValidity(start: date(kSecOIDX509V1ValidityNotBefore), end: date(kSecOIDX509V1ValidityNotAfter))
        var details = [SigningField("主体", subject.isEmpty ? name : subject.map(\.1).joined(separator: ", "))]
        let issuer = attributes(kSecOIDX509V1IssuerName).map(\.1).joined(separator: ", ")
        if !issuer.isEmpty { details.append(SigningField("颁发者", issuer)) }
        if let org = subject.first(where: { $0.0 == "2.5.4.10" }) { details.append(SigningField("组织", org.1)) }
        if let serial = SecCertificateCopySerialNumberData(cert, nil) as Data? {
            details.append(SigningField("序列号", hex(serial)))
        }
        var keyDescription = algorithm(kSecOIDX509V1SubjectPublicKeyAlgorithm)
        if let key = SecCertificateCopyKey(cert), let attrs = SecKeyCopyAttributes(key) as? [String: Any],
           let bits = attrs[kSecAttrKeySizeInBits as String] as? Int { keyDescription += " · \(bits) bit" }
        details.append(SigningField("公钥", keyDescription))
        details.append(SigningField("签名算法", algorithm(kSecOIDX509V1SignatureAlgorithm)))
        sha256 = hex(SHA256.hash(data: data))
        details.append(SigningField("SHA-256", sha256))
        details.append(SigningField("SHA-1", hex(Insecure.SHA1.hash(data: data))))
        fields = details
        pem = "-----BEGIN CERTIFICATE-----\n" +
            data.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]) +
            "\n-----END CERTIFICATE-----"
    }
}

struct SigningDocument: Sendable, Identifiable {
    static let extensions = ["p7b", "mobileprovision", "provisionprofile", "cer", "crt", "pem"]
    static let limit = 16 << 20
    static var types: [UTType] {
        extensions.flatMap { UTType.types(tag: $0, tagClass: .filenameExtension, conformingTo: nil) }
    }
    static func supports(_ name: String) -> Bool {
        extensions.contains((name as NSString).pathExtension.lowercased())
    }
    static let tooLarge = ViewerError("签名文件超过 16 MiB，无法预览")
    static let privateKey = ViewerError("不显示私钥，请选择公开证书或签名描述文件")
    private static let invalid = ViewerError("无法识别证书或签名描述文件，文件可能已损坏")
    private static let signedDataOID = Data([0x06, 9, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 7, 2])

    let id = UUID()
    let name: String
    let kind: String
    let profile: SigningProfile?
    let certificates: [CertificateInfo]
    let skippedKey: Bool

    static func load(_ url: URL) throws -> Self {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw invalid }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard try handle.seekToEnd() <= limit else { throw tooLarge }
        try handle.seek(toOffset: 0)
        return try parse(handle.read(upToCount: limit + 1) ?? Data(), name: url.lastPathComponent)
    }

    static func containsPrivateKey(_ data: Data) -> Bool {
        data.range(of: Data("PRIVATE KEY-----".utf8)) != nil
    }

    static func parse(_ input: Data, name: String) throws -> Self {
        try Task.checkCancellation()
        guard input.count <= limit else { throw tooLarge }
        let hasKey = containsPrivateKey(input)
        var certificates = [CertificateInfo]()
        var hashes = Set<Data>()
        func add(_ cert: SecCertificate) throws {
            try Task.checkCancellation()
            guard hashes.insert(Data(SHA256.hash(data: SecCertificateCopyData(cert) as Data))).inserted else { return }
            guard certificates.count < 256 else { throw ViewerError("证书数量超过 256 张") }
            certificates.append(CertificateInfo(cert))
        }
        var payload: Data?
        var isCMS = false
        func decode(_ data: Data) throws {
            try Task.checkCancellation()
            if let cert = SecCertificateCreateWithData(nil, data as CFData) {
                try add(cert)
                return
            }
            // Only admit CMS SignedData. Never pass encrypted envelopes to a decoder.
            guard data.count > 2, data.first == 0x30 else { throw invalid }
            let length = Int(data[data.startIndex + 1])
            let start = length > 128 ? 2 + (length & 127) : 2
            guard start <= 10, data.dropFirst(start).starts(with: signedDataOID) else { throw invalid }
            var decoder: CMSDecoder?
            guard CMSDecoderCreate(&decoder) == errSecSuccess, let decoder,
                  data.withUnsafeBytes({ CMSDecoderUpdateMessage(decoder, $0.baseAddress!, $0.count) }) == errSecSuccess,
                  CMSDecoderFinalizeMessage(decoder) == errSecSuccess else { throw invalid }
            isCMS = true
            var certs: CFArray?
            if CMSDecoderCopyAllCerts(decoder, &certs) == errSecSuccess, let certs = certs as? [SecCertificate] {
                for cert in certs { try add(cert) }
            }
            var content: CFData?
            if !hasKey, CMSDecoderCopyContent(decoder, &content) == errSecSuccess,
               let body = content as Data?, !body.isEmpty { payload = body }
        }

        if input.first == 0x30 {
            try decode(input)
        } else if let text = String(data: input, encoding: .utf8),
                  text.first(where: { !$0.isWhitespace }) != "{", text.contains("-----BEGIN ") {
            var label: String?
            var body = ""
            for line in text.split(whereSeparator: \.isNewline) {
                try Task.checkCancellation()
                let line = line.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("-----BEGIN ") {
                    label = ["CERTIFICATE", "PKCS7", "CMS"].first { line == "-----BEGIN \($0)-----" }
                    body = ""
                } else if let current = label, line == "-----END \(current)-----" {
                    guard let bytes = Data(base64Encoded: body) else { throw invalid }
                    try decode(bytes)
                    label = nil
                } else if label != nil { body += line }
            }
        } else if !hasKey {
            payload = input
        }
        var profile: SigningProfile?
        if let payload, !containsPrivateKey(payload) {
            profile = try SigningProfile.parse(payload)
            for bytes in profile?.embedded ?? [] {
                if let cert = SecCertificateCreateWithData(nil, bytes as CFData) { try add(cert) }
            }
        }
        guard !certificates.isEmpty || profile != nil else { throw hasKey ? privateKey : invalid }
        try Task.checkCancellation()
        return Self(name: name, kind: profile?.kind ?? (isCMS ? "PKCS#7 证书集合" : "X.509 证书"),
                    profile: profile, certificates: certificates, skippedKey: hasKey)
    }
}

struct SigningProfile: Sendable {
    enum Source: Sendable {
        case json(String, String)
        case plist(PropertyNode, String)
    }
    let kind: String
    let fields: [SigningField]
    let validity: SigningValidity
    let permissions: [SigningField]
    let devices: [String]
    let source: Source?
    let embedded: [Data]
    let capabilities: IOSCapabilities?

    private typealias Object = [String: Any]

    static func parse(_ data: Data) throws -> Self? {
        var fields = [SigningField]()
        var permissions = [SigningField]()
        var embedded = [Data]()
        var capabilities: IOSCapabilities?
        let kind: String
        let validity: SigningValidity
        var devices: [String]
        var source: Source?
        func add(_ key: String, _ value: Any?) {
            if let s = value as? String, !s.isEmpty { fields.append(SigningField(key, s)) }
        }
        func strings(_ value: Any?) -> [String] {
            if let s = value as? String { return [s] }
            return value as? [String] ?? []
        }
        func permissionsIn(_ label: String, _ value: Any?, depth: Int = 0) throws {
            guard depth <= 64 else { throw ViewerError("权限结构过深") }
            if let dict = value as? Object {
                for key in dict.keys.sorted() { try permissionsIn(label + " · " + key, dict[key], depth: depth + 1) }
            } else if let array = value as? [Any] {
                for item in array { try permissionsIn(label, item, depth: depth + 1) }
            } else if let value {
                try Task.checkCancellation()
                guard permissions.count < 50_000 else { throw ViewerError("权限条目过多") }
                let text: String
                if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                    text = number.boolValue ? "true" : "false"
                } else { text = String(describing: value) }
                permissions.append(SigningField(label, text))
            }
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? Object,
           let bundle = json["bundle-info"] as? Object {
            kind = "HarmonyOS Profile"
            add("应用名称", bundle["app-name"])
            add("Bundle ID", bundle["bundle-name"])
            add("App Identifier", bundle["app-identifier"] ?? bundle["app-id"])
            add("开发者", bundle["developer-name"])
            add("Developer ID", bundle["developer-id"])
            add("Team ID", bundle["team-id"])
            add("Profile 名称", json["name"] ?? json["profile-name"])
            add("UUID", json["uuid"])
            add("类型", json["type"])
            add("分发方式", json["app-distribution-type"])
            func date(_ value: Any?) -> Date? {
                guard let value, let n = Double(String(describing: value)), n.isFinite, abs(n) < 1e15 else { return nil }
                return Date(timeIntervalSince1970: abs(n) > 1e11 ? n / 1000 : n)
            }
            let range = json["validity"] as? Object
            validity = SigningValidity(start: date(range?["not-before"]), end: date(range?["not-after"]))
            if let created = date(json["create-time"]) { add("创建时间", created.formatted()) }
            try permissionsIn("Permissions", json["permissions"])
            try permissionsIn("ACL", json["acls"] ?? json["acl"])
            devices = strings((json["debug-info"] as? Object)?["device-ids"])
            for key in ["development-certificate", "distribution-certificate"] {
                for text in strings(bundle[key]) {
                    let base64 = text.components(separatedBy: .newlines).filter { !$0.hasPrefix("-----") }.joined()
                    if let cert = Data(base64Encoded: base64) { embedded.append(cert) }
                }
            }
            #if !QUICK_LOOK
            if let original = String(data: data, encoding: .utf8),
               let pretty = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
                source = .json(original, String(decoding: pretty, as: UTF8.self))
            }
            #endif
        } else if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? Object,
                  plist["Entitlements"] != nil || plist["DeveloperCertificates"] != nil {
            kind = "Apple Profile"
            let entitlements = plist["Entitlements"] as? Object
            capabilities = entitlements.map(IOSCapabilities.init)
            let app = (entitlements?["application-identifier"] ?? entitlements?["com.apple.application-identifier"]) as? String
            let teams = strings(plist["TeamIdentifier"])
            let prefixes = strings(plist["ApplicationIdentifierPrefix"]) + teams
            add("应用名称", plist["AppIDName"])
            if let app, let prefix = prefixes.first(where: { app.hasPrefix($0 + ".") }) {
                add("Bundle ID", String(app.dropFirst(prefix.count + 1)))
            }
            add("App Identifier", app)
            add("开发者", plist["TeamName"])
            add("Team ID", teams.joined(separator: ", "))
            add("Profile 名称", plist["Name"])
            add("UUID", plist["UUID"])
            if let debug = entitlements?["get-task-allow"] as? Bool ?? entitlements?["com.apple.security.get-task-allow"] as? Bool {
                add("类型", debug ? "调试" : "发布")
            }
            add("平台", strings(plist["Platform"]).joined(separator: ", "))
            let created = plist["CreationDate"] as? Date
            if let created { add("创建时间", created.formatted()) }
            validity = SigningValidity(start: created, end: plist["ExpirationDate"] as? Date)
            try permissionsIn("Entitlements", entitlements)
            devices = strings(plist["ProvisionedDevices"])
            if let all = plist["ProvisionsAllDevices"] as? Bool { add("全部设备", all ? "是" : "否") }
            embedded = plist["DeveloperCertificates"] as? [Data] ?? []
            #if !QUICK_LOOK
            let xml = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            source = .plist(PropertyNode("Profile", plist), String(decoding: xml, as: UTF8.self))
            #endif
        } else { return nil }
        fields.append(SigningField("授权设备", "\(devices.count) 台"))
        fields.append(SigningField("权限条目", "\(permissions.count) 项"))
        #if QUICK_LOOK
        devices.removeAll()
        #endif
        return Self(kind: kind, fields: fields, validity: validity, permissions: permissions,
                    devices: devices, source: source, embedded: embedded, capabilities: capabilities)
    }
}
