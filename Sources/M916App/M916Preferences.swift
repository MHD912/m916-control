import AppKit
import ServiceManagement
import SwiftUI

struct M916Preferences: View {
    @Binding var language: M916Language
    @Binding var showStatusMenu: Bool
    @State private var loginItemStatus = SMAppService.mainApp.status
    @State private var loginError: String?

    var body: some View {
        Form {
            Picker(language.text("Language"), selection: $language) {
                ForEach(M916Language.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }

            Toggle(language.text("Show icon in menu bar"), isOn: $showStatusMenu)
            Toggle(language.text("Open at login"), isOn: Binding(
                get: { loginItemStatus == .enabled || loginItemStatus == .requiresApproval },
                set: setOpenAtLogin
            ))
            if loginItemStatus == .requiresApproval {
                Button(language.text("Open Login Items Settings")) {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            if let loginError {
                Text(loginError).foregroundStyle(.secondary)
            }
            if let url = URL(string: "x-apple.systempreferences:com.apple.Mouse-Settings.extension") {
                Link(language.text("Open macOS Mouse Settings"), destination: url)
            }
            if let url = URL(string: "https://www.redragonzone.com") {
                Link(language.text("Redragon Support"), destination: url)
            }
        }
        .formStyle(.grouped)
        .frame(width: 430)
        .padding(16)
        .onAppear { loginItemStatus = SMAppService.mainApp.status }
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        loginItemStatus = SMAppService.mainApp.status
    }
}
