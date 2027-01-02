#if DEBUG
import AppKit
@testable import RavenKit
import ServiceManagement
import SwiftUI

/// Settings: what is saved, what goes back, and what each setting changes.
extension SelfTest {
    /// The `Raven User` document as the fake site sends it.
    private static func document(_ changes: [String: Any] = [:]) -> String {
        let base: [String: Any] = ["name": "u0", "full_name": "Alice Tester", "time_format": "12-hour"]
        let data = try! JSONSerialization.data(withJSONObject: base.merging(changes) { $1 })
        return String(decoding: data, as: UTF8.self)
    }

    /// The Settings window as the app's scene makes it, off screen: for the scenes and the checks.
    /// `model` has a login unless `isLoggedOut`, and its account load never ends, so the values stay as made up here.
    static func settingsWindow(
        _ kind: SettingsPane.Kind, model: AppModel = AppModel(), isFailing: Bool = false, isLoggedOut: Bool = false,
        loginItem: SMAppService.Status = .notRegistered, size: CGSize = CGSize(width: 860, height: 640),
        appearance: NSAppearance.Name = .aqua, notificationsOff: Bool = false, clearAfter: ClearAfter? = nil
    ) -> (NSWindow, NSHostingView<AnyView>)? {
        clearLocalSettings()
        if notificationsOff { LocalSettings.store.set(false, forKey: Notifier.enabledKey) }
        LocalSettings.store.set(kind.rawValue, forKey: LocalSettings.paneKey)
        if !isLoggedOut {
            let session = settingsSession()
            if isFailing {
                session.account.profile.fullName = "Maximiliane प्रिया Featherstonehaugh-Cholmondeley of the Very Long Name"
                session.account.profile.imagePath = "/files/none.png"
                session.account.setErrorsForChecks([
                    "full_name": "Your name can't be empty.",
                    "availability_status": "Can't reach the site. Check the address and your connection.",
                    AccountStore.photoKey: "File size exceeded the maximum allowed size of 10.0 MB",
                ], loadError: "Couldn't get your settings from the site. Can't reach the site. Check the address and your connection.")
            }
            if let end = clearAfter?.end(from: .now) {
                session.account.clearAfter = clearAfter
                session.account.profile.statusExpiresAt = ServerTime.string(from: end, in: session.site.timeZone)
            }
            model.showForChecks(session)
        }
        model.loginItem.system.status = { loginItem }

        let window = OffscreenWindow(
            contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: AnyView(SettingsView(model: model)))
        host.sceneBridgingOptions = .all
        window.contentView = host
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFrontRegardless()
        guard window.screen == nil else {
            window.orderOut(nil)
            check("settings: the window stays off screen", false)
            return nil
        }
        return (window, host)
    }

    private static func settingsSession() -> Session {
        let client = FakeSite.client()
        FakeSite.hold("get_current_raven_user")
        let session = syntheticSession(client: client)
        session.account.profile = Profile(
            id: "u0", fullName: "Alice Tester", availability: .away, status: "In a review until 3",
            phone: "+91 98765 43210", is24Hour: false, onlyRecentChannels: true)
        return session
    }

    private static func clearLocalSettings() {
        for key in [LocalSettings.appearanceKey, LocalSettings.returnKey, LocalSettings.reactionsKey, LocalSettings.paneKey] + notificationKeys {
            LocalSettings.store.removeObject(forKey: key)
        }
    }

    static func checkSettings() async {
        await checkSettingsSaving()
        await checkSettingsOrder()
        await checkSettingsReading()
        await checkSettingsPhoto()
        checkSettingsAutoOpen()
        await checkSettingsTimeFormat()
        checkSettingsReturnKey()
        await checkSettingsReactions()
        checkSettingsAppearance()
        checkSettingsChannels()
        checkSettingsListing()
        checkSettingsSearch()
        await checkSettingsNames()
        await checkSettingsWindow()
        await checkSettingsTextSaves()
        LocalSettings.store.removeObject(forKey: LocalSettings.paneKey)
    }

    private static func checkSettingsSearch() {
        typealias Kind = SettingsPane.Kind
        check("settings: the panes and their order", Kind.allCases.map(\.title)
            == ["Profile", "General", "Appearance", "Channels", "Notifications", "Account"])
        func found(_ query: String, isLoggedIn: Bool = true) -> [String] {
            Kind.found(query, isLoggedIn: isLoggedIn).map { ([$0.kind.title] + $0.settings).joined(separator: " / ") }
        }
        check("settings: nothing typed finds every pane, and no setting", found("  ") == Kind.allCases.map(\.title))
        check("settings: a pane by its title", found("appear") == ["Appearance / Appearance"] && found("PROF") == ["Profile"])
        check("settings: a pane by a setting in it", found("receipts") == ["General / Send read receipts"]
            && found("login") == ["General / Open Raven at login"]
            && found("sound") == ["Notifications / Play a sound"]
            && found("reactions") == ["General / Quick reactions", "Notifications / Reactions to my messages"])
        check("settings: a search that finds nothing", found("printer").isEmpty)
        check("settings: logged out, no setting that is not there then", found("receipts", isLoggedIn: false).isEmpty
            && found("time format", isLoggedIn: false).isEmpty && found("phone", isLoggedIn: false).isEmpty
            && found("channels", isLoggedIn: false) == ["Channels"]
            && found("login", isLoggedIn: false) == ["General / Open Raven at login"])
    }

    /// All the words on screen, as VoiceOver finds them.
    private static func words(_ view: NSView) -> [String] {
        accessibilityElements(view).flatMap { element in
            ["accessibilityTitle", "accessibilityLabel", "accessibilityValue"].compactMap { key in
                guard element.responds(to: NSSelectorFromString(key)) else { return nil }
                let value = element.value(forKey: key)
                return (value as? NSAttributedString)?.string ?? value as? String
            }
        }
    }

    /// Search knows the names of the settings by itself, so each is looked for on its pane.
    private static func checkSettingsNames() async {
        askAsVoiceOver()
        for kind in SettingsPane.Kind.allCases {
            guard let (window, host) = settingsWindow(kind, size: CGSize(width: 860, height: 1000)) else { return }
            func missing() -> [String] {
                // Not the sidebar, whose rows would pass for a setting of the same name.
                let shown = views(NSSplitView.self, in: host).first?.arrangedSubviews.last.map(words) ?? []
                return kind.settings.map(\.name).filter { name in !shown.contains { $0.contains(name) } }
            }
            await wait(until: { missing().isEmpty })
            check("settings: what search names is on the \(kind.title) pane", missing().isEmpty)
            if !missing().isEmpty { print("      missing: \(missing())") }
            window.orderOut(nil)
            window.contentView = nil
        }
    }

    /// The sidebar, search, back and forward, in the real window.
    private static func checkSettingsWindow() async {
        let model = AppModel()
        guard let (window, host) = settingsWindow(.profile, model: model) else { return }
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        let navigation = model.settingsNavigation
        let stored = { LocalSettings.store.string(forKey: LocalSettings.paneKey) }
        func list() -> NSTableView? { views(NSTableView.self, in: host).first }
        func shows(_ title: String, back: [SettingsPane.Kind], forward: [SettingsPane.Kind]) -> Bool {
            window.title == title && navigation.back == back && navigation.forward == forward
        }
        await wait("settings: opens on the last pane, with nowhere to go") {
            shows("Profile", back: [], forward: []) && list()?.numberOfRows == 6 && list()?.selectedRow == 0
        }

        list()?.selectRowIndexes([3], byExtendingSelection: false)
        await wait("settings: a row of the sidebar opens its pane") {
            stored() == "channels" && shows("Channels", back: [.profile], forward: [])
        }
        // As the user menu does.
        LocalSettings.store.set("account", forKey: LocalSettings.paneKey)
        await wait("settings: a pane chosen from outside shows in the open window") {
            shows("Account", back: [.profile, .channels], forward: []) && list()?.selectedRow == 5
        }
        navigation.goBack()
        await wait("settings: Back") { stored() == "channels" && shows("Channels", back: [.profile], forward: [.account]) }
        navigation.goBack()
        await wait("settings: Back to the first") { shows("Profile", back: [], forward: [.channels, .account].reversed()) }
        navigation.goForward()
        await wait("settings: Forward") { shows("Channels", back: [.profile], forward: [.account]) }
        LocalSettings.store.set("general", forKey: LocalSettings.paneKey)
        await wait("settings: a new pane ends what was forward") { shows("General", back: [.profile, .channels], forward: []) }
        navigation.goForward()
        check("settings: Forward with nowhere to go does nothing", stored() == "general")
        LocalSettings.store.set("sound", forKey: LocalSettings.paneKey)
        await wait("settings: a pane that is not there opens Profile") { window.title == "Profile" }

        // A window off screen is never the key one, so the view is told that it is, as SwiftUI tells the front window.
        check("settings: behind, the menu bar is not told", !navigation.isInFront)
        lookKey(window)
        host.rootView = AnyView(SettingsView(model: model).environment(\.appearsActive, true))
        await wait("settings: in front, the menu bar knows") { navigation.isInFront }
        navigation.findRequests += 1
        func editor() -> NSTextView? { searchFieldOfSettings(window)?.currentEditor() as? NSTextView }
        await wait("settings: Find puts the keyboard into the search field") {
            editor() != nil && window.firstResponder === editor()
        }
        check("settings: text goes into the search field", await typeInSettings("receipts", into: window))
        await wait("settings: the pane and the setting it was found by") { list()?.numberOfRows == 2 }
        editor()?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await wait("settings: Return opens the first") { stored() == "general" && window.title == "General" }
        _ = await typeInSettings("login", into: window)
        await wait(until: { list()?.numberOfRows == 2 })
        LocalSettings.store.set("account", forKey: LocalSettings.paneKey)
        await wait(until: { window.title == "Account" })
        list()?.selectRowIndexes([1], byExtendingSelection: false)
        await wait("settings: the setting's row opens its pane too") { window.title == "General" }
        _ = window.makeFirstResponder(searchFieldOfSettings(window))
        editor()?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        await wait("settings: Esc clears the search") {
            searchFieldOfSettings(window)?.stringValue.isEmpty == true && list()?.numberOfRows == 6
        }
    }

    /// What was typed and not sent with Return is saved when the pane goes.
    private static func checkSettingsTextSaves() async {
        let model = AppModel()
        guard let (window, host) = settingsWindow(.profile, model: model), let session = model.session else { return }
        defer {
            window.orderOut(nil)
            window.contentView = nil
            session.stop()
        }
        func name() -> NSTextField? { views(NSTextField.self, in: host).first { $0.isEditable && $0.stringValue == "Alice Tester" } }
        await wait(until: { name() != nil })
        guard let field = name(), window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView
        else { return check("settings: a name to type into", false) }
        editor.insertText("Alice Liddell", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        check("settings: typing saves nothing yet", session.account.profile.fullName == "Alice Tester")
        LocalSettings.store.set("channels", forKey: LocalSettings.paneKey)
        await wait("settings: leaving the pane saves what was typed") { session.account.profile.fullName == "Alice Liddell" }
    }

    /// The sidebar's search field, which `.searchable` makes. Off screen it may sit in the window's frame.
    static func searchFieldOfSettings(_ window: NSWindow) -> NSSearchField? {
        window.contentView?.superview.flatMap { views(NSSearchField.self, in: $0).first }
    }

    /// Typed as the keyboard would.
    static func typeInSettings(_ text: String, into window: NSWindow) async -> Bool {
        await wait(until: { searchFieldOfSettings(window) != nil })
        guard let field = searchFieldOfSettings(window), window.makeFirstResponder(field),
              let editor = field.currentEditor() as? NSTextView
        else { return false }
        editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        return true
    }

    private static func room(_ id: String, _ day: Int, kind: Channel.Kind = .public, isMember: Bool = true) -> Channel {
        Channel(
            id: id, name: id, kind: kind, workspace: "W", isMember: isMember,
            lastMessageAt: String(format: "2026-12-%02d 10:00:00", day))
    }

    /// `count` channels in one workspace: a few with a part to play, and quiet old ones.
    private static func crowd(_ count: Int) -> [Channel] {
        let cast = [
            room("mention-old", 1), room("mention-new", 20), room("unread-old", 2), room("unread-new", 25),
            room("pinned", 1), room("fresh", 30), room("open", 1, kind: .open), room("shown", 3),
            room("stranger", 28, isMember: false), room("ghost", 1, isMember: false),
        ]
        return cast + (cast.count..<count).map { room("old\($0)", 1) }
    }

    private static func checkSettingsChannels() {
        func listed(_ listing: ChannelListing, of count: Int = 15) -> [[String]] {
            ChatLogic.sections(
                crowd(count), workspace: "W", pinned: ["pinned"],
                unread: ["mention-old": 1, "mention-new": 1, "unread-old": 1, "unread-new": 1],
                mentions: ["mention-old": ["a"], "mention-new": ["b"]], listing: listing
            ) { $0.name }.map { $0.channels.map(\.id) }
        }
        let unread = ["mention-new", "mention-old", "unread-new", "unread-old"]
        let quiet = ["old10", "old11", "old12", "old13", "old14"]
        check("settings: channel options that are off change nothing", listed(.init())
            == [unread, ["pinned"], ["fresh"] + quiet + ["open", "shown"], ["ghost", "stranger"]])

        let recent = ChannelListing(since: "2026-12-10", open: "shown")
        check("settings: only recent keeps unread, favourites, open channels and the one on screen",
              listed(recent) == [unread, ["pinned"], ["fresh", "open", "shown"], ["stranger"]])
        check("settings: not below 15 channels", listed(recent, of: 14).flatMap { $0 }.count == 14)
        check("settings: only joined drops what I am not in, from 15 channels on",
              listed(.init(onlyJoined: true)).count == 3 && listed(.init(onlyJoined: true), of: 14).count == 4)

        check("settings: recent activity sorts inside each group, mentions still first", listed(.init(byName: false))
            == [unread, ["pinned"], ["fresh", "shown"] + quiet + ["open"], ["stranger", "ghost"]])
        let place = SidebarPlace(kind: .channels, index: 2)
        check("settings: the open channel stays in the row it was opened in",
              listed(.init(byName: false, open: "fresh", place: place))[2].firstIndex(of: "fresh") == 2)
        let low = listed(.init(byName: false, open: "mention-old", place: .init(kind: .unread, index: 3)))[0]
        let high = listed(.init(byName: false, open: "unread-old", place: .init(kind: .unread, index: 0)))[0]
        check("settings: and never puts a plain channel above a mention", low == unread
            && high == ["mention-new", "mention-old", "unread-old", "unread-new"])
    }

    /// The same through a session, as column 2 and ⌃Tab see it.
    private static func checkSettingsListing() {
        let session = syntheticSession(client: FakeSite.client())
        // One moment for all: "open" and "shown" are equally old, and a millisecond between them would order them.
        let now = Date.now
        let rooms = crowd(15).map { channel in
            var channel = channel
            // Dated from now, as "the last 30 days" is.
            let age = channel.lastMessageAt!.contains("-01 ") || channel.id == "shown" ? 60.0 : Double(31 - Int(channel.lastMessageAt!.dropFirst(8).prefix(2))!)
            channel.lastMessageAt = ServerTime.string(from: now - age * 24 * 3600, in: .gmt)
            return channel
        }
        session.channels = Dictionary(uniqueKeysWithValues: rooms.map { ($0.id, $0) })
        session.unread = [:]
        session.show(.workspace("W"))
        func ids() -> [String] { session.sections(of: "W").flatMap(\.channels).map(\.id) }
        session.account.profile.onlyRecentChannels = true
        session.account.profile.sortsByName = false
        session.select("shown")
        check("settings: the list follows the settings, and keeps the open channel",
              ids() == ["fresh", "unread-new", "mention-new", "unread-old", "open", "shown", "stranger"])

        func say(_ id: String) {
            session.channels[id]?.lastMessageAt = ServerTime.string(from: .now, in: .gmt)
        }
        say("shown")
        check("settings: a message in the open channel does not move it", ids().firstIndex(of: "shown") == 5)
        say("open")
        check("settings: nor does one elsewhere", ids().firstIndex(of: "shown") == 5 && ids().first == "open")
        session.select("fresh")
        check("settings: after another is selected it takes its place by activity", ids().prefix(2) == ["open", "shown"])

        // ⌃Tab through the sorted list, each channel read before the next step.
        session.unread = ["unread-new": 1, "mention-new": 1]
        session.select("open")
        session.select("unread-new")
        var visited = ["unread-new"]
        for _ in 0..<12 {
            session.markAsRead(visited.last!)
            session.selectNeighbor(1)
            if session.selectedID != visited.last { visited.append(session.selectedID ?? "") }
        }
        check("settings: sorted by activity, ⌃Tab visits each channel once", visited == ["unread-new", "mention-new", "open", "shown", "fresh", "unread-old"])
        session.stop()
    }

    /// A value that the server refuses goes back and says why. One that it takes stays.
    private static func writes<Value>(_ field: ProfileField<Value>, _ value: Value, in account: AccountStore) async {
        let before = account.profile
        FakeSite.answer("set_value", nil)
        await account.save(field, value)?.value
        check("settings: \(field.name) goes back when the save fails, and says why",
              account.profile == before && account.errors[field.name]?.isEmpty == false)
        FakeSite.answer("set_value", document(field.fields(value)))
        await account.save(field, value)?.value
        check("settings: \(field.name) is saved", account.profile[keyPath: field.path] == value && account.errors[field.name] == nil)
        // The fake answers with this one field only, so the others of the profile stay as they were.
        var expected = before
        expected[keyPath: field.path] = value
        check("settings: \(field.name) changes nothing else", account.profile == expected)
    }

    private static func checkSettingsSaving() async {
        let session = syntheticSession(client: FakeSite.client())
        let account = session.account
        await writes(.fullName, "Alice Liddell", in: account)
        check("settings: a new name shows everywhere", session.me.fullName == "Alice Liddell" && session.name(of: "u0") == "Alice Liddell")
        await writes(.phone, "+91 9999 999 999", in: account)
        await writes(.availability, .doNotDisturb, in: account)
        await writes(.status, .init("At lunch"), in: account)
        await writes(.timeFormat, true, in: account)
        await writes(.readReceipts, false, in: account)
        await writes(.opensChannel, false, in: account)
        await writes(.opensDirectMessage, false, in: account)
        await writes(.onlyRecentChannels, true, in: account)
        await writes(.onlyJoinedChannels, true, in: account)
        await writes(.sortsByName, false, in: account)

        let calls = FakeSite.count("set_value")
        await account.save(.phone, typed: "  +91 9999 999 999  ")?.value
        check("settings: typing what is there saves nothing", FakeSite.count("set_value") == calls)
        await account.save(.fullName, typed: "   ")?.value
        check("settings: an empty name is not saved and says so", FakeSite.count("set_value") == calls
            && account.profile.fullName == "Alice Liddell" && account.errors["full_name"] != nil)
        let long = String(repeating: "é", count: 139) + "👩‍👩‍👧" + "x"
        check("settings: 140 characters as the server counts them, no half emoji",
              AccountStore.limited(long) == String(repeating: "é", count: 139) && AccountStore.limited("short") == "short")
        session.stop()
    }

    private static func checkSettingsOrder() async {
        let session = syntheticSession(client: FakeSite.client())
        let account = session.account
        FakeSite.hold("set_value")
        var first = account.save(.status, .init("one")), second = account.save(.status, .init("two"))
        check("settings: a change shows before the server answers", account.profile.status == "two")
        await wait("settings: one request at a time") { FakeSite.count("set_value") == 1 }
        FakeSite.release("set_value", nil)
        await first?.value
        check("settings: a failure leaves the later choice alone", account.profile.status == "two" && account.errors.isEmpty)
        await wait("settings: then the next one goes") { FakeSite.count("set_value") == 2 }
        FakeSite.release("set_value", document(["custom_status": "two"]))
        await second?.value

        first = account.save(.status, .init("three"))
        second = account.save(.status, .init("four"))
        await wait("settings: third save is out") { FakeSite.count("set_value") == 3 }
        FakeSite.release("set_value", document(["custom_status": "three"]))
        await first?.value
        await wait("settings: fourth save is out") { FakeSite.count("set_value") == 4 }
        FakeSite.release("set_value", nil)
        await second?.value
        check("settings: the last failure goes back to what the server has", account.profile.status == "three"
            && account.errors["custom_status"] != nil)

        // A profile fetched before a change must not undo it.
        FakeSite.hold("get_current_raven_user")
        let loading = Task { await account.load() }
        await wait("settings: a load is out") { FakeSite.count("get_current_raven_user") == 1 }
        let during = account.save(.phone, "42")
        FakeSite.release("get_current_raven_user", document())
        await loading.value
        check("settings: an older answer does not undo a newer change", account.profile.phone == "42")
        await wait("settings: fifth save is out") { FakeSite.count("set_value") == 5 }
        FakeSite.release("set_value", document(["contact_number": "42"]))
        await during?.value
        session.stop()
    }

    private static func checkSettingsReading() async {
        let session = syntheticSession(client: FakeSite.client())
        let account = session.account
        await account.load()
        check("settings: a load that fails says so and keeps the values", account.loadError != nil && account.profile.fullName == "Alice Tester")
        FakeSite.answer("get_current_raven_user", document([
            "full_name": "From the web", "availability_status": "Invisible", "custom_status": "Away today", "contact_number": "7",
            "time_format": "24-hour", "hide_read_receipts": 1, "open_channel_automatically": 0,
            "open_direct_message_automatically": 0, "filter_recent_activity": 1, "filter_joined_channels": 1,
            "sort_channels_by": "Recent Activity",
        ]))
        await account.load()
        check("settings: a load reads every value", account.loadError == nil && account.profile == Profile(
            id: "u0", fullName: "From the web", availability: .invisible, status: "Away today", phone: "7", is24Hour: true,
            sendsReadReceipts: false, opensChannel: false, opensDirectMessage: false, onlyRecentChannels: true,
            onlyJoinedChannels: true, sortsByName: false))
        check("settings: and shows what changed on the web", session.me.fullName == "From the web")
        session.stop()
    }

    private static func picture(width: Int, height: Int) -> URL {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let file = URL.temporaryDirectory.appending(path: "settings-\(UUID().uuidString).png")
        try? NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])?.write(to: file)
        return file
    }

    private static func checkSettingsPhoto() async {
        let file = picture(width: 2000, height: 1000)
        defer { try? FileManager.default.removeItem(at: file) }
        let small = try? await AccountStore.photo(from: file)
        let made = small.flatMap { NSBitmapImageRep(data: $0.data) }
        check("settings: a photo goes out small", made?.pixelsWide == 512 && made?.pixelsHigh == 256 && small?.name == "avatar.jpg")

        let session = syntheticSession(client: FakeSite.client())
        let account = session.account
        FakeSite.answer("attach_file", "{}")
        FakeSite.answer("get_current_raven_user", document(["user_image": "/files/avatar.jpg"]))
        await account.setPhoto(from: file).value
        check("settings: the new photo shows", account.profile.imagePath == "/files/avatar.jpg"
            && session.me.imagePath == "/files/avatar.jpg" && !account.isSavingPhoto)
        FakeSite.answer("set_value", nil)
        await account.removePhoto().value
        check("settings: a removal that fails keeps the photo and says why",
              account.profile.imagePath == "/files/avatar.jpg" && account.errors[AccountStore.photoKey] != nil)
        FakeSite.answer("set_value", document(["user_image": ""]))
        await account.removePhoto().value
        check("settings: removing takes it away", account.profile.imagePath == nil && session.me.imagePath == nil)
        await account.setPhoto(from: URL.temporaryDirectory.appending(path: "not-there.png")).value
        check("settings: a file that is no picture is not sent",
              FakeSite.count("attach_file") == 1 && account.errors[AccountStore.photoKey] != nil)
        session.stop()
    }

    private static func checkSettingsAutoOpen() {
        let session = syntheticSession(client: FakeSite.client())
        session.account.profile.opensChannel = false
        session.account.profile.opensDirectMessage = false
        session.go(to: "general")
        session.show(.directMessages)
        check("settings: no direct message opens by itself when that is off", session.selectedID == nil)
        session.show(.workspace("Acme"))
        check("settings: no channel either, not even the last one", session.selectedID == nil)
        session.show(.notifications)
        session.select("design")
        session.show(.workspace("Acme"))
        check("settings: one that is open stays", session.selectedID == "design")
        session.account.profile.opensChannel = true
        session.account.profile.opensDirectMessage = true
        session.show(.directMessages)
        check("settings: on, coming to DMs opens one", session.selectedID?.hasPrefix("dm") == true)
        session.show(.workspace("Acme"))
        check("settings: on, coming to a workspace opens the last channel", session.selectedID == "design")
        session.stop()
    }

    private static func checkSettingsTimeFormat() async {
        let date = Calendar.current.date(bySettingHour: 13, minute: 5, second: 0, of: .now)!
        let session = filledSession().0
        session.account.profile.is24Hour = false
        check("settings: 12-hour times", Clock.shared.time(date).contains("1:05") && !Clock.shared.time(date).contains("13"))
        session.go(to: "general")
        guard let (window, host) = realWindow(
            session, width: 1000, height: 600, store: UserDefaults(suiteName: "local.raven-mac.scenes")!)
        else { return }
        // At rest first: a late layout would look like the change that is checked below.
        try? await Task.sleep(for: .milliseconds(900))
        let before = bitmap(of: host)?.tiffRepresentation
        session.account.profile.is24Hour = true
        check("settings: 24-hour times", Clock.shared.time(date).contains("13:05") && listDate(date, now: date) == Clock.shared.time(date))
        await wait(until: { before != nil && bitmap(of: host)?.tiffRepresentation != before })
        check("settings: the times on screen are written anew", before != nil && bitmap(of: host)?.tiffRepresentation != before)
        window.orderOut(nil)
        window.contentView = nil
        session.stop()
        Clock.shared.use(is24Hour: nil)
    }

    private static func checkSettingsReturnKey() {
        var text = "hello", sends = 0
        let view = ChatTextView(text: Binding { text } set: { text = $0 }, placeholder: "") {
            if $0 == #selector(NSResponder.insertNewline(_:)) { sends += 1 }
            return true
        }
        let window = offscreenWindow(view, width: 300, height: 100)
        defer {
            LocalSettings.store.removeObject(forKey: LocalSettings.returnKey)
            window.contentView = nil
        }
        guard let input = window.contentView.flatMap({ inputs(in: $0).first }), let delegate = input.delegate
        else { return check("settings: a composer to type into", false) }
        func pressReturn() { _ = delegate.textView?(input, doCommandBy: #selector(NSResponder.insertNewline(_:))) }
        func commandReturn() {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
            ).map(input.keyDown)
        }
        input.setSelectedRange(NSRange(location: 5, length: 0))
        pressReturn()
        check("settings: Return sends", sends == 1 && input.string == "hello")
        LocalSettings.store.set(true, forKey: LocalSettings.returnKey)
        pressReturn()
        check("settings: or adds a line", sends == 1 && input.string == "hello\n" && text == "hello\n")
        commandReturn()
        check("settings: and then ⌘Return sends", sends == 2 && input.string == "hello\n")
    }

    private static func checkSettingsReactions() async {
        let four = LocalSettings.reactions(LocalSettings.defaultReactions)
        check("settings: four reactions", four == ["👍", "✅", "👀", "🎉"] && LocalSettings.reactions("x y") == four)
        check("settings: a typed emoji goes into its place", LocalSettings.reactions(four, typing: "👍❤️", into: 0) == ["❤️", "✅", "👀", "🎉"])
        check("settings: wherever the caret was", LocalSettings.reactions(four, typing: "🔥👍", into: 0)?.first == "🔥")
        check("settings: one that is there changes places", LocalSettings.reactions(four, typing: "👍🎉", into: 0) == ["🎉", "✅", "👀", "👍"])
        check("settings: letters and digits are no reaction", LocalSettings.reactions(four, typing: "👍a1#", into: 0) == four
            && LocalSettings.reactions(four, typing: "abc 12", into: 0) == nil
            && LocalSettings.reactions(four, typing: "1️⃣", into: 1)?[1] == "1️⃣")

        LocalSettings.store.removeObject(forKey: LocalSettings.reactionsKey)
        let window = offscreenWindow(Form { QuickReactions() }.formStyle(.grouped), width: 500, height: 120)
        defer {
            // First the view: a field that loses the keyboard writes once more.
            window.contentView = nil
            LocalSettings.store.removeObject(forKey: LocalSettings.reactionsKey)
        }
        await wait(until: { (window.contentView.map { views(NSTextField.self, in: $0).filter(\.isEditable) } ?? []).count == 4 })
        let fields = window.contentView.map { views(NSTextField.self, in: $0).filter(\.isEditable) } ?? []
        guard fields.count == 4, window.makeFirstResponder(fields[1]), let editor = fields[1].currentEditor() as? NSTextView
        else { return check("settings: four fields to type into", false) }
        // As the system's palette does.
        editor.insertText("🚀", replacementRange: editor.selectedRange())
        await wait("settings: an emoji typed into a field is kept") {
            LocalSettings.reactions(LocalSettings.store.string(forKey: LocalSettings.reactionsKey) ?? "") == ["👍", "🚀", "👀", "🎉"]
        }
        await wait(until: { fields[1].stringValue == "🚀" })
        check("settings: and the field shows just that one", fields[1].stringValue == "🚀")
    }

    private static func checkSettingsAppearance() {
        let app = NSApplication.shared, before = app.appearance
        defer {
            LocalSettings.store.removeObject(forKey: LocalSettings.appearanceKey)
            app.appearance = before
        }
        for (choice, name) in [(Appearance.dark, NSAppearance.Name.darkAqua), (.light, .aqua)] {
            LocalSettings.store.set(choice.rawValue, forKey: LocalSettings.appearanceKey)
            Appearance.apply()
            check("settings: \(choice.title) appearance", app.appearance?.name == name)
        }
        LocalSettings.store.set(Appearance.automatic.rawValue, forKey: LocalSettings.appearanceKey)
        Appearance.apply()
        check("settings: Automatic follows the system", app.appearance == nil)
    }

    /// Changes Alice's status and photo on the test server, and puts both back whatever the checks say.
    static func checkSettingsLive(_ login: Credentials) async {
        guard let session = try? await Session.open(login, notifier: Notifier())
        else { return check("settings live: the session opens", false) }
        let account = session.account, client = session.client, before = account.profile
        await account.load()
        check("settings live: the profile is read", account.loadError == nil && account.profile == before && before.is24Hour != nil)
        check("settings live: the site says its Raven version", session.site.ravenVersion?.isEmpty == false)

        let status = "Selftest \(UUID().uuidString.prefix(8))"
        await account.save(.status, .init(status))?.value
        let stored = try? await client.profile()
        check("settings live: a value is written", account.errors.isEmpty && stored?.status == status)
        await account.save(.status, before.written)?.value
        let restored = try? await client.profile()
        check("settings live: and put back", restored?.status == before.status)

        let file = picture(width: 64, height: 64)
        defer { try? FileManager.default.removeItem(at: file) }
        await account.setPhoto(from: file).value
        let path = account.profile.imagePath
        var loads = false
        if let path { loads = (try? await client.data(at: path))?.isEmpty == false }
        check("settings live: a photo is uploaded as a public file",
              account.errors.isEmpty && path != before.imagePath && path?.hasPrefix("/files/") == true && loads)
        // Back as it was, and the file of the upload is deleted.
        _ = try? await client.http.post(
            "frappe.client.set_value",
            ["doctype": "Raven User", "name": before.id, "fieldname": ["user_image": before.imagePath ?? ""]])
        if let path, path != before.imagePath {
            let found = try? await client.http.get(
                "frappe.client.get_list", [("doctype", "File"), ("filters", "{\"file_url\": \"\(path)\"}")])
            for row in WireObject.list(found) {
                guard let name = row.string("name") else { continue }
                _ = try? await client.http.post("frappe.client.delete", ["doctype": "File", "name": name])
            }
            let left = try? await client.http.get(
                "frappe.client.get_list", [("doctype", "File"), ("filters", "{\"file_url\": \"\(path)\"}")])
            check("settings live: the test file is deleted", (left as? [Any])?.isEmpty == true)
        }
        let after = try? await client.profile()
        check("settings live: the photo is as before", after?.imagePath == before.imagePath)
        session.stop()
    }
}
#endif
