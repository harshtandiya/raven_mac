#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// Checks and snapshots of the areas, the lists and the columns.
extension SelfTest {
    static func checkAreas() {
        let session = syntheticSession()
        session.show(.workspace("Acme"))
        check("areas: a workspace opens its first channel with nothing unread", session.selectedID == "general")
        session.select("general")
        session.show(.directMessages)
        check("areas: DMs open the newest conversation", session.selectedID == "dm4")
        session.selectNeighbor(1)
        check("areas: ⌥↓ steps through the list", session.selectedID == "dm3")
        session.show(.workspace("Acme"))
        check("areas: a workspace returns to where I was", session.selectedID == "general")
        session.show(.threads)
        check("areas: Threads empties column 3", session.selectedID == nil && session.thread == nil)
        session.go(to: "dm2")
        check("areas: going to a conversation selects its area", session.area == .directMessages && session.selectedID == "dm2")
        session.show(.notifications)
        check("areas: Notifications keeps the conversation", session.area == .notifications && session.selectedID == "dm2")
        check("areas: every area survives a restart", [Area.directMessages, .threads, .notifications, .saved, .workspace("a:b")]
            .allSatisfy { Area(key: $0.key) == $0 })
        session.open("launch")
        check("areas: ⌘K selects the channel's workspace", session.area == .workspace("Side Project"))

        session.mentions = ["general": ["a", "b"], "dm1": ["c"], "launch": ["d"]]
        session.unreadThreads = ["x": 2, "y": 1]
        session.notificationList.seed([notification("n1", "m1", in: "general"), notification("n2", "m2", in: "general", isRead: true)])
        check("counts: DMs count unread messages", session.directMessageCount == 120)
        check("counts: a workspace counts mentions in its channels",
              session.mentionCount(in: "Acme") == 2 && session.mentionCount(in: "Side Project") == 1)
        check("counts: Threads count threads, Notifications the unread ones",
              session.unreadThreadCount == 2 && session.unreadNotificationCount == 1)

        check("join: only a channel I have not joined asks for it",
              session.mustJoin("news") && ["general", "random", "dm1"].allSatisfy { !session.mustJoin($0) })
        check("threads: created only in a conversation I am in",
              session.canCreateThread(in: "general") && !session.canCreateThread(in: "news") && !session.canCreateThread(in: "a-thread"))
        session.threadSummaries["a-thread"] = ThreadSummary(memberIDs: ["u1"], replyCount: 1)
        check("join: a thread I am not in asks for it", session.mustJoin("a-thread"))

        session.handle(.presenceChanged(userID: "u1", isActive: true))
        let wasOnline = session.isOnline("u1")
        session.handle(.presenceChanged(userID: "u1", isActive: false))
        check("presence: follows the live events", wasOnline && !session.isOnline("u1"))
        session.stop()
    }

    static func notification(_ id: String, _ message: String, in channel: String, isRead: Bool = false) -> NotificationItem {
        NotificationItem(
            id: id, kind: .mention, senderID: "u1", createdAt: "2026-12-31 10:00:00", isRead: isRead, messageID: message,
            channelID: channel, preview: "@Alice can you look at this before the meeting?")
    }

    private struct Row: Identifiable, Equatable { var id: String }

    static func checkLists() async {
        var waiting: [CheckedContinuation<[Row], any Error>] = []
        let list = PagedList<Row> { _, _ in try await withCheckedThrowingContinuation { waiting.append($0) } }
        func asked(_ count: Int) async { await wait("lists: request \(count) goes out") { waiting.count == count } }
        list.reload()
        await asked(1)
        list.restart()
        await asked(2)
        waiting[1].resume(returning: [Row(id: "new")])
        waiting[0].resume(returning: [Row(id: "stale")])
        await wait("lists: a stale answer is dropped") { list.items == [Row(id: "new")] && !list.isLoading }
        list.restart()
        await asked(3)
        waiting[2].resume(throwing: RavenError.offline)
        await wait("lists: a failed load says why") { list.error != nil && !list.isLoaded }
        list.retry()
        await asked(4)
        waiting[3].resume(returning: (1...30).map { Row(id: "\($0)") })
        await wait("lists: Try Again recovers") { list.error == nil && list.items.count == 30 && list.hasMore }
        list.loadMore()
        await asked(5)
        list.reload()
        await asked(6)
        waiting[5].resume(returning: (0...29).map { Row(id: "\($0)") })
        waiting[4].resume(returning: [Row(id: "31")])
        await wait("lists: a reload wins over an older page") { list.items.first?.id == "0" && list.items.count == 30 }
        list.loadMore()
        await asked(7)
        waiting[6].resume(returning: [Row(id: "29"), Row(id: "30")])
        await wait("lists: the next page is added without repeats") { list.items.count == 31 && !list.hasMore }

        // A thread as a page: read state, and counts that follow replies.
        let (session, root) = seededSession(client: FakeSite.client())
        FakeSite.answer("get_messages", #"{"messages": [], "has_old_messages": false, "has_new_messages": false}"#)
        session.isWindowActive = true
        session.select("dm1")
        session.show(.threads)
        let item = ThreadItem(id: root.id, root: root, replyCount: 1, isDirectMessage: true)
        session.threadList.seed([item])
        session.unreadThreads[root.id] = 1
        session.threadSummaries[root.id] = ThreadSummary(memberIDs: ["u0", "u1"], replyCount: 1)
        session.openFromList(item)
        check("thread page: the thread alone is on screen", session.selectedID == nil && session.visibleIDs == [root.id])
        session.didSee(reply(10, in: root.id))
        check("thread page: seeing a reply reads the thread", session.unreadThreads[root.id] == nil)
        session.handle(.threadReply(threadID: root.id, parentID: nil, replyCount: 4, lastReplyAt: "2026-12-31 11:00:00"))
        check("thread replies: the line and the row count up",
              session.threadSummaries[root.id]?.replyCount == 4 && session.threadList.items.first?.replyCount == 4)

        // Going to a message.
        session.notificationList.seed([notification("n1", "dm1-3", in: "dm1")])
        session.show(.notifications)
        session.notificationList.seed([notification("n1", "dm1-3", in: "dm1")])
        session.open(session.notificationList.items[0])
        check("reveal: a notification opens its conversation and is read",
              session.selectedID == "dm1" && session.openedRow == "n1" && session.notificationList.items[0].isRead)
        await wait("reveal: and scrolls to the message") { session.reveal?.id == "dm1-3" }
        let count = session.reveal?.count ?? 0
        session.scroll(to: "dm1-3", in: "dm1")
        await wait("reveal: asking again scrolls again") { (session.reveal?.count ?? 0) > count }
        session.scroll(to: "long ago", in: "dm1")
        await wait("reveal: a missing message says so, with the browser") {
            session.notice == "That message was deleted or isn't available." && session.noticeURL != nil
        }
        session.stop()
    }

    // MARK: Columns

    static func realWindow(
        _ session: Session, width: CGFloat, height: CGFloat, appearance: NSAppearance.Name = .aqua, store: UserDefaults = .standard
    ) -> (NSWindow, NSView)? {
        let window = OffscreenWindow(
            contentRect: NSRect(x: -30000, y: -30000, width: width, height: height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // As `.windowStyle(.hiddenTitleBar)` makes the real one.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: MainView(session: session).frame(minWidth: 880, minHeight: 420).defaultAppStorage(store))
        host.sceneBridgingOptions = .all
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFrontRegardless()
        guard window.screen == nil else {
            window.orderOut(nil)
            check("columns: the window stays off screen", false)
            return nil
        }
        return (window, host)
    }

    static func checkColumns() async {
        let (session, root) = seededSession()
        session.select("dm1")
        guard let (window, host) = realWindow(session, width: 1000, height: 700) else { return }
        func pause(_ milliseconds: Int = 700) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        func sidebarItem() -> NSSplitViewItem? {
            views(NSSplitView.self, in: host).compactMap { $0.delegate as? NSSplitViewController }
                .first { $0.splitViewItems.first?.behavior == .sidebar }?.splitViewItems.first
        }
        await wait(until: { sidebarItem() != nil })
        guard let areas = sidebarItem() else { return check("columns: there is a sidebar", false) }
        check("columns: all are there without a thread", !areas.isCollapsed)
        session.openThread(root)
        await wait(until: { areas.isCollapsed })
        check("columns: a thread in a small window folds column 1 away", areas.isCollapsed)
        session.closeThread()
        await wait(until: { !areas.isCollapsed })
        check("columns: and closing it brings column 1 back", !areas.isCollapsed)
        window.setContentSize(NSSize(width: 1400, height: 700))
        await wait(until: { window.contentLayoutRect.width == 1400 })
        session.openThread(root)
        // Negative check: a wide window must keep column 1 open.
        await pause()
        check("columns: a wide window keeps all four", !areas.isCollapsed)
        window.setContentSize(NSSize(width: 1000, height: 700))
        await wait(until: { areas.isCollapsed })
        check("columns: making it smaller folds column 1 away", areas.isCollapsed)
        window.setContentSize(NSSize(width: 1400, height: 700))
        await wait(until: { !areas.isCollapsed })
        check("columns: making it wider brings it back", !areas.isCollapsed)
        session.closeThread()
        // True at once, so there is nothing to wait for: the views need the time to react.
        await pause()
        areas.isCollapsed = true
        await pause()
        session.openThread(root)
        await pause()
        session.closeThread()
        // Negative check: closing the thread must not bring back a manually hidden sidebar.
        await pause()
        check("columns: what I hid stays hidden", areas.isCollapsed)
        window.orderOut(nil)
        session.stop()
    }

    // MARK: Screens

    /// The window as the window server draws it, glass and vibrancy included. Only the test's own window, and only
    /// when that needs no permission prompt.
    static func capture(_ window: NSWindow) -> NSBitmapImageRep? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        // Gone from the SDK, still in the system. The default handle searches every loaded library.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        // Including this window only, and without its shadow.
        let image = unsafeBitCast(symbol, to: Create.self)(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)
        return image.map { NSBitmapImageRep(cgImage: $0.takeRetainedValue()) }
    }

    /// The darkest and lightest points of the labels in column 1, and what most of it looks like.
    private static func shades(_ bitmap: NSBitmapImageRep, width: CGFloat) -> (low: CGFloat, middle: CGFloat, high: CGFloat) {
        let scale = CGFloat(bitmap.pixelsWide) / width
        var all: [CGFloat] = []
        for x in stride(from: Int(16 * scale), to: Int(120 * scale), by: 1) {
            for y in stride(from: Int(50 * scale), to: Int(200 * scale), by: 1) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                all.append((color.redComponent + color.greenComponent + color.blueComponent) / 3)
            }
        }
        all.sort()
        return all.isEmpty ? (0, 0, 0) : (all[0], all[all.count / 2], all[all.count - 1])
    }

    private static func saveCrop(_ bitmap: NSBitmapImageRep, _ window: NSWindow, around x: CGFloat, as name: String) {
        let scale = CGFloat(bitmap.pixelsWide) / window.frame.width
        let part = CGRect(x: (x - 100) * scale, y: 40 * scale, width: 160 * scale, height: 260 * scale)
        guard let image = bitmap.cgImage?.cropping(to: part) else { return check("snapshot \(name)", false) }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: snapshotFolder.appending(path: "shell-\(name).png"))
    }

    static func table(_ column: Int, in host: NSView) -> NSTableView? {
        let tables = views(NSTableView.self, in: host).map { ($0, $0.convert($0.bounds, to: nil).minX) }
        return tables.sorted { $0.1 < $1.1 }.dropFirst(column - 1).first?.0
    }

    /// Controls draw as in the key window. The app never takes the keyboard from anyone.
    static func lookKey(_ window: NSWindow) {
        (window as? OffscreenWindow)?.looksKey = true
        for name in [NSWindow.didBecomeMainNotification, NSWindow.didBecomeKeyNotification] {
            NotificationCenter.default.post(name: name, object: window)
        }
    }

    /// The list as it looks while the keyboard is in it.
    static func focus(column: Int, of window: NSWindow, _ host: NSView) async {
        lookKey(window)
        guard let table = table(column, in: host) else { return check("focused list: there is a table", false) }
        window.makeFirstResponder(table)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        try? await Task.sleep(for: .milliseconds(300))
        let row = table.rowView(atRow: table.selectedRow, makeIfNecessary: false)
        // Nothing else to do it for a window that only looks key.
        row?.isEmphasized = true
        try? await Task.sleep(for: .milliseconds(300))
        check("focused list: the row is drawn emphasized", row?.isEmphasized == true && window.firstResponder === table)
    }

    /// White text on the pale pill cannot be read, so the selected row must still have the label's own color.
    private static func checkPillText(_ bitmap: NSBitmapImageRep, _ window: NSWindow, _ host: NSView, column: Int, _ name: String) {
        guard let table = table(column, in: host), table.selectedRow >= 0 else {
            return check("focused list: \(name) has a selection", false)
        }
        let row = table.convert(table.rect(ofRow: table.selectedRow), to: nil)
        let scale = CGFloat(bitmap.pixelsWide) / window.frame.width
        var levels: [CGFloat] = []
        // Where the text is: right of the icon or avatar, left of the badge or time.
        let text: ClosedRange<CGFloat> = column == 1 ? 34...70 : 64...120
        for x in stride(from: Int((row.minX + text.lowerBound) * scale), to: Int((row.minX + text.upperBound) * scale), by: 1) {
            for y in stride(from: Int((window.frame.height - row.maxY + 4) * scale), to: Int((window.frame.height - row.minY - 4) * scale), by: 1) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                levels.append((color.redComponent + color.greenComponent + color.blueComponent) / 3)
            }
        }
        levels.sort()
        guard let low = levels.first, let high = levels.last else { return check("focused list: \(name) row is in the picture", false) }
        let pill = levels[levels.count / 2]
        print("      focused \(name): pill \(pill), darkest \(low), lightest \(high)")
        check("focused list: \(name) text stands out in the label's color", pill > 0.6 ? low < 0.35 : high > 0.7)
    }

    /// A small picture for a workspace, made here.
    static func logo() -> Data {
        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSGradient(colors: [.systemOrange, .systemPink])?.draw(in: rect, angle: 45)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 16, dy: 16)).fill()
            return true
        }
        return image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) ?? Data()
    }

    /// A session with something in every list, and no server.
    static func filledSession() -> (Session, root: Message, threads: [ThreadItem]) {
        let session = syntheticSession()
        func say(_ number: Int, in channel: String, by author: String, _ text: String) -> Message {
            Message(
                id: "\(channel)-\(number)", channelID: channel, authorID: author, html: "<p>\(text)</p>", plainText: text,
                createdAt: String(format: "2026-12-31 09:%02d:00.000000", number))
        }
        var general = [
            say(1, in: "general", by: "u1", "Good morning. The build from last night is green."),
            say(2, in: "general", by: "u2", "Which database should we use for the search index? I would like to decide before Friday, so the work can start next week."),
            say(3, in: "general", by: "u0", "Let us talk about it in the thread."),
            say(4, in: "general", by: "u3", "I will bring the numbers."),
        ]
        general[1].isThread = true
        general[2].reactions = [Reaction(value: "👍", key: "👍", userIDs: ["u1", "u0"])]
        session.seed(general, in: "general")
        let root = general[1]
        session.seed(
            [
                say(10, in: root.id, by: "u1", "SQLite with FTS5 is enough for our size."),
                say(11, in: root.id, by: "u0", "Agreed. We can move later if we have to."),
                say(12, in: root.id, by: "u3", "I will write it down."),
            ], in: root.id)
        for (id, preview, sender) in [
            ("dm1", "It is green now. Can you check?", "u1"), ("dm2", "Any time.", "u0"),
            ("dm3", "See you on Monday", "u3"), ("dm4", "प्रिया: ठीक है, भेज दीजिए", "u4"),
        ] {
            session.channels[id]?.lastMessagePreview = preview
            session.channels[id]?.lastMessageSenderID = sender
        }
        session.workspaces = [
            Workspace(id: "Acme", name: "Acme", logoPath: "/files/selftest-logo.png"),
            Workspace(id: "Side Project", name: "Side Project"),
            Workspace(id: "long", name: "The Very Long Name of the Research Department"),
            Workspace(id: "design-hi", name: "डिज़ाइन टीम"),
        ]
        session.joinableWorkspaces = [Workspace(id: "Book Club", name: "Book Club")]
        session.pinnedIDs = ["general"]
        session.memberIDs["general"] = ["u1", "u2", "u3", "u4"]
        session.mentions = ["general": ["x"]]
        session.onlineIDs = ["u0", "u1", "u3"]
        session.threadSummaries[root.id] = ThreadSummary(memberIDs: ["u1", "u0", "u3"], replyCount: 3)
        var other = say(20, in: "design", by: "u3", "New icons are ready for review")
        other.isThread = true
        session.threadSummaries[other.id] = ThreadSummary(memberIDs: ["u3", "u2"], replyCount: 1)
        let threads = [
            ThreadItem(id: root.id, root: root, lastReplyAt: "2026-12-31 09:12:00", replyCount: 3),
            ThreadItem(id: other.id, root: other, lastReplyAt: "2026-12-30 17:02:00", replyCount: 1),
        ]
        session.unreadThreads = [other.id: 1]
        return (session, root, threads)
    }

    /// Every scene in both looks, with the checks that need a picture.
    static func takeScreens() async {
        for scene in share(UIScene.all) {
            for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                guard let stage = await scene.make(scene.size, appearance) else { check("snapshot \(scene.name)", false); continue }
                defer { stage.end() }
                guard let bitmap = await UIScene.picture(stage) else { check("snapshot \(scene.name)", false); continue }
                save(bitmap, as: "\(scene.name)-\(suffix)")
                checkScreen(scene.name, suffix, appearance, stage, bitmap)
            }
        }
    }

    private static func checkScreen(
        _ name: String, _ suffix: String, _ appearance: NSAppearance.Name, _ stage: UIScene.Stage, _ bitmap: NSBitmapImageRep
    ) {
        let (window, host) = (stage.window, stage.host)
        // Close up: where column 2 meets the card.
        if name == "channel" { saveCrop(bitmap, window, around: listEdge(host), as: "edge-\(suffix)") }
        if let column = ["focused-areas": 1, "focused-list": 2][name] {
            checkPillText(bitmap, window, host, column: column, "\(name) \(suffix)")
        }
        if name == "channel-thread" {
            let (low, middle, high) = shades(bitmap, width: window.frame.width)
            print("      column 1 \(suffix): shades \(low) \(middle) \(high)")
            check("columns: column 1 text is \(suffix == "dark" ? "light on dark" : "dark on light")",
                  suffix == "dark" ? middle < 0.3 && high > 0.5 : middle > 0.8 && low < 0.7)
        }
        check("screens: \(name) has the appearance asked for",
              window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == appearance)
    }

    static func sampleNotifications() -> [NotificationItem] {
        [
            notification("n1", "general-4", in: "general"),
            NotificationItem(
                id: "n2", kind: .reaction("🎉"), senderID: "u3", createdAt: "2026-12-30 18:00:00", isRead: true,
                messageID: "general-3", channelID: "general", preview: "Let us talk about it in the thread."),
            NotificationItem(
                id: "n3", kind: .reaction(""), senderID: "u2", createdAt: "2026-12-29 11:00:00", isRead: true,
                messageID: "dm1-1", channelID: "dm1", preview: "It is green now."),
        ]
    }

    // MARK: Live server

    /// A call the app has no use for, to set up and remove test data.
    private static func post(_ method: String, _ body: [String: Any], as session: Session) async -> Any? {
        let login = session.credentials
        var request = URLRequest(url: login.siteURL.appending(path: "api/method/\(method)"))
        request.httpMethod = "POST"
        request.setValue("token \(login.apiKey):\(login.apiSecret)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] ?? [:] as [String: Any]
    }

    /// A new thread from both sides, then leaving and joining. Removes what it made.
    static func checkThreadsLive(_ aliceLogin: Credentials, _ bobLogin: Credentials, room: String) async {
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier()) else { return check("both open again", false) }
        for session in [alice, bob] {
            session.start()
            session.isWindowActive = true
            session.go(to: room)
        }
        defer { [alice, bob].forEach { $0.stop() } }
        await wait("live: the channel loads") { alice.windows[room]?.isLoaded == true && bob.windows[room]?.isLoaded == true }
        try? await Task.sleep(for: .seconds(2))
        func find(_ id: String, _ session: Session, in channel: String) -> Message? {
            session.items(in: channel).first { $0.message.id == id }?.message
        }
        func say(_ text: String, _ session: Session, in id: String) {
            session.drafts[id] = .init(text: "selftest \(text)")
            session.send(in: id)
        }
        func has(_ text: String, _ session: Session, in id: String) -> Bool {
            session.items(in: id).contains { $0.message.plainText == "selftest \(text)" && $0.state == .sent }
        }

        var online: Set<String> = []
        for _ in 0..<50 where !online.contains(alice.me.id) {
            try? await Task.sleep(for: .milliseconds(100))
            online = (try? await bob.client.activeUserIDs()) ?? online
        }
        check("live: an active window shows me as online", online.contains(alice.me.id) && alice.isOnline(alice.me.id))

        guard let sent = try? await bob.client.send(html: "<p>selftest thread root</p>", to: room) else {
            return check("bob can write", false)
        }
        let id = sent.id
        await wait("live: the first message arrives") { find(id, alice, in: room) != nil }
        guard let root = find(id, alice, in: room) else { return }
        alice.createThread(on: root)
        await wait("live: a thread is created and opens beside the channel") {
            alice.thread?.id == id && alice.selectedID == room && alice.windows[id]?.isLoaded == true
        }
        await wait("live: the other side sees that the message has a thread") { find(id, bob, in: room)?.isThread == true }
        if let copy = find(id, bob, in: room) { bob.openThread(copy) }
        await wait("live: bob opens it") { bob.windows[id]?.isLoaded == true }
        try? await Task.sleep(for: .seconds(2))
        say("from alice", alice, in: id)
        await wait("live: a reply arrives") { has("from alice", bob, in: id) }
        say("from bob", bob, in: id)
        await wait("live: and one back") { has("from bob", alice, in: id) }
        await wait("live: the first message counts both replies") {
            alice.threadSummaries[id]?.replyCount == 2 && bob.threadSummaries[id]?.replyCount == 2
        }
        check("live: both are in the thread",
              alice.threadSummaries[id].map { Set($0.memberIDs).isSuperset(of: [alice.me.id, bob.me.id]) } == true)

        bob.closeThread()
        say("while away", alice, in: id)
        await wait("live: a reply to a closed thread makes it unread") { bob.unreadThreads[id] != nil }
        let away = alice.items(in: id).last { $0.message.plainText == "selftest while away" }?.message.id ?? ""
        await wait("live: and notifies bob, not alice") {
            bob.notifier.postedIDs.contains(away) && !alice.notifier.postedIDs.contains(away)
        }
        func mute(_ isMuted: Bool) async -> Bool {
            await post("raven.api.raven_channel_member.set_channel_muted", ["channel_id": id, "muted": isMuted], as: bob) != nil
        }
        let isMuted = await mute(true), posted = bob.notifier.postedIDs, count = bob.unreadThreads[id] ?? 0
        say("while muted", alice, in: id)
        await wait("live: a muted thread still counts") { bob.unreadThreads[id] ?? 0 > count }
        try? await Task.sleep(for: .seconds(1))
        check("live: but does not notify", isMuted && bob.notifier.postedIDs == posted)
        check("live: bob unmutes it", await mute(false))
        bob.show(.threads)
        await wait("live: the Threads list has it") { bob.threadList.items.contains { $0.id == id } }
        if let item = bob.threadList.items.first(where: { $0.id == id }) { bob.openFromList(item) }
        await wait("live: its page loads") { has("while away", bob, in: id) }
        check("live: the page is the thread alone", bob.selectedID == nil && bob.visibleIDs == [id])
        if let newest = bob.windows[id]?.items.last?.message { bob.didSee(newest) }
        check("live: seeing it reads it", bob.unreadThreads[id] == nil)
        bob.flushReads()
        var left = true
        for _ in 0..<50 where left {
            try? await Task.sleep(for: .milliseconds(100))
            if let found = try? await bob.client.unreadThreads() { left = found[id] != nil }
        }
        check("live: and on the server", !left)

        bob.leave(id)
        await wait("live: leaving a thread asks to join") { bob.mustJoin(id) }
        bob.join(id)
        await wait("live: and joining gives the composer back") { !bob.mustJoin(id) }

        // A channel of its own, so no one's membership changes elsewhere.
        let workspace = alice.channels[room]?.workspace ?? ""
        let made = await post("frappe.client.insert", ["doc": [
            "doctype": "Raven Channel", "channel_name": "selftest-\(UUID().uuidString.prefix(8).lowercased())",
            "type": "Public", "workspace": workspace,
        ]], as: alice)
        if let channel = (made as? [String: Any])?["name"] as? String {
            await bob.refreshChannels()
            check("live: a public channel I am not in asks to join", bob.channels[channel] != nil && bob.mustJoin(channel))
            bob.go(to: channel)
            bob.join(channel)
            await wait("live: joining it") {
                bob.channels[channel]?.isMember == true && !bob.mustJoin(channel) && bob.busyIDs.isEmpty
            }
            bob.leave(channel)
            await wait("live: and leaving it") { bob.channels[channel]?.isMember == false && bob.mustJoin(channel) }
            let removed = await post("frappe.client.delete", ["doctype": "Raven Channel", "name": channel], as: alice)
            check("live: the test channel is removed", removed != nil)
        } else {
            check("live: a test channel can be made", false)
        }
        // Deleting the first message takes its thread and the replies with it.
        await delete([id], as: bob)
    }
}
#endif
