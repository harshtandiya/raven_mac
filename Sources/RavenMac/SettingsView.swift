import RavenKit
import SwiftUI
import UniformTypeIdentifiers

/// The Settings window (⌘,): the panes in a sidebar, as in System Settings. What lives on the site is the same in
/// Raven on the web.
struct SettingsView: View {
    static let windowID = "settings"

    let model: AppModel
    @AppStorage(LocalSettings.paneKey, store: LocalSettings.store) private var pane = SettingsPane.Kind.profile
    @Environment(\.appearsActive) private var appearsActive
    @ViewState private var query = ""
    @FocusState private var isSearching: Bool

    var body: some View {
        let navigation = model.settingsNavigation
        let found = SettingsPane.Kind.found(query, isLoggedIn: model.session != nil)
        NavigationSplitView(columnVisibility: .constant(.all)) {
            SettingsSidebar(pane: $pane, query: query, found: found)
                .searchable(text: $query, placement: .sidebar, prompt: "Search")
                .searchFocused($isSearching)
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(200)
        } detail: {
            SettingsPane(kind: pane, model: model, session: model.session)
                .background(NeverFolds())
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        // Their keys are the menu bar's: Go, Back and Forward.
                        ControlGroup {
                            Button("Back", systemImage: "chevron.backward", action: navigation.goBack)
                                .disabled(navigation.back.isEmpty)
                                .help("Back")
                            Button("Forward", systemImage: "chevron.forward", action: navigation.goForward)
                                .disabled(navigation.forward.isEmpty)
                                .help("Forward")
                        }
                        .controlGroupStyle(.navigation)
                    }
                    ToolbarItem(placement: .principal) { Text(pane.title).font(.headline) }
                        .sharedBackgroundVisibility(.hidden)
                }
        }
        // Out here and not beside `searchable`: from there Return never arrives.
        .onSubmit(of: .search) {
            if !query.isEmpty, let first = found.first { pane = first.kind }
        }
        .onChange(of: navigation.findRequests) { isSearching = true }
        .navigationTitle(pane.title)
        .toolbar(removing: .title)
        .frame(minWidth: 700, minHeight: 460)
        .windowFullScreenBehavior(.disabled)
        .background(WindowReader { model.settingsWindow = $0 })
        // When the window opens or comes back: the web may have changed something meanwhile.
        .task(id: model.session.map(ObjectIdentifier.init)) { await model.session?.account.load() }
        .onChange(of: appearsActive) {
            if appearsActive { Task { await model.session?.account.load() } }
        }
        .onChange(of: appearsActive, initial: true) { navigation.isInFront = appearsActive }
        .onAppear { navigation.visit(pane) }
        .onChange(of: pane) { navigation.visit(pane) }
        .onDisappear { navigation.reset() }
    }
}

/// Says which window this is.
private struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    final class Probe: NSView {
        var found: (NSWindow) -> Void = { _ in }
        override func viewDidMoveToWindow() {
            if let window { found(window) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.found = found
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {}
}

/// The content of one pane.
struct SettingsPane: View {
    let kind: Kind
    let model: AppModel
    let session: Session?
    @ViewState private var width: CGFloat = 0

    var body: some View {
        Form {
            if let account = session?.account, let error = account.loadError, kind != .notifications {
                Section {
                    LabeledContent {
                        Button("Try Again") { Task { await account.load() } }
                    } label: {
                        Label(error, systemImage: "exclamationmark.triangle")
                    }
                }
            }
            switch kind {
            case .profile:
                if let session { ProfileSettings(session: session) } else { loggedOut }
            case .general: GeneralSettings(account: session?.account, loginItem: model.loginItem)
            case .appearance: AppearanceSettings(account: session?.account)
            case .channels:
                if let account = session?.account { ChannelSettings(account: account) } else { loggedOut }
            case .notifications: NotificationSettings(notifier: model.notifier)
            case .account:
                if let session { AccountSettings(model: model, session: session) } else { loggedOut }
            }
        }
        .formStyle(.grouped)
        // Each pane starts at its top, and the text fields of the one before save as they go. The width stays.
        .id(kind)
        // In a wide window the sections stay at a width that reads well, and all of it still scrolls.
        .contentMargins(.horizontal, max(0, (width - 680) / 2), for: .scrollContent)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var loggedOut: some View {
        Section { Text("Log in to see these settings.").foregroundStyle(.secondary) }
    }
}

/// The label of a control: its name, what it means, and why its last save failed.
@ViewBuilder private func settingLabel(_ title: String, _ detail: String? = nil, error: String? = nil) -> some View {
    Text(title)
    if let detail { Text(detail) }
    if let error { Text(error).foregroundStyle(.red) }
}

extension AccountStore {
    /// Saves as soon as the control changes.
    fileprivate func binding<Value>(_ field: ProfileField<Value>) -> Binding<Value> {
        Binding { self.profile[keyPath: field.path] } set: { self.save(field, $0) }
    }

    fileprivate func toggle(_ field: ProfileField<Bool>, _ title: String, _ detail: String? = nil) -> some View {
        Toggle(isOn: binding(field)) { settingLabel(title, detail, error: errors[field.name]) }
    }
}

// MARK: - Profile

private struct ProfileSettings: View {
    let session: Session
    @ViewState private var isChoosingPhoto = false

    private var account: AccountStore { session.account }

    var body: some View {
        Section {
            HStack(spacing: 14) {
                AvatarView(user: session.me, name: session.me.fullName, size: 64) { try await session.client.data(at: $0) }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Button("Change Photo…") { isChoosingPhoto = true }
                        if account.profile.imagePath != nil { Button("Remove Photo") { account.removePhoto() } }
                        if account.isSavingPhoto { ProgressView().controlSize(.small) }
                    }
                    .disabled(account.isSavingPhoto)
                    Text("Everyone on the site can see your photo.").font(.callout).foregroundStyle(.secondary)
                    if let error = account.errors[AccountStore.photoKey] {
                        Text(error).font(.callout).foregroundStyle(.red)
                    }
                }
            }
            .fileImporter(isPresented: $isChoosingPhoto, allowedContentTypes: [.image]) { result in
                switch result {
                case .success(let file): account.setPhoto(from: file)
                case .failure(let error): account.report(photoError: error)
                }
            }
        }
        Section {
            field("Full name", .fullName)
            field("Phone", .phone, prompt: "Shown on your profile")
        }
        Section {
            Picker(selection: account.binding(.availability)) {
                ForEach(Profile.Availability.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            } label: {
                settingLabel("Availability", error: account.errors[ProfileField<Profile.Availability>.availability.name])
            }
            CommitField(
                title: "Status", prompt: "What are you up to?", value: session.shownStatus,
                error: account.errors[ProfileField<Profile.Written>.status.name]) { session.saveStatus($0) }
            Picker(selection: Binding { session.shownClearAfter } set: { if let choice = $0 { session.clearStatus(after: choice) } }) {
                // Only for an end that was set elsewhere: no choice here says how it came to be.
                if session.shownClearAfter == nil { Text("At a set time").tag(ClearAfter?.none) }
                ForEach(ClearAfter.allCases, id: \.self) { Text($0.title).tag(ClearAfter?.some($0)) }
            } label: {
                settingLabel("Clear after", session.statusUntil)
            }
        }
    }

    private func field(_ title: String, _ field: ProfileField<String>, prompt: String = "") -> some View {
        CommitField(title: title, prompt: prompt, value: account.profile[keyPath: field.path], error: account.errors[field.name]) {
            account.save(field, typed: $0)
        }
    }
}

/// A text field that saves on Return, and when it or its window loses the keyboard.
struct CommitField: View {
    let title: String
    let prompt: String
    let value: String
    let error: String?
    let save: (String) -> Void
    /// What of the typed text the server's field can hold.
    var limit: @MainActor @Sendable (String) -> String = AccountStore.limited

    /// Nil while nothing was typed, so a value that comes from the site shows.
    @ViewState private var draft: String?
    @FocusState private var isFocused: Bool
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        TextField(text: Binding { draft ?? value } set: { draft = limit($0) }, prompt: Text(prompt)) {
            settingLabel(title, error: error)
        }
        .focused($isFocused)
        .onSubmit(commit)
        .onChange(of: isFocused) { if !isFocused { commit() } }
        // Closing the window takes no focus away from the field.
        .onChange(of: appearsActive) { if !appearsActive { commit() } }
        .onDisappear(perform: commit)
    }

    private func commit() {
        guard let typed = draft else { return }
        draft = nil
        if typed != value { save(typed) }
    }
}

// MARK: - Appearance

private struct AppearanceSettings: View {
    let account: AccountStore?
    @AppStorage(LocalSettings.appearanceKey, store: LocalSettings.store) private var appearance = Appearance.automatic

    var body: some View {
        Section {
            Picker("Appearance", selection: $appearance) {
                ForEach(Appearance.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .onChange(of: appearance) { Appearance.apply() }
            if let account {
                Picker(selection: Binding { account.profile.is24Hour ?? false } set: { account.save(.timeFormat, $0) }) {
                    Text("12-hour").tag(false)
                    Text("24-hour").tag(true)
                } label: {
                    settingLabel("Time format", error: account.errors[ProfileField<Bool?>.timeFormat.name])
                }
            }
        }
    }
}

// MARK: - General

private struct GeneralSettings: View {
    /// Nil when logged out, and then only what stays on this Mac shows.
    let account: AccountStore?
    let loginItem: LoginItem
    @Environment(\.appearsActive) private var appearsActive
    @AppStorage(LocalSettings.returnKey, store: LocalSettings.store) private var returnAddsLine = false
    @AppStorage(Updates.automaticKey, store: LocalSettings.store) private var checksForUpdates = true

    var body: some View {
        Section("Messages") {
            Picker(selection: $returnAddsLine) {
                Text("Sends the message").tag(false)
                Text("Adds a new line").tag(true)
            } label: {
                settingLabel("Return key", returnAddsLine ? "⌘Return sends the message." : "Shift-Return adds a new line.")
            }
            QuickReactions()
            account?.toggle(.readReceipts, "Send read receipts", "When off, you can't see other people's either.")
        }
        if let account {
            Section("Conversations") {
                account.toggle(.opensChannel, "Open the last channel automatically")
                account.toggle(.opensDirectMessage, "Open the last direct message automatically")
            }
        }
        Section("Startup and Updates") {
            Toggle(isOn: Binding { loginItem.isOn } set: { loginItem.set($0) }) {
                settingLabel(
                    "Open Raven at login", "It starts in the background, so you get notifications without opening it.",
                    error: loginItem.error)
            }
            // On the toggle, not the section: a row that appears later must not read again and drop the error.
            .onAppear { loginItem.read() }
            .onChange(of: appearsActive) { if appearsActive { loginItem.read() } }
            if loginItem.status == .requiresApproval {
                LabeledContent("macOS needs your approval in Login Items.") {
                    Button("Open System Settings") { loginItem.system.openSettings() }
                }
            }
            Toggle(isOn: $checksForUpdates) {
                settingLabel("Check for updates automatically", "Asks GitHub for the newest version once a day.")
            }
        }
    }
}

/// The four emoji on the toolbar over a message. Typed, or picked in the system's palette.
struct QuickReactions: View {
    @AppStorage(LocalSettings.reactionsKey, store: LocalSettings.store) private var stored = LocalSettings.defaultReactions
    @FocusState private var focused: Int?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        LabeledContent {
            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { slot in
                    TextField("Reaction \(slot + 1)", text: emoji(slot))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.center)
                        .frame(width: 40)
                        .focused($focused, equals: slot)
                }
                Button("Emoji & Symbols", systemImage: colorScheme.outlineFace) {
                    if focused == nil { focused = 0 }
                    // After the field has the keyboard: the palette types into what has it.
                    Task { NSApp.orderFrontCharacterPalette(nil) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Emoji & Symbols")
            }
        } label: {
            Text("Quick reactions")
            Text("On the toolbar over a message.")
            if stored != LocalSettings.defaultReactions {
                Button("Use the Defaults") { stored = LocalSettings.defaultReactions }.buttonStyle(.link)
            }
        }
    }

    private func emoji(_ slot: Int) -> Binding<String> {
        Binding { LocalSettings.reactions(stored)[slot] } set: { text in
            if let next = LocalSettings.reactions(LocalSettings.reactions(stored), typing: text, into: slot) {
                stored = next.joined(separator: " ")
            }
        }
    }
}

// MARK: - Channels

private struct ChannelSettings: View {
    let account: AccountStore

    var body: some View {
        Section {
            account.toggle(
                .onlyRecentChannels, "Only channels with recent activity",
                "Hides channels without a message in the last 30 days.")
            account.toggle(.onlyJoinedChannels, "Only channels I have joined", "Hides public channels you have not joined.")
        } footer: {
            Text("As on the web, these apply in a workspace with \(ChatLogic.crowded) or more channels. Favourites, unread channels, Open channels and the one you are in always show.")
                .foregroundStyle(.secondary)
        }
        Section {
            Picker(selection: account.binding(.sortsByName)) {
                Text("Name").tag(true)
                Text("Recent activity").tag(false)
            } label: {
                settingLabel("Sort channels by", error: account.errors[ProfileField<Bool>.sortsByName.name])
            }
        }
    }
}

// MARK: - Notifications

private struct NotificationSettings: View {
    let notifier: Notifier
    @AppStorage(Notifier.enabledKey, store: LocalSettings.store) private var isEnabled = true
    @AppStorage(Notifier.Kind.directMessage.rawValue, store: LocalSettings.store) private var directMessages = true
    @AppStorage(Notifier.Kind.mention.rawValue, store: LocalSettings.store) private var mentions = true
    @AppStorage(Notifier.Kind.threadReply.rawValue, store: LocalSettings.store) private var threadReplies = true
    @AppStorage(Notifier.Kind.reaction.rawValue, store: LocalSettings.store) private var reactions = false
    @AppStorage(Notifier.soundKey, store: LocalSettings.store) private var playsSound = true
    @ViewState private var isAllowedBySystem = true

    var body: some View {
        Section {
            Toggle("Notifications", isOn: $isEnabled)
            if isEnabled, !isAllowedBySystem {
                LabeledContent("Notifications are off for Raven in System Settings.") {
                    Button("Open System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                }
            }
        }
        .task { isAllowedBySystem = await notifier.isAllowedBySystem() }
        .onChange(of: isEnabled) { if isEnabled { notifier.requestPermission() } }
        Section("Notify me about") {
            Toggle("Direct messages", isOn: $directMessages)
            Toggle("Mentions", isOn: $mentions)
            Toggle("Thread replies", isOn: $threadReplies)
            Toggle("Reactions to my messages", isOn: $reactions)
        }
        .disabled(!isEnabled)
        Section {
            Toggle("Play a sound", isOn: $playsSound)
        }
        .disabled(!isEnabled)
    }
}

// MARK: - Account

private struct AccountSettings: View {
    let model: AppModel
    let session: Session
    @ViewState private var isConfirmingLogOut = false
    @ViewState private var isConfirmingOthers = false
    @ViewState private var isEndingOthers = false
    /// What came of "Log Out Other Devices".
    @ViewState private var othersResult: (text: String, isFailure: Bool)?

    private var isBrowserLogin: Bool { session.credentials.oauth != nil }

    var body: some View {
        Section {
            LabeledContent("Site", value: session.credentials.siteURL.host() ?? "")
            LabeledContent("Name", value: session.me.fullName)
            if let version = session.site.ravenVersion { LabeledContent("Raven version", value: version) }
        }
        Section {
            LabeledContent {
                Button("Change Password…") { NSWorkspace.shared.open(session.client.changePasswordURL) }
            } label: {
                settingLabel("Password", "Opens the site in your browser.")
            }
            LabeledContent {
                if isEndingOthers { ProgressView().controlSize(.small) }
                Button("Log Out Other Devices…") { isConfirmingOthers = true }
                    .disabled(isEndingOthers)
                    .confirmationDialog("Log out your other devices?", isPresented: $isConfirmingOthers) {
                        Button(isBrowserLogin ? "Log Out All Devices" : "Log Out Other Devices", role: .destructive, action: logOutOthers)
                    } message: {
                        Text(isBrowserLogin
                            ? "The Raven app is logged out on your phones and computers, and they stop getting notifications. This Mac is logged out too, because you logged in through the browser."
                            : "The Raven app is logged out on your phones and computers, and they stop getting notifications. This Mac stays logged in, because it uses an API key. Web browsers stay logged in too.")
                    }
            } label: {
                Text("Other devices")
                if let othersResult {
                    Text(othersResult.text).foregroundStyle(othersResult.isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                }
            }
            LabeledContent("This Mac") {
                Button("Log Out…", role: .destructive) { isConfirmingLogOut = true }
                    .logOutConfirmation(isPresented: $isConfirmingLogOut, session: session) { model.logOut() }
            }
        }
        Section {
            LabeledContent {
                Button("Open in Browser") { NSWorkspace.shared.open(session.client.webAppURL) }
            } label: {
                settingLabel("More settings on the web", "Users, workspaces, emoji, agents, webhooks and the rest.")
            }
        }
    }

    private func logOutOthers() {
        isEndingOthers = true
        othersResult = nil
        Task {
            defer { isEndingOthers = false }
            do {
                try await session.account.logOutOtherDevices()
                // The token of this login is gone with the others.
                if isBrowserLogin { model.logOut() } else { othersResult = ("Your other devices are logged out.", false) }
            } catch {
                othersResult = ("Couldn't log them out. \(error.userText)", true)
            }
        }
    }
}

// MARK: - Log out

extension Session {
    var logOutMessage: String {
        let again = credentials.oauth != nil
            ? "You log in again through your browser."
            : "You need your API key and secret to log in again."
        return unsentCount > 0 ? "Messages that were not sent will be lost. \(again)" : again
    }
}

extension View {
    /// Asked here and by the menu on my avatar, in the same words.
    func logOutConfirmation(isPresented: Binding<Bool>, session: Session, logOut: @escaping () -> Void) -> some View {
        confirmationDialog("Log out of Raven?", isPresented: isPresented) {
            Button("Log Out", role: .destructive, action: logOut)
        } message: {
            Text(session.logOutMessage)
        }
    }
}
