import Foundation

struct SDKReport: Sendable {
    struct Evidence: Sendable {
        let path: String
        let detail: String
        let code: Bool
    }

    struct Match: Sendable {
        let name: String
        let evidence: [Evidence]
        let versions: [String: Set<String>]
        var hasCode: Bool { evidence.contains(where: \.code) }
    }

    private struct Rule: Sendable {
        let name: String
        let frameworks: Set<String>
        let classes: Set<String>
        let packages: [String]
        var bundles: Set<String> = []
        var libraries: Set<String> = []
    }

    // Require complete module names and package boundaries. In particular,
    // com.facebook.react and com.facebook.fresco are not the Facebook SDK.
    private static let rules = [
        Rule(name: "Firebase",
             frameworks: ["Firebase", "FirebaseCore", "FirebaseAnalytics", "FirebaseAuth", "FirebaseMessaging",
                          "FirebaseCrashlytics", "FirebaseFirestore", "FirebaseRemoteConfig", "FirebaseDatabase",
                          "FirebaseStorage", "FirebasePerformance", "FirebaseInstallations", "FirebaseFunctions"],
             classes: ["FIRApp", "FIRAnalytics", "FIRMessaging", "FIRAuth", "FIRCrashlytics", "FIRFirestore"],
             packages: ["com.google.firebase."], libraries: ["libcrashlytics.so", "libcrashlytics-handler.so"]),
        Rule(name: "Facebook",
             frameworks: ["FBSDKCoreKit", "FBSDKCoreKit_Basics", "FBSDKLoginKit", "FBSDKShareKit", "FBAEMKit", "FacebookSDK"],
             classes: ["FBSDKApplicationDelegate", "FBSDKSettings", "FBSDKLoginManager", "FBSDKAppEvents"],
             packages: ["com.facebook.appevents.", "com.facebook.login.", "com.facebook.share.",
                        "com.facebook.internal.", "com.facebook.FacebookSdk", "com.facebook.FacebookActivity",
                        "com.facebook.FacebookContentProvider", "com.facebook.CustomTabActivity",
                        "com.facebook.CustomTabMainActivity", "com.facebook.FacebookInitProvider"],
             bundles: ["FacebookSDKStrings"]),
        Rule(name: "Adjust", frameworks: ["Adjust", "AdjustSdk", "AdjustSDK", "AdjustSigSdk"],
             classes: ["ADJConfig", "ADJEvent", "ADJActivityHandler"], packages: ["com.adjust.sdk."]),
        Rule(name: "AppsFlyer", frameworks: ["AppsFlyerLib", "AppsFlyerLibStrict", "AppsFlyerFramework"],
             classes: ["AppsFlyerLib", "AppsFlyerTracker"], packages: ["com.appsflyer."]),
        Rule(name: "Google Mobile Ads", frameworks: ["GoogleMobileAds"],
             classes: ["GADMobileAds", "GADBannerView"], packages: ["com.google.android.gms.ads."]),
        Rule(name: "Sentry", frameworks: ["Sentry", "SentrySwiftUI", "SentryPrivate"],
             classes: ["SentrySDK", "SentryClient"], packages: ["io.sentry."], libraries: ["libsentry.so"]),
        Rule(name: "Unity Ads", frameworks: ["UnityAds"], classes: ["UnityAds", "UADSBannerView"],
             packages: ["com.unity3d.ads."]),
        Rule(name: "OkHttp", frameworks: [], classes: [], packages: ["okhttp3."]),
        Rule(name: "Retrofit", frameworks: [], classes: [], packages: ["retrofit2."]),
        Rule(name: "Google Sign-In", frameworks: ["GoogleSignIn"], classes: ["GIDSignIn"],
             packages: ["com.google.android.gms.auth.api.signin."])
    ]

    private static let objc = Dictionary(uniqueKeysWithValues: rules.flatMap { rule in
        rule.classes.map { ($0, rule.name) }
    })
    private var hits = [String: [Evidence]]()
    // Module versions must outlive the display limit on representative evidence.
    private var versions = [String: [String: Set<String>]]()
    private(set) var incomplete = false

    var matches: [Match] {
        hits.keys.sorted().map { name in
            Match(name: name, evidence: hits[name, default: []].sorted {
                if $0.code != $1.code { return $0.code }
                return ($0.path, $0.detail) < ($1.path, $1.detail)
            }, versions: versions[name, default: [:]])
        }
    }

    private mutating func recordModule(_ sdk: String, module: String, path: String, version: String?, code: Bool) {
        var detail = module
        if let value = version?.trimmingCharacters(in: .whitespacesAndNewlines),
           (1...64).contains(value.utf8.count), value.contains(where: \.isNumber),
           value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-+_".contains($0)) }) {
            versions[sdk, default: [:]][module, default: []].insert(value)
            detail += " · " + value
        }
        record(sdk, path, detail, code: code)
    }

    private mutating func record(_ name: String, _ path: String, _ detail: String, code: Bool = false) {
        guard hits[name]?.contains(where: { $0.path == path && $0.detail == detail }) != true else { return }
        if (hits[name]?.count ?? 0) >= 16 {
            if code, let i = hits[name]?.firstIndex(where: { !$0.code }) { hits[name]?.remove(at: i) }
            else { return }
        }
        hits[name, default: []].append(Evidence(path: path, detail: detail, code: code))
    }

    static func apple(_ archive: Archive, files: [String: Slice], prefix: String, info: [String: Any]) throws -> Self {
        var report = Self()
        if info["FacebookAppID"] != nil { report.record("Facebook", prefix + "Info.plist", "FacebookAppID") }
        if info["GADApplicationIdentifier"] != nil {
            report.record("Google Mobile Ads", prefix + "Info.plist", "GADApplicationIdentifier")
        }
        let executable = info["CFBundleExecutable"] as? String
        var budget = 16 << 20
        var remaining = 128
        var bundles = Set<String>()
        for entry in archive.entries {
            try Task.checkCancellation()
            guard let asset = entry.asset, entry.path.hasPrefix(prefix) else { continue }
            let path = entry.path
            let relative = String(path.dropFirst(prefix.count))
            if relative == "GoogleService-Info.plist" {
                report.record("Firebase", path, "GoogleService-Info.plist")
            }
            let parts = relative.split(separator: "/")
            if let bundle = parts.first(where: { $0.hasSuffix(".bundle") }), bundles.insert(String(bundle)).inserted {
                let stem = String(bundle.dropLast(7))
                for rule in rules where rule.bundles.contains(stem) ||
                    rule.frameworks.contains(where: { stem == $0 + "_Privacy" || stem == $0 + "_PrivacyInfo" }) {
                    report.record(rule.name, path, String(bundle))
                }
            }
            let framework = parts.count >= 2 ? parts[parts.count - 2] : ""
            let frameworkName = framework.hasSuffix(".framework") ? String(framework.dropLast(10)) : ""
            let binary = !frameworkName.isEmpty && entry.name == frameworkName
            let metadataOnly = !frameworkName.isEmpty && parts.last == "Info.plist" &&
                files[String(path.dropLast("Info.plist".count)) + frameworkName] == nil
            guard relative == executable || binary || metadataOnly else { continue }
            guard remaining > 0 else { report.incomplete = true; continue }
            remaining -= 1
            if (binary || metadataOnly), let rule = rules.first(where: { $0.frameworks.contains(frameworkName) }) {
                let plist = metadataOnly ? path : String(path.dropLast(entry.name.count)) + "Info.plist"
                var version: String?
                if let slice = files[plist], slice.size <= 128 << 10,
                   let metadata = try? PropertyListSerialization.propertyList(from: archive.read(slice), format: nil) as? [String: Any] {
                    version = metadata["CFBundleShortVersionString"] as? String
                }
                report.recordModule(rule.name, module: String(framework), path: path, version: version,
                                    code: binary && archive.binaryImage(asset).recognized)
            }
            if metadataOnly { continue }
            guard budget > 0 else { report.incomplete = true; continue }
            var seen = Set<String>()
            do {
                try archive.binaryImage(asset).visitClassNames(budget: &budget) { symbol in
                    if let sdk = objc[symbol], seen.insert(sdk).inserted {
                        report.record(sdk, path, "Objective-C · " + symbol, code: true)
                    }
                }
            } catch {
                try Task.checkCancellation()
                report.incomplete = true
            }
        }
        return report
    }

    // DEX uses slashes. Convert the small rule set once, instead of copying
    // every class name to dot notation while scanning large applications.
    private static let androidRules = Dictionary(grouping: rules.flatMap { rule in
        rule.packages.map { package in
            (name: rule.name, path: package.replacingOccurrences(of: ".", with: "/"), prefix: package.hasSuffix("."))
        }
    }, by: { $0.path.utf8.first })

    private static func androidSDK(_ descriptor: String) -> String? {
        androidRules[descriptor.utf8.first]?.first {
            $0.prefix ? descriptor.hasPrefix($0.path) : descriptor == $0.path
        }?.name
    }

    // AAR metadata can survive packaging even if class names are obfuscated.
    // Require matching path and declared coordinates, not just a filename.
    private static func artifactSDK(group: String, artifact: String) -> String? {
        switch (group, artifact) {
        case ("com.adjust.sdk", "adjust-android"): return "Adjust"
        case ("com.appsflyer", "af-android-sdk"): return "AppsFlyer"
        case ("com.facebook.android", _) where artifact.hasPrefix("facebook-"): return "Facebook"
        case ("com.google.firebase", _) where artifact.hasPrefix("firebase-"): return "Firebase"
        case ("com.google.android.gms", _) where artifact.hasPrefix("play-services-ads"): return "Google Mobile Ads"
        case ("com.squareup.okhttp3", "okhttp"): return "OkHttp"
        case ("com.squareup.retrofit2", "retrofit"): return "Retrofit"
        case ("io.sentry", "sentry-android"), ("io.sentry", "sentry"): return "Sentry"
        case ("com.unity3d.ads", "unity-ads"): return "Unity Ads"
        default: return nil
        }
    }

    private mutating func metadata(_ archive: Archive, path: String, parts: ArraySlice<Substring>, slice: Slice) {
        guard let file = parts.last, slice.size <= 4096,
              let text = String(data: archive.read(slice), encoding: .utf8) else { return }
        var properties = [String: String]()
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            properties[pair[0].trimmingCharacters(in: .whitespaces)] = pair[1].trimmingCharacters(in: .whitespaces)
        }
        if parts.count == 1, let client = properties["client"], file == client + ".properties" {
            let sdk: String
            if client.hasPrefix("firebase-") { sdk = "Firebase" }
            else if client.hasPrefix("play-services-ads") { sdk = "Google Mobile Ads" }
            else { return }
            recordModule(sdk, module: client, path: path, version: properties["version"], code: false)
        } else if parts.count == 5, file == "pom.properties", let group = properties["groupId"],
                  let artifact = properties["artifactId"],
                  parts.elementsEqual(["META-INF", "maven", Substring(group), Substring(artifact), "pom.properties"]),
                  let sdk = Self.artifactSDK(group: group, artifact: artifact) {
            recordModule(sdk, module: artifact, path: path, version: properties["version"], code: false)
        }
    }

    static func android(_ archive: Archive, components: [AndroidComponent]) throws -> Self {
        var report = Self()
        for component in components where component.kind != .alias {
            try Task.checkCancellation()
            let name = component.name
            if let sdk = androidSDK(name.replacingOccurrences(of: ".", with: "/")) {
                let path = (component.module.map { $0 + "/manifest/" } ?? "") + "AndroidManifest.xml"
                report.record(sdk, path, "Manifest · " + name)
            }
        }
        var budget = 300_000
        var remaining = 96
        var metadataBudget = 512
        let bundle = archive.format == .aab
        for entry in archive.entries {
            try Task.checkCancellation()
            guard let slice = entry.asset else { continue }
            let parts = entry.path.split(separator: "/")
            guard let file = parts.last else { continue }
            if file.hasSuffix(".properties"), !bundle || (parts.count >= 3 && parts[1] == "root") {
                let relative = parts.dropFirst(bundle ? 2 : 0)
                if file == "pom.properties" || (relative.count == 1 &&
                    (file.hasPrefix("firebase-") || file.hasPrefix("play-services-ads"))) {
                    guard metadataBudget > 0 else { report.incomplete = true; continue }
                    metadataBudget -= 1
                    report.metadata(archive, path: entry.path, parts: relative, slice: slice)
                }
            }
            if file.hasSuffix(".so"), parts.count == (bundle ? 4 : 3), parts[parts.count - 3] == "lib",
               let rule = rules.first(where: { $0.libraries.contains(String(file)) }) {
                report.record(rule.name, entry.path, String(file), code: archive.binaryImage(slice).recognized)
            }
            guard (bundle ? parts.count == 3 && parts[1] == "dex" : parts.count == 1),
                  file.hasPrefix("classes"), file.hasSuffix(".dex"),
                  file.dropFirst(7).dropLast(4).allSatisfy({ $0.isNumber }) else { continue }
            guard remaining > 0, budget > 0 else { report.incomplete = true; continue }
            remaining -= 1
            var seen = Set<String>()
            do {
                try archive.binaryImage(slice).visitDexClasses(budget: &budget) { descriptor in
                    if let sdk = androidSDK(descriptor), seen.insert(sdk).inserted {
                        let name = descriptor.replacingOccurrences(of: "/", with: ".")
                        report.record(sdk, entry.path, "DEX · " + name, code: true)
                    }
                }
            } catch {
                try Task.checkCancellation()
                report.incomplete = true
            }
        }
        return report
    }
}
