import RavenKit
import SwiftUI

/// The menu bar. Its menus always hold the same items: what does not apply is dimmed. Each menu's items are a view of
/// their own, so that a check can build the real menu from it.
struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // Also here, not only by the window: a launch at login may make none, and a clicked notification needs one.
        let _ = model.openMainWindow = { openWindow(id: "main") }
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                model.openMainWindow()
                Task { await model.updates.check(isAsked: true) }
            }
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…", systemImage: "gearshape") { openWindow(id: SettingsView.windowID) }
                .keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) { FileMenuItems(model: model) }
        CommandGroup(after: .textEditing) { FindMenuItems(model: model) }
        CommandGroup(after: .sidebar) { ViewMenuItems(model: model) }
        CommandMenu("Format") { FormatMenuItems(model: model) }
        CommandMenu("Conversation") { ConversationMenuItems(model: model) }
        CommandMenu("Go") { GoMenuItems(model: model) }
        CommandGroup(replacing: .help) { HelpMenuItems() }
    }
}

struct FileMenuItems: View {
    let model: AppModel

    var body: some View {
        SessionCommand(model: model, title: "New Message") { $0.newMessage() }
            .keyboardShortcut("n")
        SessionCommand(model: model, title: "New Channel…", isEnabled: \.isShowingWorkspace) { $0.openForm = .newChannel }
        SessionCommand(model: model, title: "New Workspace…", isEnabled: \.canCreateWorkspaces) { $0.openForm = .newWorkspace }
        SessionCommand(model: model, title: "Join Workspace…", isEnabled: { !$0.joinableWorkspaces.isEmpty }) {
            $0.openForm = .joinWorkspace
        }
        SessionCommand(model: model, title: "Leave Workspace…", isEnabled: { $0.shownWorkspace != nil }) {
            $0.workspaceToLeave = $0.shownWorkspace
        }
        Divider()
        ComposerCommand(model: model, title: "Attach Files…", isEnabled: { $0.takesFiles(in: $1) }) {
            ComposerView(session: $0, channelID: $1).pickFiles()
        }
        ComposerCommand(model: model, title: "Insert GIF…", isEnabled: { $0.offersGifs(in: $1) }) { $0.gifs.pickerID = $1 }
    }
}

/// In the Edit menu, under the system's text commands.
struct FindMenuItems: View {
    let model: AppModel

    var body: some View {
        Button("Find…") {
            if model.settingsNavigation.isInFront {
                model.settingsNavigation.findRequests += 1
            } else {
                model.openMainWindow()
                model.session?.focusSearchField()
            }
        }
        .keyboardShortcut("f")
        .disabled(!model.settingsNavigation.isInFront && model.session == nil)
        SessionCommand(model: model, title: "Find in Conversation…") { $0.searchInCurrentConversation() }
            .keyboardShortcut("f", modifiers: [.command, .shift])
    }
}

struct ViewMenuItems: View {
    let model: AppModel

    var body: some View {
        Toggle("Show Only Unread Threads", isOn: Binding {
            model.session?.threadUnreadOnly == true
        } set: {
            model.openMainWindow()
            model.session?.threadUnreadOnly = $0
        })
        .disabled(model.session.map { $0.area == .threads && $0.threadScope == .mine } != true)
        Toggle("Show Only Unread Notifications", isOn: Binding {
            model.session?.notificationUnreadOnly == true
        } set: {
            model.openMainWindow()
            model.session?.notificationUnreadOnly = $0
        })
        .disabled(model.session?.area != .notifications)
    }
}

/// The marks of the composer used last.
struct FormatMenuItems: View {
    let model: AppModel
    @AppStorage(LocalSettings.formatBarKey, store: LocalSettings.store) private var showsFormatBar = false

    var body: some View {
        commands([.bold, .italic, .underline, .strikethrough, .highlight, .spoiler, .code])
        Divider()
        commands([.bulletList, .numberedList, .quote])
        Divider()
        ComposerCommand(model: model, title: "Link…") { $0.editLink(in: $1) }
            .keyboardShortcut("u", modifiers: [.command, .shift])
        Divider()
        Button(showsFormatBar ? "Hide Formatting Bar" : "Show Formatting Bar") { showsFormatBar.toggle() }
    }

    private func commands(_ commands: [FormatCommand]) -> some View {
        ForEach(commands, id: \.self) { command in
            ComposerCommand(model: model, title: command.title) { $0.format(command, in: $1) }
                .keyboardShortcut(command.shortcut)
        }
    }
}

/// What the composer, the two headers and column 2's title can do.
struct ConversationMenuItems: View {
    let model: AppModel

    var body: some View {
        let isEditing = model.session.flatMap { session in session.menuComposerID.map { session.edits[$0] != nil } } == true
        ComposerCommand(
            model: model, title: isEditing ? "Save Edit" : "Send Message",
            isEnabled: {
                if $0.edits[$1] != nil { return $0.canSaveEdit(in: $1) }
                return $0.hasVoiceTake(in: $1) ? $0.canSendVoice(in: $1) : $0.canSend(in: $1)
            }, worksOnTake: true
        ) { if $0.edits[$1] == nil, $0.hasVoiceTake(in: $1) { $0.sendTake(in: $1) } else { $0.sendFromMenu(in: $1) } }
        ComposerCommand(
            model: model, title: "Send Without Notification",
            isEnabled: { $0.hasVoiceTake(in: $1) ? $0.canSendVoice(in: $1) : $0.canSend(in: $1) }, worksOnTake: true
        ) {
            if $0.hasVoiceTake(in: $1) { $0.sendTake(in: $1, silently: true) } else { $0.send(in: $1, silently: true) }
        }
        .keyboardShortcut(.return, modifiers: [.command, .shift])
        let composer = model.session.flatMap { session in session.menuComposerID.map { (session, $0) } }
        // AppKit never dims the title of a submenu: where there is nothing to schedule it is a dimmed item.
        if let (session, id) = composer, session.canSchedule(in: id), !session.hasVoiceTake(in: id) {
            Menu("Send Later") { SendLaterItems(session: session, channelID: id) }
        } else {
            Button("Send Later") {}.disabled(true)
        }
        // As ↑ in an empty composer.
        ComposerCommand(model: model, title: "Edit Last Message", isEnabled: { $0.editLastMessage(in: $1, asking: true) }) {
            $0.editLastMessage(in: $1)
        }
        ComposerCommand(model: model, title: "Mention Someone") { $0.mentionSomeone(in: $1) }
        ComposerCommand(model: model, title: "Create Poll…") { $0.pollFormChannelID = $1 }
        ComposerCommand(
            model: model, title: "Record Voice Note", isEnabled: { VoiceControl.canRecord($0, $1) && $0.edits[$1] == nil }
        ) { $0.startVoice(in: $1) }
        Divider()
        ChannelCommand(model: model, title: "Mark as Read", isEnabled: { $0.canMarkAsRead($1.id) }) { $0.markAsRead($1.id) }
        let isFavourite = model.session.flatMap { session in session.selectedID.map(session.pinnedIDs.contains) } == true
        ChannelCommand(
            model: model, title: isFavourite ? "Remove from Favourites" : "Add to Favourites",
            isEnabled: { $0.canBeFavourite($1) }
        ) { $0.toggleFavourite($1.id) }
        ChannelCommand(
            model: model, title: Session.muteTitle(model.session?.selectedChannel), isEnabled: { $1.isMember }
        ) { $0.setMuted($1.id, !$1.isMuted) }
        ChannelCommand(model: model, title: "Channel Details…", isEnabled: { !$1.isDirectMessage }) { $0.showDetails(of: $1.id) }
        ChannelCommand(model: model, title: "Pinned Messages…", isEnabled: { !$1.pinnedMessageIDs.isEmpty }) {
            $0.showPinned(in: $1.id)
        }
        ChannelCommand(model: model, title: "Copy Link") { $0.copyLink(to: $1) }
        ChannelCommand(model: model, title: "Leave Channel…", isEnabled: { $0.canLeave($1) }) { $0.channelToLeave = $1 }
        SessionCommand(model: model, title: "Join Conversation", isEnabled: { $0.joinBarID != nil }) {
            if let id = $0.joinBarID { $0.join(id) }
        }
        Divider()
        SessionCommand(model: model, title: "Open Thread in Browser", isEnabled: { $0.thread != nil }) { $0.openThreadInBrowser() }
        SessionCommand(model: model, title: "Leave Thread", isEnabled: \.canLeaveThread) {
            if let id = $0.thread?.id { $0.leave(id) }
        }
        Divider()
        SessionCommand(model: model, title: "Mark All Notifications as Read", isEnabled: { $0.unreadNotificationCount > 0 }) {
            $0.markAllNotificationsRead()
        }
    }
}

struct GoMenuItems: View {
    let model: AppModel

    var body: some View {
        Group {
            Button("Search or Go To…") {
                model.openMainWindow()
                model.session?.focusSearchField()
            }
            .keyboardShortcut("k")
            Divider()
            area(.directMessages, "DMs", "1")
            area(.threads, "Threads", "2")
            area(.notifications, "Notifications", "3")
            area(.saved, "Later", "4")
            let workspaces = model.session?.workspaceList ?? []
            ForEach(Array(workspaces.prefix(5).enumerated()), id: \.element.id) { index, workspace in
                area(.workspace(workspace.id), workspace.name, Character("\(index + 5)"))
            }
            Divider()
            // As in Messages. ⌥↑ and ⌥↓ move by paragraph in the composer and stay there.
            Button("Previous Conversation") { model.session?.selectNeighbor(-1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Button("Next Conversation") { model.session?.selectNeighbor(1) }
                .keyboardShortcut(.tab, modifiers: .control)
            SessionCommand(model: model, title: "Previous Unread", isEnabled: { $0.unreadNeighbor(-1) != nil }) {
                $0.selectUnreadNeighbor(-1)
            }
            .keyboardShortcut(.upArrow, modifiers: [.option, .shift, .command])
            SessionCommand(model: model, title: "Next Unread", isEnabled: { $0.unreadNeighbor(1) != nil }) {
                $0.selectUnreadNeighbor(1)
            }
            .keyboardShortcut(.downArrow, modifiers: [.option, .shift, .command])
            Divider()
            Button("Open in Browser") { model.session?.openInBrowser() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
        }
        .disabled(model.session == nil)
        SessionCommand(model: model, title: "Jump to Latest Message", isEnabled: \.canJumpToLatest) {
            if let id = $0.activeComposerID { $0.jumpToLatest(in: id) }
        }
        // ⌘[ is Back while Settings is in front. One item has it at a time.
        let settings = model.settingsNavigation
        Button("Close Thread") { model.session?.closeThread() }
            .keyboardShortcut(settings.isInFront ? nil : KeyboardShortcut("["))
            .disabled(model.session?.thread == nil || model.session?.selectedID == nil)
        Divider()
        Button("Back", action: settings.goBack)
            .keyboardShortcut(settings.isInFront ? KeyboardShortcut("[") : nil)
            .disabled(!settings.isInFront || settings.back.isEmpty)
        Button("Forward", action: settings.goForward)
            .keyboardShortcut(settings.isInFront ? KeyboardShortcut("]") : nil)
            .disabled(!settings.isInFront || settings.forward.isEmpty)
    }

    private func area(_ area: Area, _ title: String, _ key: Character) -> some View {
        Button(title) {
            model.openMainWindow()
            model.session?.show(area)
        }
        .keyboardShortcut(KeyEquivalent(key))
    }
}

/// macOS puts its own menu search above this.
struct HelpMenuItems: View {
    /// The address Raven's own About page links to.
    static let documentation = URL(string: "https://docs.frappe.io/raven")!

    var body: some View {
        Button("Raven Documentation") { NSWorkspace.shared.open(Self.documentation) }
    }
}

/// A command about the login: dimmed without one, and where it does not apply. It brings the window first, since what
/// it does must be seen.
private struct SessionCommand: View {
    let model: AppModel
    let title: String
    var isEnabled: (Session) -> Bool = { _ in true }
    let run: (Session) -> Void

    var body: some View {
        Button(title) {
            model.openMainWindow()
            if let session = model.session { run(session) }
        }
        .disabled(model.session.map(isEnabled) != true)
    }
}

/// About the composer used last. Dimmed where I may not write.
private struct ComposerCommand: View {
    let model: AppModel
    let title: String
    var isEnabled: (Session, String) -> Bool = { _, _ in true }
    /// The others are dimmed while a voice note takes the input's place.
    var worksOnTake = false
    let run: (Session, String) -> Void

    var body: some View {
        SessionCommand(model: model, title: title, isEnabled: { session in
            session.menuComposerID.map { (worksOnTake || !session.showsVoiceRow(in: $0)) && isEnabled(session, $0) } == true
        }) { session in
            if let id = session.menuComposerID { run(session, id) }
        }
    }
}

/// About the channel or DM whose header is on screen.
private struct ChannelCommand: View {
    let model: AppModel
    let title: String
    var isEnabled: (Session, Channel) -> Bool = { _, _ in true }
    let run: (Session, Channel) -> Void

    var body: some View {
        SessionCommand(model: model, title: title, isEnabled: { session in
            session.selectedChannel.map { isEnabled(session, $0) } == true
        }) { session in
            if let channel = session.selectedChannel { run(session, channel) }
        }
    }
}
