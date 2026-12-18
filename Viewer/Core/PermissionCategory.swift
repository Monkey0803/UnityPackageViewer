import Foundation

enum PermissionCategory: String, CaseIterable, Encodable, Sendable {
    case camera = "相机"
    case location = "定位"
    case storage = "存储与媒体"
    case network = "网络"
    case audio = "麦克风与语音"
    case nearby = "蓝牙与附近设备"
    case contacts = "通讯录与账户"
    case calendar = "日历与提醒"
    case phone = "电话与短信"
    case notifications = "通知"
    case health = "健康与运动"
    case privacy = "身份与跟踪"
    case system = "系统与后台"
    case other = "其他"

    // Match identifiers, never the localized usage text or arbitrary vendor suffixes.
    static func classify(_ declaration: String) -> Self {
        var key = declaration
        for prefix in ["代码签名 · ", "描述文件 · "] where key.hasPrefix(prefix) {
            key = String(key.dropFirst(prefix.count))
            break
        }
        if key.hasPrefix("android.permission.") {
            switch key.dropFirst("android.permission.".count) {
            case "CAMERA", "FOREGROUND_SERVICE_CAMERA": return .camera
            case "ACCESS_COARSE_LOCATION", "ACCESS_FINE_LOCATION", "ACCESS_BACKGROUND_LOCATION",
                 "FOREGROUND_SERVICE_LOCATION", "ACCESS_LOCATION_EXTRA_COMMANDS": return .location
            case "READ_EXTERNAL_STORAGE", "WRITE_EXTERNAL_STORAGE", "MANAGE_EXTERNAL_STORAGE",
                 "READ_MEDIA_IMAGES", "READ_MEDIA_VIDEO", "READ_MEDIA_AUDIO", "READ_MEDIA_VISUAL_USER_SELECTED",
                 "ACCESS_MEDIA_LOCATION", "MANAGE_MEDIA", "WRITE_MEDIA_STORAGE": return .storage
            case "INTERNET", "ACCESS_NETWORK_STATE", "CHANGE_NETWORK_STATE", "ACCESS_WIFI_STATE",
                 "CHANGE_WIFI_STATE", "CHANGE_WIFI_MULTICAST_STATE": return .network
            case "RECORD_AUDIO", "MODIFY_AUDIO_SETTINGS", "FOREGROUND_SERVICE_MICROPHONE": return .audio
            case "BLUETOOTH", "BLUETOOTH_ADMIN", "BLUETOOTH_SCAN", "BLUETOOTH_CONNECT", "BLUETOOTH_ADVERTISE",
                 "NEARBY_WIFI_DEVICES", "NFC", "UWB_RANGING": return .nearby
            case "GET_ACCOUNTS", "READ_CONTACTS", "WRITE_CONTACTS", "READ_PROFILE": return .contacts
            case "READ_CALENDAR", "WRITE_CALENDAR": return .calendar
            case "READ_PHONE_STATE", "READ_PHONE_NUMBERS", "CALL_PHONE", "ANSWER_PHONE_CALLS", "READ_CALL_LOG",
                 "WRITE_CALL_LOG", "READ_SMS", "SEND_SMS", "RECEIVE_SMS", "RECEIVE_MMS", "RECEIVE_WAP_PUSH": return .phone
            case "POST_NOTIFICATIONS", "ACCESS_NOTIFICATION_POLICY": return .notifications
            case "BODY_SENSORS", "BODY_SENSORS_BACKGROUND", "ACTIVITY_RECOGNITION", "HIGH_SAMPLING_RATE_SENSORS": return .health
            case "USE_BIOMETRIC", "USE_FINGERPRINT": return .privacy
            case "WAKE_LOCK", "VIBRATE", "RECEIVE_BOOT_COMPLETED", "REQUEST_INSTALL_PACKAGES", "SYSTEM_ALERT_WINDOW",
                 "SCHEDULE_EXACT_ALARM", "USE_EXACT_ALARM", "REQUEST_IGNORE_BATTERY_OPTIMIZATIONS",
                 "FOREGROUND_SERVICE", "QUERY_ALL_PACKAGES": return .system
            default: return .other
            }
        }
        switch key {
        case "NSCameraUsageDescription", "NSMainCameraUsageDescription": return .camera
        case "NSLocationWhenInUseUsageDescription", "NSLocationAlwaysUsageDescription",
             "NSLocationAlwaysAndWhenInUseUsageDescription", "NSLocationUsageDescription": return .location
        case "NSPhotoLibraryUsageDescription", "NSPhotoLibraryAddUsageDescription", "NSAppleMusicUsageDescription",
             "NSDocumentsFolderUsageDescription", "NSDownloadsFolderUsageDescription", "NSDesktopFolderUsageDescription",
             "NSRemovableVolumesUsageDescription", "NSNetworkVolumesUsageDescription", "NSFileProviderDomainUsageDescription",
             "com.apple.security.application-groups", "com.apple.developer.icloud-container-identifiers": return .storage
        case "NSLocalNetworkUsageDescription", "com.apple.developer.associated-domains",
             "com.apple.developer.networking.wifi-info", "com.apple.developer.networking.networkextension",
             "com.apple.security.network.client", "com.apple.security.network.server": return .network
        case "NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription": return .audio
        case "NSBluetoothAlwaysUsageDescription", "NSBluetoothPeripheralUsageDescription",
             "NSNearbyInteractionUsageDescription", "NFCReaderUsageDescription": return .nearby
        case "NSContactsUsageDescription": return .contacts
        case "NSCalendarsUsageDescription", "NSCalendarsFullAccessUsageDescription", "NSCalendarsWriteOnlyAccessUsageDescription",
             "NSRemindersUsageDescription", "NSRemindersFullAccessUsageDescription": return .calendar
        case "aps-environment", "com.apple.developer.aps-environment", "com.google.android.c2dm.permission.RECEIVE": return .notifications
        case "NSMotionUsageDescription", "NSHealthShareUsageDescription", "NSHealthUpdateUsageDescription",
             "NSHealthClinicalHealthRecordsShareUsageDescription", "com.apple.developer.healthkit": return .health
        case "NSFaceIDUsageDescription", "NSUserTrackingUsageDescription", "com.google.android.gms.permission.AD_ID",
             "com.apple.developer.applesignin", "keychain-access-groups": return .privacy
        case "application-identifier", "com.apple.application-identifier", "com.apple.developer.team-identifier",
             "get-task-allow", "com.apple.security.app-sandbox": return .system
        default: return .other
        }
    }
}

struct PermissionGroup: Encodable, Sendable {
    let category: PermissionCategory
    let items: [String]

    static func groups(permissions: [String], descriptions: [String: String]) -> [Self] {
        var values = [PermissionCategory: [String]]()
        for key in descriptions.keys.sorted() {
            values[.classify(key), default: []].append(key + " · " + descriptions[key, default: ""])
        }
        for key in permissions { values[.classify(key), default: []].append(key) }
        return PermissionCategory.allCases.compactMap { category in
            values[category].map { Self(category: category, items: $0) }
        }
    }
}
