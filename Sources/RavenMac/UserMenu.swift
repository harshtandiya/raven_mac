import AppKit
import RavenKit
import SwiftUI

/// Me, at the bottom of the rail: my avatar, which opens my menu.
struct UserMenu: View {
    let session: Session
    /// Only for logging out. Off screen there is none.
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.openWindow) private var openWindow
    @ViewState private var isHovered = false
    @ViewState private var isConfirmingLogOut = false

    var body: some View {
        let isOnline = session.isOnline(session.me.id)
        let name = "\(session.me.fullName), \(isOnline ? "Online" : "Away")"
        Menu {
            UserMenuItems(
                session: session, openSettings: { openWindow(id: SettingsView.windowID) }, openURL: { NSWorkspace.shared.open($0) },
                askLogOut: { isConfirmingLogOut = true })
        } label: {
            AvatarView(
                user: session.me, name: session.me.fullName, size: 32, isOnline: isOnline, ring: .clear, isSquare: true,
                load: session.client.data(at:)
            )
            // Around the avatar, which covers a fill of its own size.
            .background(.quaternary.opacity(isHovered ? 1 : 0), in: .rect(cornerRadius: 7, style: .continuous).inset(by: -4))
            .contentShape(.rect)
            // The avatar is hidden from VoiceOver, and a menu with a hidden label is hidden with it.
            .accessibilityElement()
            .accessibilityLabel(name)
        }
        // A button menu with a plain button draws the label as it is. Other styles turn it into text.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovered = $0 }
        .help(name)
        .logOutConfirmation(isPresented: $isConfirmingLogOut, session: session) { model?.logOut() }
    }
}

/// The menu itself. What leaves the window is passed in.
struct UserMenuItems: View {
    let session: Session
    let openSettings: () -> Void
    let openURL: (URL) -> Void
    let askLogOut: () -> Void
    @AppStorage(Notifier.enabledKey) private var notifies = true
    @AppStorage(LocalSettings.appearanceKey, store: LocalSettings.store) private var appearance = Appearance.automatic

    var body: some View {
        Button { showSettings(.profile) } label: {
            Text(session.me.fullName)
            Text(session.me.id)
        }
        Divider()
        Menu {
            ForEach(Profile.Availability.allCases, id: \.self) { availability in
                Toggle(availability.rawValue, isOn: Binding {
                    session.account.profile.availability == availability
                } set: { _ in
                    session.setAvailability(availability)
                })
            }
            Divider()
            Button("Set Status Message…") { showSettings(.profile) }
        } label: {
            Label("Status", systemImage: "circle.dotted")
            // A menu is as wide as its longest line.
            let status = session.account.profile.status
            if !status.isEmpty { Text(status.count > 40 ? status.prefix(39) + "…" : status) }
        }
        if let year = session.offeredRecapYear {
            Button("Your \(String(year)) Recap", systemImage: "sparkles") { openURL(session.client.recapURL) }
        }
        // Only shown while the menu is open: the app's own Settings command keeps the shortcut.
        Button("Settings…", systemImage: "gearshape") { showSettings(nil) }
            .keyboardShortcut(",")
        // In a menu a picker is a submenu. Applied in the setter: the menu is gone before a change could be seen.
        Picker("Appearance", systemImage: "circle.lefthalf.filled", selection: Binding { appearance } set: {
            appearance = $0
            Appearance.apply()
        }) {
            ForEach(Appearance.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Button(
            notifies ? "Turn Off Notifications" : "Turn On Notifications", systemImage: notifies ? "bell.slash" : "bell",
            action: toggleNotifications)
        Divider()
        Button("Log Out…", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive, action: askLogOut)
    }

    /// Nil opens the window where it was last.
    private func showSettings(_ pane: SettingsPane.Kind?) {
        if let pane { LocalSettings.store.set(pane.rawValue, forKey: LocalSettings.paneKey) }
        openSettings()
    }

    private func toggleNotifications() {
        let isOn = !notifies
        notifies = isOn
        guard isOn else { return }
        session.notifier.requestPermission()
        // Denied in System Settings: that pane says so, and leads there.
        Task { if await !session.notifier.isAllowedBySystem() { showSettings(.notifications) } }
    }
}

extension Session {
    /// From the menu, where no form shows a save that failed.
    func setAvailability(_ availability: Profile.Availability) {
        let field = ProfileField<Profile.Availability>.availability
        guard let saving = account.save(field, availability) else { return }
        Task {
            await saving.value
            if let error = account.errors[field.name] { show(notice: "Couldn't set your status. \(error)") }
        }
    }

    var offeredRecapYear: Int? { siteShowsRecap ? recapYear : nil }

    /// The web app's season, a day wider at each end than the server's, for the time zones between.
    static func isRecapSeason(_ date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Bool {
        let parts = calendar.dateComponents([.month, .day], from: date)
        return parts.month == 12 && parts.day! >= 20 || parts.month == 1 && parts.day! <= 6
    }

    /// Anything but a clear yes, such as from an older Raven, means there is no recap.
    func loadRecap(now: Date = .now) async {
        guard Self.isRecapSeason(now) else { return recapYear = nil }
        let year = try? await client.recapYear()
        guard !isStopped else { return }
        recapYear = year
    }
}
