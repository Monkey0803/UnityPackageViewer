import Foundation
import CoreGraphics

struct PackageOverview: Sendable {
    var icon: CGImage?
    private(set) var sdks: SDKReport?
    private(set) var ios: IOSConfiguration?
    var name: String?
    var identifier: String?
    var version: String?
    var minimumSDK: String?
    var targetSDK: String?
    var minimumOS: String?
    var architectures = [String]()
    var signatures = [SigningField]()
    var chainFingerprints = [String]()
    var usageDescriptions = [String: String]()
    var permissionNames = [String]()
    private(set) var components = [AndroidComponent]()
    var launchers: [AndroidComponent] { components.filter(\.isLauncher) }
    private(set) var permissionGroups = [PermissionGroup]()
    var permissions: [String] { permissionGroups.flatMap(\.items) }
    var manifestNotice: String?
    private(set) var missingMainManifest = false
    var sources = [String]()
    let distribution: [SizeRow]

    init(_ archive: Archive, summarizeDistribution: Bool = true, includeIcon: Bool = false, includeSDKs: Bool = false) throws {
        let rows = try SizeReport.build(.types, archive: archive).rows
        let rest = rows.dropFirst(5)
        distribution = summarizeDistribution && rest.count > 1 ? Array(rows.prefix(5)) + [
            SizeRow(id: "其他", bytes: rest.reduce(0) { $0 + $1.bytes }, count: rest.reduce(0) { $0 + $1.count })
        ] : rows
        defer {
            permissionGroups = PermissionGroup.groups(permissions: permissionNames, descriptions: usageDescriptions)
        }
        let index = Index(archive, includeIcon: includeIcon)
        let files = index.files
        let android = [.apk, .aab, .jar, .aar].contains(archive.format)
        let manifests = ["AndroidManifest.xml", Self.baseManifest]
        let packages = ["package/package.json", "package.json", "PackageInfo", "Distribution"]
        if archive.format == .aab {
            try readBundle(index)
        } else if let path = manifests.first(where: { files[$0] != nil }), android || archive.format == .zip {
            readAndroid(path, index)
        } else if !android, let apple = index.application {
            try readApple(apple, index, includeSDKs: includeSDKs)
            return
        } else if archive.format == .apk || archive.format == .ipa {
            missingMainManifest = true
            manifestNotice = "未找到主清单，应用信息和权限可能不完整。"
        } else if let path = packages.first(where: { files[$0] != nil }) {
            sources.append(path)
            if path.hasSuffix(".json"), let bytes = index.data(path),
               let info = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] {
                identifier = info["name"] as? String
                name = info["displayName"] as? String ?? identifier
                version = info["version"] as? String
            }
        }
        try Task.checkCancellation()
        var abis = Set<String>()
        for path in files.keys where path.hasSuffix(".so") {
            let parts = path.split(separator: "/")
            guard parts.count >= 3, ["lib", "jni", "Android"].contains(parts[parts.count - 3]) else { continue }
            if archive.format == .aab && (parts.count != 4 || parts[1] != "lib") { continue }
            abis.insert(String(parts[parts.count - 2]))
        }
        architectures = abis.sorted()
        if android { readSignatures(index) }
        if includeSDKs, archive.format == .apk || archive.format == .aab {
            sdks = try SDKReport.android(archive, components: components)
        }
    }

    private struct Index {
        let archive: Archive
        let files: [String: Slice]

        let icons: AppIconReader?

        init(_ archive: Archive, includeIcon: Bool) {
            self.archive = archive
            files = archive.entries.reduce(into: [:]) { files, entry in
                if let slice = entry.asset { files[entry.path] = slice }
            }
            icons = includeIcon ? AppIconReader(archive: archive, files: files) : nil
        }

        var application: Resource? {
            archive.entries.first { entry in
                !entry.folder && entry.path.hasPrefix("Payload/") && entry.path.hasSuffix(".app/Info.plist") &&
                    entry.path.split(separator: "/").count == 3
            } ?? archive.entries.lazy.filter { !$0.folder && $0.path.hasSuffix(".app/Contents/Info.plist") }
                .min { $0.path.split(separator: "/").count < $1.path.split(separator: "/").count }
        }

        func data(_ path: String, limit: Int = 8 << 20) -> Data? {
            guard let slice = files[path], slice.size <= limit else { return nil }
            return archive.read(slice)
        }
    }

    private mutating func readApple(_ apple: Resource, _ index: Index, includeSDKs: Bool) throws {
        sources.append(apple.path)
        let prefix = String(apple.path.dropLast(apple.name.count))
        if let bytes = index.data(apple.path),
           let info = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any] {
            if prefix.hasPrefix("Payload/") && prefix.hasSuffix(".app/") { ios = IOSConfiguration(info: info) }
            if includeSDKs, ios != nil {
                sdks = try SDKReport.apple(index.archive, files: index.files, prefix: prefix, info: info)
            }
            icon = index.icons?.apple(info, prefix: prefix)
            name = (info["CFBundleDisplayName"] ?? info["CFBundleName"]) as? String
            identifier = info["CFBundleIdentifier"] as? String
            version = Self.version(info["CFBundleShortVersionString"] as? String, info["CFBundleVersion"] as? String)
            minimumOS = (info["MinimumOSVersion"] ?? info["LSMinimumSystemVersion"]) as? String
            for key in info.keys where key.hasPrefix("NS") && key.hasSuffix("UsageDescription") {
                usageDescriptions[key] = info[key] as? String
            }
            if let executable = info["CFBundleExecutable"] as? String,
               let path = [prefix + executable, prefix + "MacOS/" + executable].first(where: { index.files[$0] != nil }),
               let slice = index.files[path] {
                sources.append(path)
                let image = index.archive.binaryImage(slice)
                architectures = (try? image.architectures()) ?? []
                if let signature = try? image.codeSignature() {
                    let label = architectures.count > 1 ? "主程序（首架构）" : "主程序"
                    signatures.append(SigningField(label, "内嵌代码签名"))
                    for cert in signature.certificates.prefix(4) {
                        signatures.append(SigningField("签名链证书", cert.name))
                        chainFingerprints.append(cert.sha256)
                    }
                    ios?.signed = signature.capabilities
                    permissionNames += signature.entitlements.map { "代码签名 · " + $0 }
                }
            }
        } else {
            missingMainManifest = true
            manifestNotice = "未能读取 Info.plist，应用信息和权限可能不完整。"
        }
        if index.files[prefix + "_CodeSignature/CodeResources"] != nil {
            signatures.append(SigningField("资源签名", "CodeResources"))
        }
        for file in ["embedded.mobileprovision", "embedded.provisionprofile"] {
            let path = prefix + file
            guard let bytes = index.data(path, limit: SigningDocument.limit) else { continue }
            sources.append(path)
            if let profile = try? SigningDocument.parse(bytes, name: file).profile {
                if file == "embedded.mobileprovision" { ios?.profile = profile.capabilities }
                signatures += profile.fields.filter { ["开发者", "Team ID", "Profile 名称", "类型"].contains($0.label) }
                if let end = profile.validity.end { signatures.append(SigningField("描述文件到期", end.formatted())) }
                let keys = Set(profile.permissions.map { $0.label.replacingOccurrences(of: "Entitlements · ", with: "") })
                permissionNames += keys.sorted().map { "描述文件 · " + $0 }
            } else { signatures.append(SigningField("描述文件", "未能解析")) }
        }
    }

    private static let baseManifest = "base/manifest/AndroidManifest.xml"

    private mutating func readBundle(_ index: Index) throws {
        let main = index.files[Self.baseManifest] != nil ? Self.baseManifest : "AndroidManifest.xml"
        readAndroid(main, index)
        var declared = Set(permissionNames)
        var budget = 32 << 20
        var incomplete = false
        for entry in index.archive.entries where entry.path != main &&
            entry.path.hasSuffix("/manifest/AndroidManifest.xml") && entry.path.split(separator: "/").count == 3 {
            try Task.checkCancellation()
            guard let slice = entry.asset else { continue }
            guard slice.size <= budget, sources.count < 128 else { incomplete = true; break }
            budget -= slice.size
            sources.append(entry.path)
            guard let bytes = index.data(entry.path), let module = try? Manifest(data: bytes).summary() else {
                incomplete = true
                continue
            }
            declared.formUnion(module.permissions)
            appendComponents(module, path: entry.path)
        }
        permissionNames = declared.sorted()
        if incomplete && manifestNotice == nil { manifestNotice = "部分模块清单未能读取，权限和组件列表可能不完整。" }
    }

    private mutating func appendComponents(_ manifest: Manifest.Summary, path: String) {
        let module = path.hasSuffix("/manifest/AndroidManifest.xml") ? path.split(separator: "/").first.map(String.init) : nil
        for var component in manifest.components {
            component.module = module
            if component.package == nil { component.package = identifier }
            components.append(component)
        }
    }

    private mutating func readAndroid(_ path: String, _ index: Index) {
        if index.files[path] != nil { sources.append(path) }
        guard let bytes = index.data(path), let manifest = try? Manifest(data: bytes).summary() else {
            missingMainManifest = true
            manifestNotice = "未能读取主清单，应用信息和权限可能不完整。"
            return
        }
        let fields = manifest.fields
        identifier = fields["package"]
        appendComponents(manifest, path: path)
        minimumSDK = fields["minSdkVersion"]
        targetSDK = fields["targetSdkVersion"]
        permissionNames = manifest.permissions.sorted()
        let bundle = path == Self.baseManifest || index.archive.format == .aab
        let tablePath = bundle ? "base/resources.pb" : "resources.arsc"
        let icons = index.icons == nil ? [] : [fields["icon"], fields["roundIcon"]].compactMap { $0 }
        let table = ([fields["label"], fields["versionName"]] + icons).contains { $0?.hasPrefix("@") == true }
            ? index.data(tablePath, limit: 64 << 20).map { Manifest(data: $0) } : nil
        func resolve(_ raw: String?) -> String? {
            guard let raw, !raw.isEmpty else { return nil }
            guard raw.hasPrefix("@") else { return raw }
            if bundle { return try? table?.bundleString(raw) }
            guard raw.hasPrefix("@0x"), let id = Int(raw.dropFirst(3), radix: 16) else { return nil }
            return try? table?.resourceString(id)
        }
        icon = index.icons?.android(icons, table: table, bundle: bundle)
        name = resolve(fields["label"])
        version = Self.version(resolve(fields["versionName"]), fields["versionCode"])
    }

    private mutating func readSignatures(_ index: Index) {
        var seen = Set<String>()
        func addCertificate(_ cert: CertificateInfo?) {
            guard let cert, seen.insert(cert.sha256).inserted else { return }
            signatures.append(SigningField("证书", cert.name))
            signatures.append(SigningField("SHA-256", cert.sha256))
            if let end = cert.validity.end { signatures.append(SigningField("证书到期", end.formatted())) }
        }
        if !index.archive.apkSignatures.isEmpty {
            let schemes = Set(index.archive.apkSignatures.map(\.scheme)).sorted()
            signatures.append(SigningField("APK 签名块", schemes.joined(separator: "、")))
            for signer in index.archive.apkSignatures { addCertificate(signer.certificate) }
        }
        for path in index.files.keys.filter({ path in
            path.hasPrefix("META-INF/") && ["RSA", "DSA", "EC"].contains((path as NSString).pathExtension.uppercased())
        }).sorted().prefix(4) {
            sources.append(path)
            signatures.append(SigningField("JAR 签名", path))
            if let bytes = index.data(path, limit: SigningDocument.limit),
               let doc = try? SigningDocument.parse(bytes, name: "signature.p7b") {
                for cert in doc.certificates.prefix(4) { addCertificate(cert) }
            }
        }
    }

    private static func version(_ name: String?, _ build: String?) -> String? {
        guard let name, let build, name != build else { return name ?? build }
        return "\(name) (\(build))"
    }
}
