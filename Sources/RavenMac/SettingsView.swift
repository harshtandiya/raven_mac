import RavenKit
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    @AppStorage(Notifier.enabledKey) private var notificationsEnabled = true
    @ViewState private var isAllowedBySystem = true
    @ViewState private var isConfirmingLogOut = false

    var body: some View {
        Form {
            if let session = model.session {
                Section("Account") {
                    LabeledContent("Name", value: session.me.fullName)
                    LabeledContent("Site", value: session.credentials.siteURL.host() ?? "")
                    if let version = session.site.ravenVersion { LabeledContent("Raven version", value: version) }
                    Button("Log Out…", role: .destructive) { isConfirmingLogOut = true }
                        .confirmationDialog("Log out of Raven?", isPresented: $isConfirmingLogOut) {
                            Button("Log Out", role: .destructive) { model.logOut() }
                        } message: {
                            Text(session.unsentCount > 0
                                ? "Messages that were not sent will be lost. You need your API key and secret to log in again."
                                : "You need your API key and secret to log in again.")
                        }
                }
            } else {
                Section("Account") { Text("Not logged in").foregroundStyle(.secondary) }
            }
            Section {
                Toggle("Notify me about direct messages and mentions", isOn: $notificationsEnabled)
                if notificationsEnabled, !isAllowedBySystem {
                    LabeledContent("Notifications are off for Raven in System Settings.") {
                        Button("Open System Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                        }
                    }
                }
            } header: {
                Text("Notifications")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .task { isAllowedBySystem = await model.notifier.isAllowedBySystem() }
        .onChange(of: notificationsEnabled) { if notificationsEnabled { model.notifier.requestPermission() } }
    }
}
