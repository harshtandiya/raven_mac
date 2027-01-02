#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// The menu bar, built from the same views the app's commands use.
extension SelfTest {
    private struct Bar {
        let file, find, view, conversation, go, help: NSMenu
        var all: [NSMenu] { [file, find, view, conversation, go, help] }

        init(_ model: AppModel) {
            file = NSHostingMenu(rootView: FileMenuItems(model: model))
            find = NSHostingMenu(rootView: FindMenuItems(model: model))
            view = NSHostingMenu(rootView: ViewMenuItems(model: model))
            conversation = NSHostingMenu(rootView: ConversationMenuItems(model: model))
            go = NSHostingMenu(rootView: GoMenuItems(model: model))
            help = NSHostingMenu(rootView: HelpMenuItems())
        }
    }

    /// As AppKit does before it opens a menu or matches a shortcut.
    static func items(_ menu: NSMenu) -> [NSMenuItem] {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        return menu.items.filter { !$0.isSeparatorItem }
    }

    private static func enabled(_ menu: NSMenu) -> [String] { items(menu).filter(\.isEnabled).map(\.title) }

    private static func shortcut(_ item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let mask = item.keyEquivalentModifierMask
        let marks: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let named = ["\t": "⇥", "\r": "↩", "\u{F700}": "↑", "\u{F701}": "↓"]
        let key = named[item.keyEquivalent] ?? item.keyEquivalent.uppercased()
        return marks.filter { mask.contains($0.0) }.map(\.1).joined() + key
    }

    static func listed(_ menu: NSMenu) -> [String] {
        items(menu).map { [$0.title, shortcut($0)].filter { !$0.isEmpty }.joined(separator: " ") }
    }

    private static func expect(_ name: String, _ menu: NSMenu, _ titles: [String]) async {
        await wait(until: { enabled(menu) == titles })
        check(name, enabled(menu) == titles)
        if enabled(menu) != titles { print("      enabled: \(enabled(menu))") }
    }

    private static func choose(_ title: String, in menu: NSMenu) async {
        await wait(until: { enabled(menu).contains(title) })
        guard let item = items(menu).first(where: { $0.title == title }), item.isEnabled else {
            return check("menus: \"\(title)\" can be chosen", false)
        }
        menu.performActionForItem(at: menu.index(of: item))
    }

    /// A key as the keyboard sends it, with the characters of this Mac's layout. Nothing is posted. Menus only match
    /// an event made this way.
    static func keystroke(_ code: CGKeyCode, _ flags: CGEventFlags) -> NSEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        event.flags = flags
        return NSEvent(cgEvent: event)!
    }

    /// The same key for a text view, which ignores one that names no window.
    private static func inWindow(_ key: NSEvent, _ window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key.modifierFlags, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: key.characters!, charactersIgnoringModifiers: key.charactersIgnoringModifiers!,
            isARepeat: false, keyCode: key.keyCode)!
    }

    static func checkMenus() async {
        let realCanRecord = VoiceControl.canRecord
        VoiceControl.canRecord = { _, _ in true }
        defer { VoiceControl.canRecord = realCanRecord }
        let model = AppModel()
        let bar = Bar(model)
        await checkLoggedOut(bar)
        await checkMenuStates(model, bar)
        await checkMenuKeys(model, bar)
        checkTabbing()
    }

    /// With Settings in front, ⌘[ is its Back and not the main window's Close Thread, and ⌘F is its search.
    private static func checkSettingsInFront(_ model: AppModel, _ bar: Bar) async {
        let navigation = model.settingsNavigation
        func keys(_ title: String) -> String { items(bar.go).first { $0.title == title }.map(shortcut) ?? "?" }
        navigation.visit(.profile)
        navigation.isInFront = true
        await wait(until: { keys("Back") == "⌘[" && keys("Close Thread").isEmpty })
        check("menus: Settings in front takes ⌘[ and ⌘]",
              keys("Back") == "⌘[" && keys("Forward") == "⌘]" && keys("Close Thread").isEmpty)
        check("menus: with nowhere to go, Back and Forward are dimmed",
              !enabled(bar.go).contains("Back") && !enabled(bar.go).contains("Forward"))
        navigation.visit(.general)
        await choose("Back", in: bar.go)
        check("menus: Back goes back", LocalSettings.store.string(forKey: LocalSettings.paneKey) == "profile")
        await wait(until: { enabled(bar.go).contains("Forward") && !enabled(bar.go).contains("Back") })
        await choose("Forward", in: bar.go)
        check("menus: and Forward forward", LocalSettings.store.string(forKey: LocalSettings.paneKey) == "general")
        let asked = navigation.findRequests
        await choose("Find…", in: bar.find)
        check("menus: Find is for the Settings search then", navigation.findRequests == asked + 1)
        navigation.reset()
        await wait(until: { keys("Close Thread") == "⌘[" })
        check("menus: behind, ⌘[ closes the thread again and Back has no key",
              keys("Close Thread") == "⌘[" && keys("Back").isEmpty && !enabled(bar.go).contains("Back"))
        LocalSettings.store.removeObject(forKey: LocalSettings.paneKey)
    }

    private static func checkLoggedOut(_ bar: Bar) async {
        check("menus: File", listed(bar.file) == ["New Message ⌘N", "New Channel…", "New Workspace…", "Join Workspace…", "Leave Workspace…", "Attach Files…", "Insert GIF…"])
        check("menus: Edit", listed(bar.find) == ["Find… ⌘F", "Find in Conversation… ⇧⌘F"])
        check("menus: View", listed(bar.view) == ["Show Only Unread Threads", "Show Only Unread Notifications"])
        check("menus: Conversation", listed(bar.conversation) == [
            "Send Message", "Send Without Notification ⇧⌘↩", "Send Later", "Edit Last Message", "Mention Someone", "Create Poll…", "Record Voice Note", "Mark as Read",
            "Add to Favourites",
            "Mute Channel", "Channel Details…", "Pinned Messages…", "Copy Link", "Leave Channel…", "Join Conversation", "Open Thread in Browser", "Leave Thread",
            "Mark All Notifications as Read",
        ])
        check("menus: Go", listed(bar.go) == [
            "Search or Go To… ⌘K", "DMs ⌘1", "Threads ⌘2", "Notifications ⌘3", "Later ⌘4", "Previous Conversation ⌃⇧⇥",
            "Next Conversation ⌃⇥", "Previous Unread ⌥⇧⌘↑", "Next Unread ⌥⇧⌘↓", "Open in Browser ⇧⌘O", "Jump to Latest Message", "Close Thread ⌘[",
            "Back", "Forward",
        ])
        check("menus: Help", listed(bar.help) == ["Raven Documentation"])
        for menu in [bar.file, bar.find, bar.view, bar.conversation, bar.go] {
            await expect("menus: logged out, \(items(menu)[0].title) and the rest of its menu are dimmed", menu, [])
        }
        check("menus: Help works logged out", enabled(bar.help) == ["Raven Documentation"])
    }

    private static func checkMenuStates(_ model: AppModel, _ bar: Bar) async {
        let (session, root) = seededSession()
        model.showForChecks(session)
        session.workspaces = ["Acme", "Side Project"].map { Workspace(id: $0, name: $0) }
        let goAlways = [
            "Search or Go To…", "DMs", "Threads", "Notifications", "Later", "Acme", "Side Project", "Previous Conversation",
            "Next Conversation", "Previous Unread", "Next Unread", "Open in Browser",
        ]
        await expect("menus: no conversation, only New Message in File", bar.file, ["New Message"])
        await expect("menus: no conversation, nothing in Conversation", bar.conversation, [])
        await expect("menus: no conversation, no Jump or Close Thread", bar.go, goAlways)
        check("menus: workspaces follow the areas", listed(bar.go).contains("Acme ⌘5") && listed(bar.go).contains("Side Project ⌘6"))

        session.seed([reply(1, in: "general")], in: "general")
        session.go(to: "general")
        let writing = ["Mention Someone", "Create Poll…", "Record Voice Note"]
        let channel = ["Add to Favourites", "Mute Channel", "Channel Details…", "Copy Link", "Leave Channel…"]
        await expect("menus: in my channel, what can be written and done", bar.conversation, writing + channel)
        await expect("menus: a workspace has New Channel and can be left, and files can be added", bar.file,
                     ["New Message", "New Channel…", "Leave Workspace…", "Attach Files…"])
        await expect("menus: and the latest message can be jumped to", bar.go, goAlways + ["Jump to Latest Message"])

        session.gifs.klipy = FakeKlipy.client()
        await expect("menus: with a GIF key, a GIF can be added", bar.file,
                     ["New Message", "New Channel…", "Leave Workspace…", "Attach Files…", "Insert GIF…"])
        await choose("Insert GIF…", in: bar.file)
        check("menus: and the item opens the picker of that composer", session.gifs.pickerID == "general")
        session.gifs.pickerID = nil
        session.gifs.klipy = nil

        session.drafts["general", default: .init()].text = "hello"
        await expect("menus: with text, it can be sent", bar.conversation, ["Send Message", "Send Without Notification", "Send Later"] + writing + channel)
        session.drafts["general"] = nil
        var mine = reply(2, in: "general")
        mine.authorID = session.me.id
        session.seed([reply(1, in: "general"), mine], in: "general")
        await expect("menus: my last message can be edited", bar.conversation, ["Edit Last Message"] + writing + channel)
        await choose("Edit Last Message", in: bar.conversation)
        check("menus: and the item edits it", session.edits["general"]?.messageID == mine.id)
        await expect("menus: an edit is saved, not sent", bar.conversation, ["Save Edit", "Mention Someone", "Create Poll…"] + channel)
        await expect("menus: and takes no files", bar.file, ["New Message", "New Channel…", "Leave Workspace…"])
        session.cancelEdit(in: "general")

        session.canCreateWorkspaces = true
        session.joinableWorkspaces = [Workspace(id: "Club", name: "Club")]
        await expect("menus: who may, can make and join a workspace", bar.file,
                     ["New Message", "New Channel…", "New Workspace…", "Join Workspace…", "Leave Workspace…", "Attach Files…"])
        for (title, form) in [("New Channel…", Session.PopoverForm.newChannel), ("New Workspace…", .newWorkspace),
                              ("Join Workspace…", .joinWorkspace)] {
            await choose(title, in: bar.file)
            check("menus: \(title) opens its form", session.openForm == form)
        }
        await choose("Leave Channel…", in: bar.conversation)
        check("menus: Leave Channel asks first, and I am still in it",
              session.channelToLeave?.id == "general" && session.channels["general"]?.isMember == true)
        session.channelToLeave = nil
        if var channel = session.channels["general"] {
            channel.kind = .private
            check("menus: a private channel says I can't just come back", Session.leaveWarning(channel).contains("private"))
            channel.kind = .public
            check("menus: a public one says I can", Session.leaveWarning(channel).contains("join it again"))
        }
        await choose("Create Poll…", in: bar.conversation)
        check("menus: Create Poll opens the form of that conversation", session.pollFormChannelID == "general")
        session.openForm = nil
        session.pollFormChannelID = nil
        await choose("Leave Workspace…", in: bar.file)
        check("menus: Leave Workspace asks first", session.workspaceToLeave?.id == "Acme" && session.workspaces.count == 2)
        session.workspaceToLeave = nil

        session.unread["general"] = 1
        await expect("menus: unread can be marked as read", bar.conversation,
                     ["Edit Last Message"] + writing + ["Mark as Read"] + channel)
        session.unread["general"] = nil

        await choose("New Message", in: bar.file)
        await wait(until: { session.openForm == .newMessage })
        check("menus: New Message opens the picker in Direct Messages, and no other conversation",
              session.openForm == .newMessage && session.area == .directMessages && session.selectedID == "general")
        session.openForm = nil

        session.select("news")
        await expect("menus: where I may not write, nothing of the composer", bar.conversation, ["Channel Details…", "Copy Link", "Join Conversation"])
        check("menus: and no files", !enabled(bar.file).contains("Attach Files…"))

        session.go(to: "dm1")
        session.openThread(root)
        session.threadSummaries[root.id] = ThreadSummary(memberIDs: [], replyCount: 0)
        await expect("menus: a thread I am not in asks to join, and is not written to", bar.conversation,
                     ["Mute Conversation", "Copy Link", "Join Conversation", "Open Thread in Browser"])
        session.threadSummaries[root.id]?.memberIDs = [session.me.id]
        await expect("menus: a thread I am in can be left", bar.conversation,
                     writing + ["Mute Conversation", "Copy Link", "Open Thread in Browser", "Leave Thread"])
        check("menus: and closed", enabled(bar.go).contains("Close Thread"))
        await checkSettingsInFront(model, bar)
        // Two composers: the menus follow the one used last.
        session.drafts[root.id, default: .init()].text = "in the thread"
        await expect("menus: the thread's text can be sent", bar.conversation,
                     ["Send Message", "Send Without Notification", "Send Later"] + writing + ["Mute Conversation", "Copy Link", "Open Thread in Browser", "Leave Thread"])
        session.lastComposerID = "dm1"
        await wait(until: { !enabled(bar.conversation).contains("Send Message") })
        check("menus: not once the channel's composer is used", !enabled(bar.conversation).contains("Send Message"))

        session.show(.threads)
        await expect("menus: unread threads can be picked out there", bar.view, ["Show Only Unread Threads"])
        await choose("Show Only Unread Threads", in: bar.view)
        check("menus: and the item does", session.threadUnreadOnly)
        session.stop()
    }

    private static func checkMenuKeys(_ model: AppModel, _ bar: Bar) async {
        let (session, _) = seededSession()
        model.showForChecks(session)
        session.workspaces = (1...6).map { Workspace(id: "w\($0)", name: "Workspace \($0)") }
        // The system's own, as its menus list them.
        let system = ["⌘,", "⌘H", "⌥⌘H", "⌘Q", "⌘W", "⌥⌘W", "⌘Z", "⇧⌘Z", "⌘X", "⌘C", "⌘V", "⌘A", "⌘M", "⌃⌘ ", "⌃⌘F", "⌘?"]
        func ours() -> [String] { bar.all.flatMap { items($0).map(shortcut) }.filter { !$0.isEmpty } }
        // With five workspaces, all of ⌘5 to ⌘9.
        await wait(until: { ours().count == 20 })
        check("menus: no shortcut is used twice", ours().count == 20 && Set(ours() + system).count == ours().count + system.count)

        session.select("dm3")
        let window = offscreenWindow(MainView(session: session), width: 1000, height: 600)
        await wait(until: { (window.firstResponder as? InputTextView)?.channelID == "dm3" })
        guard let input = window.firstResponder as? InputTextView else { return check("menus: the composer has the keyboard", false) }

        await choose("Mention Someone", in: bar.conversation)
        await wait(until: { session.drafts["dm3"]?.text == "@" })
        check("menus: Mention Someone types an @ into the composer", input.string == "@" && window.firstResponder === input)

        input.insertText("one\ntwo\nthree", replacementRange: NSRange(location: 0, length: input.string.utf16.count))
        let up = keystroke(126, [.maskAlternate, .maskSecondaryFn, .maskNumericPad])
        let down = keystroke(125, [.maskAlternate, .maskSecondaryFn, .maskNumericPad])
        // Else the check below would say nothing.
        let taker = NSHostingMenu(rootView: Button("Up") {}.keyboardShortcut(.upArrow, modifiers: .option))
        _ = items(taker)
        check("menus: an item with ⌥↑ would take this key", taker.performKeyEquivalent(with: up))
        check("menus: no item takes ⌥↑ or ⌥↓", bar.all.allSatisfy { menu in
            _ = items(menu)
            return !menu.performKeyEquivalent(with: up) && !menu.performKeyEquivalent(with: down)
        } && session.selectedID == "dm3")
        var places: [Int] = []
        for event in [up, up, down] {
            input.keyDown(with: inWindow(event, window))
            places.append(input.selectedRange().location)
        }
        check("menus: ⌥↑ and ⌥↓ move by paragraph in the composer", places == [8, 4, 7])

        // A view gets a key before the menu bar does.
        let unreadKey: CGEventFlags = [.maskAlternate, .maskShift, .maskCommand, .maskSecondaryFn, .maskNumericPad]
        check("menus: nothing in the window takes ⌃Tab, ⌃⇧Tab, ⌥↑ or ⌥⇧⌘↑ and ↓", [
            up, keystroke(48, .maskControl), keystroke(48, [.maskControl, .maskShift]), keystroke(126, unreadKey),
            keystroke(125, unreadKey),
        ].allSatisfy { !window.performKeyEquivalent(with: $0) })
        // dm3 is the second from the top.
        _ = items(bar.go)
        let isBackTaken = bar.go.performKeyEquivalent(with: keystroke(48, [.maskControl, .maskShift]))
        await wait(until: { session.selectedID == "dm4" })
        check("menus: ⌃⇧Tab goes to the previous conversation", isBackTaken && session.selectedID == "dm4")
        _ = items(bar.go)
        let isNextTaken = bar.go.performKeyEquivalent(with: keystroke(48, .maskControl))
        await wait(until: { session.selectedID == "dm3" })
        check("menus: ⌃Tab to the next one", isNextTaken && session.selectedID == "dm3")
        window.contentView = nil
        session.stop()
    }

    private static func checkTabbing() {
        let was = NSWindow.allowsAutomaticWindowTabbing
        AppDelegate().applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        check("menus: no window tabs, whose menu items also take ⌃Tab", !NSWindow.allowsAutomaticWindowTabbing)
        NSWindow.allowsAutomaticWindowTabbing = was
    }
}
#endif
