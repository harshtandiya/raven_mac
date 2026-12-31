#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// Checks that need the app target. `RAVEN_SELFTEST=1` runs them, plus snapshots of the views, and exits.
/// `RAVEN_SELFTEST=live` runs two real sessions against the test server. No window ever appears.
enum SelfTest {
    private static var failures = 0
    private static var snapshotFolder: URL {
        let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let isSandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
        return isSandboxed ? .temporaryDirectory : repo.appending(path: ".local/snapshots")
    }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let isLive = ProcessInfo.processInfo.environment["RAVEN_SELFTEST"] == "live"
        Task {
            if isLive {
                await checkLive()
            } else {
                checkWindow()
                checkSends()
                checkUnreadAndNotifications()
                checkOrdering()
                await takeSnapshots()
            }
            print(failures == 0 ? "All checks passed" : "\(failures) checks FAILED")
            exit(failures == 0 ? 0 : 1)
        }
        RunLoop.main.run()
        exit(1)
    }

    private static func check(_ name: String, _ isTrue: Bool) {
        print(isTrue ? "ok    \(name)" : "FAIL  \(name)")
        if !isTrue { failures += 1 }
    }

    // MARK: Logic

    private static func message(_ number: Int, by author: String = "bob", _ text: String? = nil) -> Message {
        Message(
            id: "m\(number)", channelID: "general", authorID: author, html: "<p>\(text ?? "Message \(number)")</p>",
            plainText: text ?? "Message \(number)", createdAt: String(format: "2026-12-31 10:%02d:%02d.000000", number / 60, number % 60)
        )
    }

    private static func page(_ range: ClosedRange<Int>) -> [Message] { range.map { message($0) } }

    private static func loaded(_ range: ClosedRange<Int>, hasOlder: Bool = true) -> ChannelWindow {
        var window = ChannelWindow()
        _ = window.beginLoad()
        window.finishLoad(page(range), hasOlder: hasOlder)
        return window
    }

    private static func checkWindow() {
        func ids(_ window: ChannelWindow) -> [String] { window.items.map(\.id) }

        var window = loaded(1...3)
        window.apply(.messageCreated(message(4)))
        window.apply(.messageCreated(message(4)))
        check("a live message shows once", ids(window) == ["m1", "m2", "m3", "m4"])

        window = loaded(1...3)
        _ = window.beginLoad()
        window.apply(.messageCreated(message(9)))
        check("a live message after a reconnect does not hide the gap", !window.overlaps(page(7...9)))
        check("the gap is closed when a known message turns up", window.overlaps(page(3...9)))
        window.finishLoad(page(3...9), hasOlder: true)
        check("gap filled in order", ids(window) == (1...9).map { "m\($0)" })

        window = loaded(1...3)
        _ = window.beginLoad()
        window.finishLoad(page(50...60), hasOlder: true)
        check("a gap too large replaces the window", ids(window) == (50...60).map { "m\($0)" } && window.hasOlder)

        window = loaded(1...5)
        _ = window.beginLoad()
        window.finishLoad(page(2...3) + page(5...6), hasOlder: true)
        check("a message deleted while offline goes away", ids(window) == ["m1", "m2", "m3", "m5", "m6"])

        window = loaded(1...3)
        _ = window.beginLoad()
        window.apply(.messageDeleted(channelID: "general", messageID: "m2"))
        window.apply(.messageCreated(message(4)))
        window.finishLoad(page(1...3), hasOlder: false)
        check("events during a load win over the older page", ids(window) == ["m1", "m3", "m4"])

        window = loaded(1...3)
        _ = window.beginLoad()
        window.failLoad("offline")
        window.apply(.messageCreated(message(9)))
        _ = window.beginLoad()
        check("a failed refresh remembers the gap", !window.overlaps(page(8...9)))

        window = loaded(5...6)
        window.prepend(MessagePage(messages: page(3...5), hasOlder: false), before: "m5")
        window.prepend(MessagePage(messages: page(1...2), hasOlder: true), before: "m5")
        check("older pages join once, late ones are ignored", ids(window) == ["m3", "m4", "m5", "m6"] && !window.hasOlder)

        window.apply(.messageEdited(MessageEdit(
            channelID: "general", messageID: "m5", html: "<p>new</p>", plainText: "new", isEdited: true, isThread: false, reactions: []
        )))
        window.apply(.reactionsChanged(channelID: "general", messageID: "m5", reactions: [Reaction(value: "👍", key: "👍", userIDs: ["bob"])]))
        let patched = window.items[2].message
        check("edits and reactions patch in place", patched.plainText == "new" && patched.isEdited && patched.reactions.count == 1)
    }

    private static func checkSends() {
        let mine = message(4, by: "alice", "hello  there")
        var local = mine
        local.id = "local 1"

        var window = loaded(1...3)
        window.apply(.messageCreated(mine))
        window.confirm(mine, rowID: "local 1")
        check("echo before answer: one row, id of the local send", window.items.map(\.id) == ["m1", "m2", "m3", "local 1"])

        window = loaded(1...3)
        window.confirm(mine, rowID: "local 1")
        window.apply(.messageCreated(mine))
        check("answer before echo: one row", window.items.map(\.id) == ["m1", "m2", "m3", "local 1"])

        _ = window.beginLoad()
        window.finishLoad(page(2...3) + [mine], hasOlder: true)
        check("a refresh keeps the row id", window.items.map(\.id) == ["m1", "m2", "m3", "local 1"])

        var pending = PendingSend(item: TranscriptItem(message: local, state: .sending, id: local.id), sentAfter: message(3).createdAt)
        let answers = [message(2, by: "alice", "hello there"), message(4, by: "bob", "hello there"), message(5, by: "alice", "hello\nthere")]
        check("a send that never started matches nothing", pending.match(in: answers, claimed: []) == nil)
        pending.wasAttempted = true
        check("a lost answer is found: by me, newer, same text", pending.match(in: answers, claimed: [])?.id == "m5")
        check("a message of another send is not taken", pending.match(in: answers, claimed: ["m5"]) == nil)
    }

    private static func checkUnreadAndNotifications() {
        let room = Channel(id: "general", name: "general")
        let direct = Channel(id: "dm", name: "Bob", isDirectMessage: true, peerID: "bob")
        var muted = direct
        muted.id = "muted"
        muted.isMuted = true
        var foreign = room
        foreign.isMember = false
        func activity(_ kind: ChannelActivity.Kind = .newMessage, by sender: String = "bob", isThread: Bool = false) -> ChannelActivity {
            ChannelActivity(channelID: "x", kind: kind, senderID: sender, isDirectMessage: false, at: "2026-12-31 10:00", preview: nil, isThread: isThread)
        }
        func adds(_ activity: ChannelActivity, _ channel: Channel, isReading: Bool = false, readUpTo: String? = nil) -> Bool {
            ChatLogic.addsUnread(activity, channel: channel, me: "alice", isReading: isReading, readUpTo: readUpTo)
        }
        func notifies(_ activity: ChannelActivity, _ channel: Channel, isReading: Bool = false) -> Bool {
            ChatLogic.notifies(activity, channel: channel, me: "alice", isReading: isReading)
        }
        check("unread: from someone else", adds(activity(), room))
        check("unread: not from me, threads, edits, foreign channels", !adds(activity(by: "alice"), room)
            && !adds(activity(isThread: true), room) && !adds(activity(.edited), room) && !adds(activity(), foreign))
        check("unread: not while reading or already read", !adds(activity(), room, isReading: true)
            && !adds(activity(), room, readUpTo: "2026-12-31 10:00"))
        check("notify: a DM from someone else", notifies(activity(), direct))
        check("notify: not from me, muted, open, edited, or a channel", !notifies(activity(by: "alice"), direct)
            && !notifies(activity(), muted) && !notifies(activity(), direct, isReading: true)
            && !notifies(activity(.edited), direct) && !notifies(activity(), room))
        check("badge: DMs and mentions, no double count", ChatLogic.badge(
            unread: ["general": 7, "dm": 2, "muted": 4],
            mentions: ["general": ["a"], "dm": ["b"], "some thread": ["c"]],
            channels: ["general": room, "dm": direct, "muted": muted]
        ) == 4)

        var items = loaded(1...4).items
        items.append(TranscriptItem(message: message(5, by: "alice"), id: "m5"))
        check("divider above the 2nd message from others", ChatLogic.firstUnread(in: items, count: 2, me: "alice") == "m3")
        check("divider at the top when more is unread than loaded", ChatLogic.firstUnread(in: items, count: 20, me: "alice") == "m1")
        check("no divider without unread", ChatLogic.firstUnread(in: items, count: 0, me: "alice") == nil)
        check("unread left after seeing a message", ChatLogic.unread(after: message(2).createdAt, in: items, me: "alice") == 2)
    }

    private static func checkOrdering() {
        let names = ["Design Reviews", "general", "New Design", "Bob Tester", "Zoë Quinn", "redesign"]
        let channels = names.enumerated().map { Channel(id: "c\($0.offset)", name: $0.element, lastMessageAt: "2026-12-3\($0.offset)") }
        func rank(_ query: String, unread: [String: Int] = [:]) -> [String] {
            ChatLogic.rank(query, channels, unread: unread, name: \.name).map(\.name)
        }
        check("switcher: prefix, word prefix, substring", rank("des") == ["Design Reviews", "New Design", "redesign"])
        check("switcher: several words, accents, # and @", rank("te bo") == ["Bob Tester"] && rank("zoe") == ["Zoë Quinn"] && rank("#gen") == ["general"])
        check("switcher: empty shows unread, then recent", rank("", unread: ["c1": 1]).prefix(2) == ["general", "redesign"])
        check("switcher: no match", rank("xyz").isEmpty)

        let list = [
            Channel(id: "1", name: "zebra", workspace: "Acme"), Channel(id: "2", name: "apple", workspace: "Acme"),
            Channel(id: "3", name: "closed", workspace: "Acme", isMember: false),
            Channel(id: "4", name: "old", isDirectMessage: true, lastMessageAt: "2026-01"),
            Channel(id: "5", name: "new", isDirectMessage: true, lastMessageAt: "2026-02"),
        ]
        check("sidebar order", ChatLogic.sections(list, name: \.name).map { $0.channels.map(\.name) } == [["apple", "zebra"], ["new", "old"], ["closed"]])
    }

    // MARK: Snapshots

    private static func syntheticSession() -> Session {
        let people = ["Alice Tester", "Bob Builder", "Carol Danvers", "प्रिया शर्मा", "Maximiliane Featherstonehaugh-Cholmondeley"]
        let users = people.enumerated().map { User(id: "u\($0.offset)", fullName: $0.element) }
        let channels = [
            Channel(id: "general", name: "general", workspace: "Acme", about: "Everything and anything", lastMessageAt: "2026-12-31 10"),
            Channel(id: "design", name: "design", kind: .private, workspace: "Acme", lastMessageAt: "2026-12-31 09"),
            Channel(id: "random", name: "random", kind: .open, workspace: "Acme", isMuted: true),
            Channel(id: "launch", name: "launch-planning-for-the-very-big-release", workspace: "Side Project"),
            Channel(id: "news", name: "company-news", workspace: "Acme", isMember: false),
        ] + (1...4).map {
            Channel(id: "dm\($0)", name: "dm", isDirectMessage: true, peerID: "u\($0)", isMuted: $0 == 3, lastMessageAt: "2026-12-31 0\($0)")
        }
        return Session(
            credentials: Credentials(siteURL: URL(string: "https://chat.example.com")!, apiKey: "", apiSecret: ""),
            site: SiteInfo(siteName: "chat.example.com", timeZone: .gmt), me: users[0], users: users, channels: channels,
            unread: ["design": 3, "dm2": 120, "random": 9], notifier: Notifier()
        )
    }

    private static func takeSnapshots() async {
        let session = syntheticSession()
        let general = "general"
        await snapshot("login", LoginView(message: nil) { _ in }, width: 640, height: 560)
        await snapshot("login-error", LoginView(message: "The site no longer accepts your key. Please log in again.") { _ in }, width: 640, height: 560)
        await snapshot("sidebar", SidebarView(session: session), width: 230, height: 480)
        await snapshot("switcher", QuickSwitcher(session: session).padding(40), width: 540, height: 480)
        await snapshot("switcher-query", QuickSwitcher(session: session, query: "des").padding(40), width: 540, height: 200)

        let composer = ComposerView(session: session, channelID: general)
        await snapshot("composer-empty", composer, width: 560, height: 70)
        session.drafts[general] = .init(
            text: "First line\nA second line that is long enough to wrap around when the window is not very wide at all, नमस्ते दुनिया",
            replyTo: message(1, by: "u1", "Which database should we use for the search index?")
        )
        await snapshot("composer-reply", composer, width: 560, height: 160)
        session.show(notice: "Couldn't react. Can't reach the site.")
        await snapshot("status-bar", StatusBar(session: session), width: 560, height: 40)
        await checkInput()
    }

    private static func offscreenWindow(_ view: some View, width: CGFloat, height: CGFloat, appearance: NSAppearance.Name = .aqua) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: view.frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor)))
        host.sceneBridgingOptions = .all
        window.contentView = host
        window.layoutIfNeeded()
        return window
    }

    private static func snapshot(_ name: String, _ view: some View, width: CGFloat, height: CGFloat, showsTitleBar: Bool = false) async {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let window = offscreenWindow(view, width: width, height: height, appearance: appearance)
            // Lists fill their rows on the next turns of the run loop.
            try? await Task.sleep(for: .milliseconds(150))
            // The frame view, so the toolbar and title are in the picture as well.
            guard let frame = window.contentView?.superview,
                  let content = showsTitleBar ? frame : window.contentView,
                  let bitmap = NSBitmapImageRep(
                      bitmapDataPlanes: nil, pixelsWide: Int(width) * 2, pixelsHigh: Int(content.bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                  ) else { return check("snapshot \(name)", false) }
            bitmap.size = content.bounds.size
            content.cacheDisplay(in: content.bounds, to: bitmap)
            let file = snapshotFolder.appending(path: "shell-\(name)-\(suffix).png")
            do {
                try FileManager.default.createDirectory(at: snapshotFolder, withIntermediateDirectories: true)
                try bitmap.representation(using: .png, properties: [:])?.write(to: file)
            } catch { check("snapshot \(name): \(error)", false) }
        }
    }

    // MARK: Keyboard

    private static func textView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        return view as? NSTextView ?? view.subviews.lazy.compactMap(textView).first
    }

    /// Feeds commands to a real text view the way AppKit does after the input method had its turn.
    private static func checkInput() async {
        var text = ""
        var commands: [Selector] = []
        let view = ChatTextView(text: Binding { text } set: { text = $0 }, placeholder: "") { commands.append($0); return true }
        let window = offscreenWindow(view, width: 300, height: 100)
        guard let input = textView(in: window.contentView) else { return check("composer has a text view", false) }

        func press(_ flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
            )!
            NSApp.postEvent(event, atStart: true)
            // Makes it the current event, which is where the Shift key is read from.
            _ = NSApp.nextEvent(matching: .keyDown, until: nil, inMode: .default, dequeue: true)
            input.doCommand(by: #selector(NSResponder.insertNewline))
        }
        input.insertText("hello", replacementRange: NSRange(location: NSNotFound, length: 0))
        press()
        check("Return sends", text == "hello" && commands == [#selector(NSResponder.insertNewline)])
        press(.shift)
        check("Shift-Return makes a new line", text == "hello\n" && commands.count == 1)
    }

    // MARK: Live server

    private static func wait(_ name: String, _ isTrue: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(15)
        while !isTrue(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        check(name, isTrue())
    }

    private static func checkLive() async {
        guard let aliceLogin = TestMode.credentials(for: "alice"), let bobLogin = TestMode.credentials(for: "bob") else {
            return check("RAVEN_TEST_SERVER or RAVEN_TEST_JSON is set", false)
        }
        let bobNotifier = Notifier(), aliceNotifier = Notifier()
        guard let alice = try? await Session.open(aliceLogin, notifier: aliceNotifier),
              let bob = try? await Session.open(bobLogin, notifier: bobNotifier),
              let dm = alice.channels.values.first(where: { $0.isDirectMessage && $0.peerID == bob.me.id })?.id,
              let room = alice.channels.values.first(where: { !$0.isDirectMessage && $0.isMember && bob.channels[$0.id]?.isMember == true })?.id
        else { return check("both sessions open and share a DM and a channel", false) }
        alice.start()
        bob.start()
        alice.select(dm)
        bob.select(dm)
        await wait("the DM loads") { alice.windows[dm]?.isLoaded == true && bob.windows[dm]?.isLoaded == true }
        // Subscriptions have no confirmation.
        try? await Task.sleep(for: .seconds(2))

        let text = "selftest <b>&amp;</b> नमस्ते https://example.com\n\(UUID().uuidString)"
        func copies(_ session: Session) -> [TranscriptItem] {
            session.items(in: dm).filter { $0.message.plainText.contains(text.suffix(36)) }
        }
        let unreadBefore = bob.unread[dm] ?? 0, aliceUnread = alice.unread[dm]
        alice.drafts[dm] = .init(text: "  \(text)\n")
        alice.send()
        let rowID = copies(alice).first?.id
        check("the message shows at once and the composer is empty", copies(alice).count == 1 && alice.drafts[dm] == nil)
        var mostCopies = 1
        await wait("it gets confirmed") {
            mostCopies = max(mostCopies, copies(alice).count)
            return copies(alice).first?.state == .sent && !bobNotifier.postedIDs.isEmpty && !copies(bob).isEmpty
        }
        check("never twice, and the row keeps its id", mostCopies == 1 && copies(alice).map(\.id) == [rowID])
        check("bob gets it once, as plain text", copies(bob).count == 1)
        check("bob: one notification, unread goes up", bobNotifier.postedIDs.count == 1 && bob.unread[dm] == unreadBefore + 1)
        check("bob: divider above it", bob.firstUnreadID == copies(bob).first?.id || unreadBefore > 0)
        check("alice: no unread, no notification", alice.unread[dm] == aliceUnread && aliceNotifier.postedIDs.isEmpty)

        guard let received = copies(bob).first?.message else { return }
        bob.didSee(received)
        check("seeing it clears the count at once", bob.unread[dm] == nil)
        bob.flushReads()
        try? await Task.sleep(for: .seconds(1))
        let counts = try? await bob.client.unreadCounts()
        check("the server agrees", counts?[dm] == nil && bob.unread[dm] == nil)

        bob.react(to: received, with: "🎉")
        await wait("a reaction reaches alice") { copies(alice).first?.message.reactions.first?.value == "🎉" }

        let mention = "<p><span class=\"mention\" data-type=\"userMention\" data-id=\"\(alice.me.id)\" data-label=\"Alice\">@Alice</span> selftest</p>"
        _ = try? await bob.client.send(html: mention, to: room)
        await wait("a mention elsewhere notifies alice once") { aliceNotifier.postedIDs.count == 1 && alice.mentions[room]?.count == 1 }
        alice.select(room)
        await wait("the channel loads") { alice.windows[room]?.isLoaded == true }
        if let newest = alice.windows[room]?.items.last?.message { alice.didSee(newest) }
        check("reading it clears the mention", alice.mentions[room] == nil && alice.unread[room] == nil)
        alice.flushReads()

        if let root = alice.windows[room]?.items.last(where: { $0.message.isThread })?.message {
            alice.openThread(root)
            await wait("a thread loads") { alice.windows[root.id]?.isLoaded == true }
            check("a thread has replies of its own", alice.windows[root.id]?.items.isEmpty == false)
            alice.closeThread()
            check("back shows the channel", alice.openID == room)
        }
        await snapshot("main", MainView(session: alice), width: 900, height: 560, showsTitleBar: true)
        alice.stop()
        bob.stop()
        try? await Task.sleep(for: .milliseconds(300))
    }
}
#endif
