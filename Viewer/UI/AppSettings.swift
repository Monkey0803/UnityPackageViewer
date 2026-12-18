import ServiceManagement
import SwiftUI

@MainActor
final class AppSettings: ObservableObject {
    @AppStorage("appearance") var appearance = "system"
    @AppStorage("showMenuBar") var showMenuBar = true
    @Published private(set) var loginStatus = SMAppService.mainApp.status

    var scheme: ColorScheme? {
        appearance == "dark" ? .dark : (appearance == "light" ? .light : nil)
    }

    func refresh() {
        loginStatus = SMAppService.mainApp.status
    }

    func setLogin(_ enabled: Bool) {
        defer { refresh() }
        do {
            if enabled {
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "无法更改登录启动设置"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}

struct PreferenceItems: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Picker("外观", selection: $settings.appearance) {
            Text("跟随系统").tag("system")
            Text("浅色").tag("light")
            Text("深色").tag("dark")
        }
        Toggle("在菜单栏中显示", isOn: $settings.showMenuBar)
        Toggle("登录时自动启动", isOn: Binding(
            get: { settings.loginStatus == .enabled || settings.loginStatus == .requiresApproval },
            set: { enabled in settings.setLogin(enabled) }))
        if settings.loginStatus == .requiresApproval {
            Button("前往系统设置批准登录项…") { SMAppService.openSystemSettingsLoginItems() }
        }
    }
}
