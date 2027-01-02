#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// Checks that need the app target, run by `scripts/check.sh`. `RAVEN_SELFTEST=1` runs the checks, `=screens` draws
/// every scene, `=live` runs two real sessions against the test server, `=transcript` checks the message list.
/// Each run has a time limit (`Watchdog`). No window ever appears.
enum SelfTest {
    private static var failures = 0
    private static var count = 0
    /// A `ui.sh` run borrows the helpers, and only wants to hear about what failed.
    static var isQuiet = false
    static var snapshotFolder: URL {
        let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let isSandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
        return isSandboxed ? .temporaryDirectory : repo.appending(path: ".local/snapshots")
    }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Watchdog.start()
        let mode = ProcessInfo.processInfo.environment["RAVEN_SELFTEST"]
        Task {
            switch mode {
            case "live":
                await checkLive()
            case "screens":
                // Its own run: every scene takes a second, and one run has a time limit.
                await takeScreens()
            case "transcript":
                failures = await TranscriptCheck.run(snapshots: snapshotFolder)
                await checkReactionCard()
            default:
                await run(groups)
            }
            print(failures == 0 ? "All checks passed" : "\(failures) checks FAILED")
            exit(failures == 0 ? 0 : 1)
        }
        RunLoop.main.run()
        exit(1)
    }

    /// Every group of checks, in the order they run. `scripts/check.sh --only` reads the names here.
    private static var groups: [(name: String, run: () async -> Void)] {[
        ("checkWindow", checkWindow),
        ("checkSends", checkSends),
        ("checkUnreadAndNotifications", checkUnreadAndNotifications),
        ("checkNotifications", checkNotifications),
        ("checkOrdering", checkOrdering),
        ("checkThreads", checkThreads),
        ("checkThreadViews", checkThreadViews),
        ("checkNewThread", checkNewThread),
        ("checkGifs", checkGifs),
        ("checkAreas", checkAreas),
        ("checkUnread", checkUnread),
        ("checkLists", checkLists),
        ("checkColumns", checkColumns),
        ("checkStateFixes", checkStateFixes),
        ("checkFocusAndColumns", checkFocusAndColumns),
        ("checkSidebar", checkSidebar),
        ("checkListLooks", checkListLooks),
        ("checkWrappedDraft", checkWrappedDraft),
        ("checkRealWindow", checkRealWindow),
        ("checkInput", checkInput),
        ("checkFiles", checkFiles),
        ("checkAttachments", checkAttachments),
        ("checkMentions", checkMentions),
        ("checkEdit", checkEdit),
        ("checkMessages", checkMessages),
        ("checkGIF", checkGIF),
        ("checkPanePolish", checkPanePolish),
        ("checkNewChannel", checkNewChannel),
        ("checkNewWorkspace", checkNewWorkspace),
        ("checkSettings", checkSettings),
        ("checkBrowserLogin", checkBrowserLogin),
        ("checkOpenAtLogin", checkOpenAtLogin),
        ("checkUpdates", checkUpdates),
        ("checkTyping", checkTyping),
        ("checkThreadReplies", checkThreadReplies),
        ("checkSearch", checkSearch),
        ("checkSearchField", checkSearchField),
        ("checkAvatarCache", checkAvatarCache),
        ("checkPolls", checkPolls),
        ("checkLinks", checkLinks),
        ("checkReactionPicker", checkReactionPicker),
        ("checkHover", checkPartHover),
        ("checkMenus", checkMenus),
        ("checkUserMenu", checkUserMenu),
        ("checkMute", checkMute),
        ("checkMessageActions", checkMessageActions),
        ("checkForwardPin", checkForwardPin),
        ("checkSmallFixes", checkSmallFixes),
        ("checkChannelDetails", checkChannelDetails),
        ("checkLater", checkLater),
        ("checkMedia", checkMedia),
        ("checkVoiceComposer", checkVoiceComposer),
        ("checkFormatting", checkFormatting),
        ("checkRecorder", checkRecorder),
    ]}

    /// `RAVEN_ONLY=settings,unread` leaves only the groups whose name has one of those words in it.
    private static func run(_ groups: [(name: String, run: () async -> Void)]) async {
        let only = ProcessInfo.processInfo.environment["RAVEN_ONLY"]?.lowercased().split(separator: ",") ?? []
        let before = count
        for group in share(groups) where only.isEmpty || only.contains(where: { group.name.lowercased().contains($0) }) {
            let start = Date.now
            await group.run()
            print("time  \(group.name) \(Int(Date.now.timeIntervalSince(start).rounded())) s")
        }
        if count == before { check("something ran, of: \(groups.map(\.name).joined(separator: " "))", false) }
    }

    /// `RAVEN_SHARE=0/2` keeps every second one and `1/2` the others, so that two processes do the work together.
    static func share<T>(_ all: [T]) -> [T] {
        guard let share = ProcessInfo.processInfo.environment["RAVEN_SHARE"] else { return all }
        let numbers = share.split(separator: "/").compactMap { Int($0) }
        guard numbers.count == 2, numbers[1] > 0, (0..<numbers[1]).contains(numbers[0]) else {
            check("RAVEN_SHARE is like 0/2", false)
            return all
        }
        return all.enumerated().filter { $0.offset % numbers[1] == numbers[0] }.map(\.element)
    }

    static func check(_ name: String, _ isTrue: Bool) {
        if !isTrue || !isQuiet { print(isTrue ? "ok    \(name)" : "FAIL  \(name)") }
        Watchdog.note("the step after the check \"\(name)\"")
        count += 1
        if !isTrue { failures += 1 }
    }

    // MARK: Logic

    static func message(_ number: Int, by author: String = "bob", _ text: String? = nil) -> Message {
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
        func edit(_ id: String, _ text: String) -> MessageEdit {
            MessageEdit(channelID: "general", messageID: id, html: "<p>\(text)</p>", plainText: text, isEdited: true, isThread: false, reactions: [])
        }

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

        window = loaded(1...3)
        _ = window.beginLoad()
        window.apply(.messageEdited(edit("m1", "live")))
        window.apply(.messageEdited(edit("m3", "live")))
        _ = window.beginLoad()
        window.finishLoad(page(2...4), hasOlder: true)
        check("a second load wins over events of the first, which stay outside its page",
              window.items.map(\.message.plainText) == ["live", "Message 2", "Message 3", "Message 4"])

        func tied(_ id: String) -> Message {
            var message = message(5)
            message.id = id
            return message
        }
        window = ChannelWindow()
        _ = window.beginLoad()
        window.finishLoad([message(4), tied("a"), tied("b"), tied("c")], hasOlder: true)
        _ = window.beginLoad()
        window.finishLoad([tied("b"), tied("c"), message(6)], hasOlder: true)
        check("a page that starts between equal timestamps drops nothing", ids(window) == ["m4", "a", "b", "c", "m6"])
        window = loaded(1...4)
        for id in ["c", "a", "b"] { window.apply(.messageCreated(tied(id))) }
        check("equal timestamps sort by id, as on the server", ids(window).suffix(3) == ["a", "b", "c"])

        window = loaded(5...6)
        window.prepend(MessagePage(messages: page(3...5), hasOlder: false), before: "m5")
        window.prepend(MessagePage(messages: page(1...2), hasOlder: true), before: "m5")
        check("older pages join once, late ones are ignored", ids(window) == ["m3", "m4", "m5", "m6"] && !window.hasOlder)

        window.apply(.messageEdited(edit("m5", "new")))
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

        local.html = MessageHTML.escape("a `tick and `code`\n```swift\nlet x = 1\n```")
        pending.item = TranscriptItem(message: local, id: local.id)
        var answer = message(6, by: "alice", "a ˋtick and `code` `let x = 1`")
        answer.html = local.html
        check("a lost answer with backticks and code is found", pending.match(in: [answer], claimed: [])?.id == "m6")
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
        func adds(_ activity: ChannelActivity, _ channel: Channel, readUpTo: String? = nil) -> Bool {
            ChatLogic.addsUnread(activity, channel: channel, me: "alice", readUpTo: readUpTo)
        }
        func notifies(_ activity: ChannelActivity, _ channel: Channel, readUpTo: String? = nil) -> Bool {
            ChatLogic.notifies(activity, channel: channel, me: "alice", readUpTo: readUpTo)
        }
        check("unread: from someone else", adds(activity(), room))
        check("unread: not from me, threads, edits, foreign channels", !adds(activity(by: "alice"), room)
            && !adds(activity(isThread: true), room) && !adds(activity(.edited), room) && !adds(activity(), foreign))
        check("unread: only past the read position", !adds(activity(), room, readUpTo: "2026-12-31 10:00")
            && adds(activity(), room, readUpTo: "2026-12-31 09:59"))
        check("notify: a DM from someone else", notifies(activity(), direct))
        check("notify: not from me, muted, read, edited, or a channel", !notifies(activity(by: "alice"), direct)
            && !notifies(activity(), muted) && !notifies(activity(), direct, readUpTo: "2026-12-31 10:00")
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
        check("go to: prefix, word prefix, substring", rank("des") == ["Design Reviews", "New Design", "redesign"])
        check("go to: several words, accents, # and @", rank("te bo") == ["Bob Tester"] && rank("zoe") == ["Zoë Quinn"] && rank("#gen") == ["general"])
        check("go to: empty shows unread, then recent", rank("", unread: ["c1": 1]).prefix(2) == ["general", "redesign"])
        check("go to: no match", rank("xyz").isEmpty)

        let list = [
            Channel(id: "1", name: "zebra", workspace: "Acme"), Channel(id: "2", name: "apple", workspace: "Acme"),
            Channel(id: "3", name: "closed", workspace: "Acme", isMember: false),
            Channel(id: "4", name: "old", isDirectMessage: true, lastMessageAt: "2026-01"),
            Channel(id: "5", name: "new", isDirectMessage: true, lastMessageAt: "2026-02"),
        ]
        let parts = ChatLogic.sections(list, workspace: "Acme", pinned: ["1"], name: \.name)
        check("column 2: favourites, channels, not joined", parts.map(\.kind) == [.favourites, .channels, .notJoined]
            && parts.map { $0.channels.map(\.name) } == [["zebra"], ["apple"], ["closed"]])
        check("column 2: DMs newest first", ChatLogic.directMessages(list).map(\.name) == ["new", "old"])
    }

    // MARK: Channel and thread side by side

    static func reply(_ number: Int, in channel: String, by author: String = "u1") -> Message {
        var reply = message(number, by: author)
        reply.id = "\(channel)-\(number)"
        reply.channelID = channel
        return reply
    }

    /// A DM with two unread messages, and a thread on its second message.
    static func seededSession(client: RavenClient? = nil) -> (Session, root: Message) {
        let session = syntheticSession(client: client)
        let history = (1...4).map { reply($0, in: "dm1") }
        session.seed(history, in: "dm1")
        session.seed([reply(10, in: "dm1-2")], in: "dm1-2")
        session.seed([reply(1, in: "design")], in: "design")
        return (session, history[1])
    }

    private static func checkThreads() async {
        let (session, root) = seededSession()
        let thread = root.id, main = "dm1", notifier = session.notifier
        session.isWindowActive = true
        session.handle(.mentioned(channelID: thread, messageID: "dm1-2-10"))
        await wait("threads: a mention in a closed thread notifies") { notifier.postedIDs == ["dm1-2-10"] }

        session.handle(.channelActivity(ChannelActivity(channelID: main, kind: .newMessage, senderID: "u1", isDirectMessage: true, at: reply(4, in: main).createdAt, preview: nil)))
        session.select(main)
        session.didSee(reply(2, in: main))
        session.select("design")
        session.handle(.messageCreated(reply(5, in: main)))
        session.handle(.channelActivity(ChannelActivity(channelID: main, kind: .newMessage, senderID: "u1", isDirectMessage: false, at: reply(5, in: main).createdAt, preview: nil)))
        session.select(main)
        let divider = session.firstUnreadIDs[main]
        session.drafts[main] = .init(text: "main draft")
        session.openThread(root)
        check("threads: the channel stays, the thread is beside it", session.visibleIDs == [main, thread] && session.selectedID == main)
        check("threads: opening it leaves the channel's divider and draft", divider != nil && session.firstUnreadIDs[main] == divider && session.drafts[main]?.text == "main draft")
        check("threads: the thread composer is asked to focus", session.composerFocus.id == thread)

        session.didSee(reply(5, in: main))
        session.didSee(reply(10, in: thread))
        check("threads: both conversations get read", session.unread[main] == nil && session.mentions[thread] == nil)

        let posted = notifier.postedIDs
        let new = [reply(20, in: main), reply(21, in: thread)]
        new.forEach { session.handle(.messageCreated($0)) }
        session.handle(.channelActivity(ChannelActivity(channelID: main, kind: .newMessage, senderID: "u1", isDirectMessage: true, at: new[0].createdAt, preview: nil)))
        session.handle(.mentioned(channelID: thread, messageID: new[1].id))
        new.forEach(session.didSee)
        try? await Task.sleep(for: .seconds(1.5))
        check("threads: no notification for either", notifier.postedIDs == posted && session.unread[main] == nil && session.mentions[thread] == nil)

        session.isWindowActive = false
        let away = [reply(30, in: main), reply(31, in: thread)]
        away.forEach { session.handle(.messageCreated($0)) }
        check("threads: each gets a divider while the window is away",
              session.firstUnreadIDs[main] == away[0].id && session.firstUnreadIDs[thread] == away[1].id)
        session.handle(.channelActivity(ChannelActivity(channelID: main, kind: .newMessage, senderID: "u1", isDirectMessage: true, at: away[0].createdAt, preview: nil)))
        away.forEach(session.didSee)
        check("threads: an inactive window reads nothing", session.unread[main] == 1)
        session.isWindowActive = true
        check("threads: activating reads what both show", session.unread[main] == nil)

        session.openThread(root)
        check("threads: opening the same thread again only focuses it", session.composerFocus.id == thread && session.firstUnreadIDs[thread] == away[1].id)

        session.drafts[thread] = .init(text: "to the thread")
        session.send(in: thread)
        check("threads: a thread send goes to the thread", session.outbox[thread]?.map(\.item.message.plainText) == ["to the thread"]
            && session.outbox[main] == nil && session.drafts[main]?.text == "main draft")
        session.send(in: main)
        check("threads: a channel send goes to the channel", session.outbox[main]?.map(\.item.message.plainText) == ["main draft"] && session.outbox[thread]?.count == 1)

        session.reply(to: reply(5, in: main))
        check("threads: a reply focuses the composer of its conversation", session.composerFocus.id == main)
        session.select(main)
        check("threads: selecting the same channel keeps the thread", session.thread?.id == thread)

        let divided = session.firstUnreadIDs[main]
        session.closeThread()
        check("threads: closing it returns to the channel", session.visibleIDs == [main] && session.composerFocus.id == main && session.firstUnreadIDs[main] == divided)
        session.openThread(root)
        session.select("design")
        check("threads: selecting another channel closes it", session.thread == nil && session.visibleIDs == ["design"])

        session.select(main)
        for number in 100..<112 {
            session.seed([], in: "t\(number)")
            session.showThread(Session.OpenThread(id: "t\(number)", parentID: main))
        }
        check("threads: the channel is never evicted while on screen", session.windows[main] != nil && session.windows["t100"] == nil)
        let loads = [main, "t111"].map { session.windows[$0]?.loadID }
        session.handle(.connected(isReconnect: true))
        check("threads: a reconnect reloads both", zip(loads, [main, "t111"]).allSatisfy { $0 != session.windows[$1]?.loadID } && session.windows["design"] == nil)
        session.stop()

        let (front, _) = seededSession()
        front.isWindowActive = true
        front.select("design")
        front.handle(.mentioned(channelID: "design", messageID: "late"))
        await wait("mentions: one not there yet in front still notifies") { front.notifier.postedIDs == ["late"] }
        check("mentions: and counts until the server says it is gone", front.mentions["design"] == ["late"])
        front.stop()

        let orphan = syntheticSession()
        orphan.seed([reply(1, in: "gone")], in: "gone")
        orphan.open("gone")
        check("threads: from a notification, with no channel selected", orphan.visibleIDs == ["gone"] && !orphan.mustJoin("gone"))
        orphan.select("design")
        orphan.seed([reply(1, in: "design")], in: "design")
        orphan.open("gone")
        check("threads: no web page without a known parent", orphan.webURL(for: reply(1, in: "gone")) == nil)
        var first = reply(2, in: "design")
        first.id = "gone"
        orphan.seed([first], in: "design")
        check("threads: the parent is found in a loaded channel", orphan.webURL(for: reply(1, in: "gone"))?.path().contains("design") == true)
        orphan.stop()
    }

    static func inputs(in view: NSView) -> [InputTextView] {
        (view as? InputTextView).map { [$0] } ?? view.subviews.flatMap(inputs)
    }

    private static func anywhere(in view: NSView) -> TypeAnywhereView? {
        view as? TypeAnywhereView ?? view.subviews.lazy.compactMap(anywhere).first
    }

    /// Focus and keys in the real view tree, in a window that is never shown.
    private static func checkThreadViews() async {
        let (session, root) = seededSession()
        let main = "dm1", thread = root.id
        session.select(main)
        let window = offscreenWindow(MainView(session: session), width: 1000, height: 600)
        guard let content = window.contentView else { return }
        func settle() async { try? await Task.sleep(for: .milliseconds(300)) }
        func focused() -> String? { (window.firstResponder as? InputTextView)?.channelID }
        await wait(until: { focused() == main })
        check("views: opening a channel focuses its composer", focused() == main)
        session.openThread(root)
        await wait(until: { Set(inputs(in: content).map(\.channelID)) == [main, thread] && focused() == thread })
        check("views: two composers, the thread's has the focus", Set(inputs(in: content).map(\.channelID)) == [main, thread] && focused() == thread)

        check("views: each composer wraps at its own width",
              inputs(in: content).allSatisfy { $0.textContainer?.size.width == $0.frame.width && $0.frame.width > 0 })

        func key(_ characters: String, _ flags: NSEvent.ModifierFlags = [], unmodified: String? = nil) {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: unmodified ?? characters, isARepeat: false, keyCode: 0
            )!
            anywhere(in: content)?.redirect(event)
        }
        window.makeFirstResponder(nil)
        for ignored in [" ", "\r", "\t", "\u{1b}", "\u{F700}"] { key(ignored) }
        key("k", .command)
        check("views: space, Return, Tab, Esc, arrows and shortcuts move nothing", focused() == nil)
        key("a")
        check("views: typing goes to the composer used last", focused() == thread)
        (window.firstResponder as? NSTextView)?.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
        check("views: and the character lands there", session.drafts[thread]?.text == "a")
        if let input = inputs(in: content).first(where: { $0.channelID == main }) { window.makeFirstResponder(input) }
        window.makeFirstResponder(nil)
        key("b")
        check("views: the main composer once it was used last", focused() == main)

        window.makeFirstResponder(nil)
        key("", .option, unmodified: "e")
        check("views: a dead key reaches the composer too", focused() == main)

        // As the input method does it: marked text, then news from outside.
        session.drafts[main] = .init(text: "typed ")
        await wait(until: { (window.firstResponder as? NSTextView)?.string == "typed " })
        if let input = window.firstResponder as? NSTextView {
            input.setSelectedRange(NSRange(location: input.string.utf16.count, length: 0))
            input.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            let composed = input.string
            session.drafts[thread] = .init(text: "news")
            session.handle(.messageCreated(reply(50, in: main)))
            await settle()
            check("views: a live update keeps text being composed", input.hasMarkedText() && input.string == composed)
            session.drafts[main] = nil
            await wait(until: { input.string.isEmpty && !input.hasMarkedText() })
            check("views: a send still empties the composer", input.string.isEmpty && !input.hasMarkedText())
        }
        session.drafts[thread] = nil

        // A window opened again: the composer used last, not the one asked for last.
        session.focusComposer(thread)
        await wait(until: { focused() == thread })
        if let input = inputs(in: content).first(where: { $0.channelID == main }) { window.makeFirstResponder(input) }
        let reopened = offscreenWindow(MainView(session: session), width: 1000, height: 600)
        await wait(until: { (reopened.firstResponder as? InputTextView)?.channelID == main })
        check("views: a new window focuses the composer used last", (reopened.firstResponder as? InputTextView)?.channelID == main)
        reopened.contentView = nil
        await settle()

        session.reply(to: reply(10, in: thread))
        await wait(until: { focused() == thread && session.drafts[thread]?.replyTo != nil })
        let escape = #selector(NSResponder.cancelOperation)
        (window.firstResponder as? NSTextView)?.doCommand(by: escape)
        check("views: Esc first drops the quoted reply", focused() == thread && session.drafts[thread]?.replyTo == nil && session.thread != nil)
        (window.firstResponder as? NSTextView)?.doCommand(by: escape)
        await wait(until: { session.thread == nil && focused() == main })
        check("views: then closes the thread, focus returns", session.thread == nil && focused() == main)
        session.stop()
        window.contentView = nil
    }

    /// Once a constraint loop: a composer that measured with its own text view, beside a thread.
    private static func checkWrappedDraft() async {
        let (session, root) = seededSession()
        let long = "selftest channel 161FA8B5-1479-40DE-A866-BFF9C0F51BE3"
        session.seed((1...20).map { number in
            var message = reply(number, in: "dm1")
            message.plainText = String(repeating: long + " ", count: number % 4 * 3 + 1)
            message.html = "<p>\(message.plainText)</p>"
            return message
        }, in: "dm1")
        session.select("dm1")
        session.drafts["dm1"] = .init(text: long)
        session.openThread(root)
        let window = offscreenWindow(MainView(session: session), width: 1000, height: 600)
        await wait(until: { inputs(in: window.contentView!).count == 2 && inputs(in: window.contentView!).allSatisfy { $0.frame.width > 0 } })
        check("views: a wrapped draft beside a thread lays out", inputs(in: window.contentView!).count == 2)
        window.contentView = nil
        session.stop()
    }

    // MARK: Real window

    // A constraint loop ends the process here, so these checks fail by not finishing.
    // To look into one without the system's crash dialog, run the self-test under lldb.

    /// Ordered in, so AppKit lays it out and animates it as on screen, but far outside every screen.
    class OffscreenWindow: NSWindow {
        /// Draws as the key window does, without being it: the app never takes the keyboard from anyone.
        var looksKey = false
        override var isKeyWindow: Bool { looksKey || super.isKeyWindow }
        override var isMainWindow: Bool { looksKey || super.isMainWindow }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    static func views<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
        // Also inside a match: the split views are nested.
        ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    private static func checkRealWindow() async {
        let (session, root) = seededSession()
        let main = "dm1", thread = root.id
        session.seed((1...60).map { reply($0, in: main) }, in: main)
        session.seed((1...40).map { reply($0, in: thread) }, in: thread)
        session.select(main)

        // The minimum is the one `RootView` sets.
        let minimum = NSSize(width: MainView.minimumWidth, height: 420)
        let window = OffscreenWindow(
            contentRect: NSRect(x: -30000, y: -30000, width: 1600, height: 700),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: MainView(session: session).frame(minWidth: minimum.width, minHeight: minimum.height))
        host.sceneBridgingOptions = .all
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFrontRegardless()
        guard window.screen == nil else {
            window.orderOut(nil)
            return check("window: stays off screen", false)
        }

        func pause(_ milliseconds: Int = 60) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        func resize(_ width: CGFloat, _ height: CGFloat = 700) async {
            window.setContentSize(NSSize(width: width, height: height))
            await pause()
        }
        func splits() -> [NSSplitViewController] { views(NSSplitView.self, in: host).compactMap { $0.delegate as? NSSplitViewController } }
        func composers() -> [InputTextView] { inputs(in: host) }
        let widths: [CGFloat] = [1600, 1400, 1200, 1100, 1000, 940, minimum.width]

        await wait(until: { composers().count == 1 && !splits().isEmpty })
        for _ in 0..<5 {
            session.openThread(root)
            await pause()
            session.closeThread()
            await pause()
        }
        // Past the closing animation: its end would close a thread opened during it.
        await pause(600)
        session.openThread(root)
        await wait(until: { composers().count == 2 && splits().count == 1 })
        // One split view: column 1 and the rest.
        check("window: channel and thread are laid out", composers().count == 2 && splits().count == 1)
        for width in widths + widths.reversed() { await resize(width) }
        await resize(minimum.width, minimum.height)

        // A thread opened just after one closed must stay, and be seen.
        for gap in [0, 30, 60, 150, 250, 400] {
            session.closeThread()
            await pause(gap)
            session.openThread(root)
            await pause(900)
            check("window: reopened \(gap) ms after closing, the thread stays open",
                  session.thread?.id == thread && composers().count == 2)
        }

        // The split view holds the sidebar.
        let sidebar = splits().first { $0.splitViewItems.first?.behavior == .sidebar }?.splitViewItems.first
        check("window: has a sidebar to collapse", sidebar != nil)
        for width in [1600, minimum.width] {
            await resize(width, minimum.height)
            for isCollapsed in [true, false, true, false] {
                sidebar?.isCollapsed = isCollapsed
                await pause(120)
            }
            for split in splits() {
                for position in [0, width, 0, width / 2] {
                    split.splitView.setPosition(position, ofDividerAt: 0)
                    await pause()
                }
            }
            // A drag past the limit may have closed the panel.
            session.openThread(root)
            await wait(until: { composers().count == 2 })
        }

        session.closeThread()
        await resize(minimum.width, minimum.height)
        await pause(600)
        session.openThread(root)
        await wait(until: { composers().count == 2 && composers().allSatisfy { $0.visibleRect.width > 150 } })
        check("window: a thread opens at the minimum width",
              composers().count == 2 && composers().allSatisfy { $0.visibleRect.width > 150 })
        print("      window: composer widths at \(Int(minimum.width)) points: \(composers().map { Int($0.visibleRect.width) })")
        let long = Array(repeating: "A long line that wraps in a narrow composer, again and again.", count: 30).joined(separator: "\n")
        for text in [long, "", long] {
            session.drafts[main] = .init(text: text)
            session.drafts[thread] = .init(text: text)
            await pause(150)
        }
        for width in widths.reversed() + widths { await resize(width, minimum.height) }
        sidebar?.isCollapsed = true
        await pause(200)
        sidebar?.isCollapsed = false
        await pause(500)
        session.drafts = [:]
        await resize(1000, 600)
        for isCollapsed in [true, false] {
            sidebar?.isCollapsed = isCollapsed
            await pause(400)
        }
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            await pause(400)
            if let frame = host.superview { save(frame, as: "window-\(suffix)") }
        }
        print("      window \(window.contentView!.frame.size), columns \(splits().map { $0.splitViewItems.map { $0.viewController.view.frame.width } })")
        window.orderOut(nil)
        session.stop()
    }

    // MARK: Snapshots

    static func syntheticSession(client: RavenClient? = nil) -> Session {
        let people = ["Alice Tester", "Bob Builder", "Carol Danvers", "प्रिया शर्मा", "Maximiliane Featherstonehaugh-Cholmondeley"]
        let users = people.enumerated().map { User(id: "u\($0.offset)", fullName: $0.element) }
        let channels = [
            Channel(id: "general", name: "general", workspace: "Acme", about: "Everything and anything", lastMessageAt: "2026-12-31 10:00:00"),
            Channel(id: "design", name: "design", kind: .private, workspace: "Acme", lastMessageAt: "2026-12-31 09:00:00"),
            Channel(id: "random", name: "random", kind: .open, workspace: "Acme", isMuted: true),
            Channel(id: "launch", name: "launch-planning-for-the-very-big-release", workspace: "Side Project"),
            Channel(id: "news", name: "company-news", workspace: "Acme", isMember: false),
        ] + (1...4).map {
            Channel(id: "dm\($0)", name: "dm", isDirectMessage: true, peerID: "u\($0)", isMuted: $0 == 3, lastMessageAt: "2026-12-31 0\($0):00:00")
        }
        return Session(
            credentials: Credentials(siteURL: URL(string: "http://127.0.0.1:9")!, apiKey: "", apiSecret: ""),
            site: SiteInfo(siteName: "chat.example.com", timeZone: .gmt, ravenVersion: "3.0.0"), me: users[0], users: users, channels: channels,
            unread: ["design": 3, "dm2": 120, "random": 9], notifier: Notifier(), client: client
        )
    }

    static func offscreenWindow(_ view: some View, width: CGFloat, height: CGFloat, appearance: NSAppearance.Name = .aqua) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: view.frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor)))
        host.sceneBridgingOptions = .all
        window.contentView = host
        window.layoutIfNeeded()
        return window
    }

    /// The view drawn into a picture, without the window server.
    static func bitmap(of view: NSView) -> NSBitmapImageRep? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2, pixelsHigh: Int(view.bounds.height) * 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    static func snapshot(_ name: String, _ view: some View, width: CGFloat, height: CGFloat) async {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let window = offscreenWindow(view, width: width, height: height, appearance: appearance)
            // Lists fill their rows on the next turns of the run loop.
            try? await Task.sleep(for: .milliseconds(150))
            // The frame view, so the toolbar and title are in the picture as well.
            guard let frame = window.contentView?.superview else { return check("snapshot \(name)", false) }
            save(frame, as: "\(name)-\(suffix)")
        }
    }

    static func save(_ view: NSView, as name: String) {
        guard let bitmap = bitmap(of: view) else { return check("snapshot \(name)", false) }
        save(bitmap, as: name)
    }

    static func save(_ bitmap: NSBitmapImageRep, as name: String) {
        let file = snapshotFolder.appending(path: "shell-\(name).png")
        do {
            try FileManager.default.createDirectory(at: snapshotFolder, withIntermediateDirectories: true)
            try bitmap.representation(using: .png, properties: [:])?.write(to: file)
        } catch { check("snapshot \(name): \(error)", false) }
    }

    // MARK: Keyboard

    private static func textView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        return view as? NSTextView ?? view.subviews.lazy.compactMap(textView).first
    }

    /// Feeds commands to a real text view the way AppKit does after the input method had its turn.
    static func checkInput() async {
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

    static func wait(until isTrue: () -> Bool, for timeout: Duration = .seconds(3)) async {
        let deadline = ContinuousClock.now + timeout
        while !isTrue(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    static func wait(_ name: String, _ isTrue: () -> Bool) async {
        await wait(until: isTrue, for: .seconds(15))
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
              let room = alice.channels.values.first(where: { $0.name == "general" && $0.kind == .public && !$0.isDirectMessage && $0.isMember && bob.channels[$0.id]?.isMember == true })?.id
        else { return check("both sessions open and share a DM and a channel", false) }
        // The names end in "Live". Each group needs only the two opened sessions, so any of them can run alone.
        await run([
            ("checkSessionsLive", { await checkSessions(alice, bob, dm: dm, room: room) }),
            ("checkThreadsLive", { await checkThreadsLive(aliceLogin, bobLogin, room: room) }),
            ("checkNotificationsLive", { await checkNotificationsLive(aliceLogin, bobLogin, dm: dm) }),
            ("checkFirstMessageLive", { await checkFirstMessage(alice, bob, dm: dm) }),
            ("checkLoginLive", { await checkLogin(aliceLogin) }),
            ("checkNewChannelLive", { await checkNewChannelLive(aliceLogin, bobLogin) }),
            ("checkNewWorkspaceLive", { await checkNewWorkspaceLive(aliceLogin) }),
            ("checkAttachmentsLive", { await checkAttachmentsLive(aliceLogin, bobLogin, dm: dm) }),
            ("checkFilesLive", { await checkFilesLive(aliceLogin, bobLogin, dm: dm, room: room) }),
            ("checkSettingsLive", { await checkSettingsLive(aliceLogin) }),
            ("checkMentionsLive", { await checkMentionsLive(aliceLogin, bobLogin) }),
            ("checkEditLive", { await checkEditLive(aliceLogin, bobLogin) }),
            ("checkBrowserLoginLive", { await checkBrowserLoginLive(aliceLogin, bobLogin) }),
            ("checkSearchLive", { await checkSearchLive(aliceLogin, bobLogin) }),
            ("checkTypingLive", { await checkTypingLive(aliceLogin, bobLogin, room: room) }),
            ("checkPollsLive", { await checkPollsLive(aliceLogin, bobLogin) }),
            ("checkLinksLive", { await checkLinksLive(aliceLogin, bobLogin, room: room) }),
            ("checkReactionPickerLive", { await checkReactionPickerLive(aliceLogin, bobLogin, dm: dm) }),
            ("checkMuteLive", { await checkMuteLive(aliceLogin, room: room) }),
            ("checkMessageActionsLive", { await checkMessageActionsLive(aliceLogin, bobLogin, room: room) }),
            ("checkForwardPinLive", { await checkForwardPinLive(aliceLogin, bobLogin, dm: dm, room: room) }),
            ("checkSmallFixesLive", { await checkSmallFixesLive(aliceLogin) }),
            ("checkChannelDetailsLive", { await checkChannelDetailsLive(aliceLogin, bobLogin) }),
            ("checkLaterLive", { await checkLaterLive(aliceLogin, bobLogin, room: room) }),
            ("checkMediaLive", { await checkMediaLive(alice, bob, dm: dm) }),
            ("checkFormattingLive", { await checkFormattingLive(aliceLogin) }),
            ("checkRecorderLive", { await checkRecorderLive(aliceLogin, bob, dm: dm) }),
        ])
        for channel in [dm, room] {
            await deleteTestMessages(of: alice, in: channel)
            await deleteTestMessages(of: bob, in: channel)
        }
    }

    private static func checkSessions(_ alice: Session, _ bob: Session, dm: String, room: String) async {
        let aliceNotifier = alice.notifier, bobNotifier = bob.notifier
        alice.start()
        bob.start()
        alice.isWindowActive = true
        alice.select(dm)
        bob.select(dm)
        await wait("the DM loads") { alice.windows[dm]?.isLoaded == true && bob.windows[dm]?.isLoaded == true }
        // Subscriptions have no confirmation.
        try? await Task.sleep(for: .seconds(2))

        let text = "selftest <b>&amp;</b> नमस्ते https://example.com a ` tick\n```swift\nlet x = `1`\n```\n\(UUID().uuidString)"
        func copies(_ session: Session) -> [TranscriptItem] {
            session.items(in: dm).filter { $0.message.plainText.contains(text.suffix(36)) }
        }
        let unreadBefore = bob.unread[dm] ?? 0, aliceUnread = alice.unread[dm]
        alice.drafts[dm] = .init(text: "  \(text)\n")
        alice.send(in: dm)
        let local = copies(alice).first
        check("the message shows at once and the composer is empty", copies(alice).count == 1 && alice.drafts[dm] == nil)
        var mostCopies = 1
        await wait("it gets confirmed") {
            mostCopies = max(mostCopies, copies(alice).count)
            return copies(alice).first?.state == .sent && !bobNotifier.postedIDs.isEmpty && !copies(bob).isEmpty
        }
        check("never twice, and the row keeps its id", mostCopies == 1 && copies(alice).map(\.id) == [local?.id])
        check("bob gets it once, as plain text", copies(bob).count == 1)
        check("bob: one notification, unread goes up", bobNotifier.postedIDs.count == 1 && bob.unread[dm] == unreadBefore + 1)
        check("bob: divider above it", bob.firstUnreadIDs[dm] == copies(bob).first?.id || unreadBefore > 0)
        check("alice: no unread, no notification", alice.unread[dm] == aliceUnread && aliceNotifier.postedIDs.isEmpty)

        guard let received = copies(bob).first?.message, let local else { return check("bob has the message", false) }
        let lost = PendingSend(item: local, sentAfter: "", wasAttempted: true)
        check("a retry would recognise the server's version", lost.match(in: [received], claimed: [])?.id == received.id)

        bob.didSee(received)
        check("an inactive window reads nothing", bob.unread[dm] == unreadBefore + 1)
        bob.isWindowActive = true
        check("becoming active reads what is on screen", bob.unread[dm] == nil)
        bob.flushReads()
        try? await Task.sleep(for: .seconds(1))
        let counts = try? await bob.client.unreadCounts()
        check("the server agrees", counts?[dm] == nil && bob.unread[dm] == nil)

        // Bob looks at the channel but is scrolled up: his transcript does not report the message.
        guard let hidden = try? await alice.client.send(html: "<p>selftest scrolled up</p>", to: dm) else { return check("alice can send", false) }
        await wait("scrolled up: it counts and notifies") { bob.unread[dm] == 1 && bobNotifier.postedIDs.count == 2 }
        bob.didSee(hidden)
        check("scrolled down: it is read", bob.unread[dm] == nil)

        // Bob is at the bottom: his transcript reports the message as soon as it is there.
        guard let shown = try? await alice.client.send(html: "<p>selftest at the bottom</p>", to: dm) else { return check("alice can send", false) }
        var flickered = false
        await wait("at the bottom: it arrives") {
            flickered = flickered || bob.unread[dm] != nil
            return bob.items(in: dm).contains { $0.message.id == shown.id }
        }
        bob.didSee(shown)
        let end = ContinuousClock.now + .seconds(1.5)
        while ContinuousClock.now < end {
            flickered = flickered || bob.unread[dm] != nil
            try? await Task.sleep(for: .milliseconds(5))
        }
        check("at the bottom: no count, no notification", !flickered && bobNotifier.postedIDs.count == 2)

        bob.react(to: received, with: "🎉")
        await wait("a reaction reaches alice") { copies(alice).first?.message.reactions.first?.value == "🎉" }

        let mention = "<p><span class=\"mention\" data-type=\"userMention\" data-id=\"\(alice.me.id)\" data-label=\"Alice\">@Alice</span> selftest</p>"
        let before = alice.mentions[room] ?? []
        guard let first = try? await bob.client.send(html: mention, to: room) else { return check("bob can mention", false) }
        await wait("a mention elsewhere notifies alice once") { aliceNotifier.postedIDs == [first.id] && alice.mentions[room] == before.union([first.id]) }
        await delete([first.id], as: bob)
        await wait("deleting the message takes the mention back") { alice.mentions[room] ?? [] == before }

        _ = try? await bob.client.send(html: mention, to: room)
        await wait("a second mention counts") { alice.mentions[room]?.count == before.count + 1 }
        let later = try? await Session.open(alice.credentials, notifier: Notifier())
        await wait("a new session knows the mention") { later?.mentions[room]?.isSuperset(of: alice.mentions[room] ?? []) == true }
        let mentioned = alice.mentions[room] ?? []
        if let later, let listed = try? await alice.client.unreadMentions()[room] {
            func session(channels: [Channel], unread: [String: Int], mentions: [String: [String: String]] = [:]) -> Session {
                Session(
                    credentials: alice.credentials, site: alice.site, me: alice.me, users: Array(alice.users.values),
                    channels: channels, unread: unread, mentions: mentions, notifier: Notifier()
                )
            }
            // "old" was read with its channel, as far as the read position says. "gone" is on no server.
            var found = listed
            found["old"] = "2000-01-01 00:00:00"
            found["gone"] = "2999-01-01 00:00:00"
            let stale = session(channels: Array(alice.channels.values), unread: later.unread, mentions: [room: found])
            await wait("a mention from before the read position does not count") {
                stale.mentions[room].map { $0.contains("gone") && $0.isSuperset(of: mentioned) && !$0.contains("old") } == true
            }
            stale.handle(.connected(isReconnect: true))
            await wait("a reconnect drops a mention the server no longer has") {
                stale.mentions[room].map { !$0.contains("gone") && $0.isSuperset(of: mentioned) } == true
            }
            stale.stop()
            let joined = session(channels: alice.channels.values.filter { $0.id != room }, unread: [:])
            joined.handle(.connected(isReconnect: true))
            await wait("a mention in a channel joined while away counts") {
                joined.mentions[room]?.isSuperset(of: mentioned) == true
            }
            joined.stop()
        } else {
            check("the server lists the mention", false)
        }
        alice.select(room)
        await wait("the channel loads") { alice.windows[room]?.isLoaded == true }
        if let newest = alice.windows[room]?.items.last?.message { alice.didSee(newest) }
        check("reading it clears the mention", alice.mentions[room] == nil && alice.unread[room] == nil)
        alice.flushReads()
        var left = mentioned
        for _ in 0..<50 where !left.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
            // A room with nothing unread is missing from the answer. Only a failed request says nothing.
            if let found = try? await alice.client.unreadMentions() { left = mentioned.filter { found[room]?[$0] != nil } }
        }
        check("the server knows the mention is read", left.isEmpty)

        await snapshot("main", MainView(session: alice), width: 1000, height: 600)
        await checkThread(alice, bob, room: room)
        alice.stop()
        bob.stop()
    }

    private static func checkThread(_ alice: Session, _ bob: Session, room: String) async {
        // One that Bob started: he may not be in a thread another test left behind.
        guard let root = alice.windows[room]?.items.last(where: { $0.message.isThread && $0.message.authorID == bob.me.id })?.message else {
            return check("the channel has a thread", false)
        }
        let draft = "selftest channel \(UUID().uuidString)", answer = "selftest thread \(UUID().uuidString)"
        let divider = alice.firstUnreadIDs[room]
        alice.drafts[room] = .init(text: draft)
        alice.openThread(root)
        await wait("a thread loads") { alice.windows[root.id]?.isLoaded == true }
        check("a thread has replies of its own", alice.windows[root.id]?.items.isEmpty == false)
        check("the channel stays beside it, divider and draft unchanged", alice.visibleIDs == [room, root.id]
            && alice.firstUnreadIDs[room] == divider && alice.drafts[room]?.text == draft)
        await snapshot("main-thread", MainView(session: alice), width: 1000, height: 600)
        try? await Task.sleep(for: .seconds(2))

        let posted = alice.notifier.postedIDs
        let mention = "<p><span class=\"mention\" data-type=\"userMention\" data-id=\"\(alice.me.id)\" data-label=\"Alice\">@Alice</span> selftest</p>"
        let inRoom: Message, inThread: Message
        do {
            inRoom = try await bob.client.send(html: mention, to: room)
            inThread = try await bob.client.send(html: mention, to: root.id)
        } catch {
            print("      thread \(root.id): \(error)")
            return check("bob can write in both", false)
        }
        for sent in [inRoom, inThread] {
            await wait("it reaches alice") { alice.items(in: sent.channelID).contains { $0.message.id == sent.id } }
            alice.didSee(sent)
        }
        try? await Task.sleep(for: .seconds(2))
        check("both on screen: read, and no notification", alice.notifier.postedIDs == posted
            && [room, root.id].allSatisfy { alice.unread[$0] == nil && alice.mentions[$0] == nil })
        var isReadThere = false
        for _ in 0..<50 where !isReadThere {
            // A mark that the server refused goes out again with the next flush.
            alice.flushReads()
            try? await Task.sleep(for: .milliseconds(200))
            guard let found = try? await alice.client.unreadMentions() else { continue }
            isReadThere = found[room]?[inRoom.id] == nil && found[root.id]?[inThread.id] == nil
        }
        check("mentions seen on arrival are read on the server too", isReadThere)

        func has(_ text: String, in id: String) async -> Bool {
            (try? await alice.client.messages(in: id).messages.contains { $0.plainText == text }) == true
        }
        func isSent(_ id: String) -> Bool { alice.outbox[id]?.isEmpty != false }
        alice.drafts[root.id] = .init(text: answer)
        alice.send(in: root.id)
        await wait("the thread send is confirmed") { isSent(root.id) }
        var landed = await has(answer, in: root.id), strayed = await has(answer, in: room)
        check("a thread send goes to the thread", landed && !strayed && alice.drafts[room]?.text == draft)
        alice.send(in: room)
        await wait("the channel send is confirmed") { isSent(room) }
        landed = await has(draft, in: room)
        strayed = await has(draft, in: root.id)
        check("a channel send goes to the channel", landed && !strayed)

        alice.closeThread()
        check("closing the thread leaves the channel", alice.thread == nil && alice.selectedID == room && alice.composerFocus.id == room)
        await deleteTestMessages(of: alice, in: root.id)
        await deleteTestMessages(of: bob, in: root.id)
    }

    /// A session that does not know the DM yet, as when someone writes to you for the first time.
    private static func checkFirstMessage(_ alice: Session, _ bob: Session, dm: String) async {
        let notifier = Notifier()
        let session = Session(
            credentials: bob.credentials, site: bob.site, me: bob.me, users: Array(bob.users.values),
            channels: bob.channels.values.filter { $0.id != dm }, unread: [:], notifier: notifier
        )
        session.handle(.channelActivity(ChannelActivity(
            channelID: dm, kind: .newMessage, senderID: alice.me.id, isDirectMessage: true, at: "2999-01-01 00:00:00", preview: "Hi"
        )))
        await wait("the first message of a new DM notifies") { notifier.postedIDs.count == 1 && session.channels[dm] != nil }
        session.stop()
    }

    private static func checkLogin(_ login: Credentials) async {
        let model = AppModel()
        async let one: Void = model.connect(login)
        async let two: Void = model.connect(login)
        _ = await (one, two)
        let first = model.session
        check("two connects give one session", first?.isStopped == false)
        await model.connect(login)
        check("a new session stops the old one", first?.isStopped == true && model.session?.isStopped == false)
        async let late: Void = model.connect(login)
        await Task.yield()
        model.logOut()
        await late
        check("logging out wins over a connect in flight", model.session == nil)
        try? await model.logIn(login)
        check("logging in again works", model.session?.isStopped == false)
        model.logOut()
    }

    static func delete(_ ids: [String], as session: Session) async {
        guard !ids.isEmpty else { return }
        let login = session.credentials
        var request = URLRequest(url: login.siteURL.appending(path: "api/method/raven.api.raven_message.delete_messages"))
        request.httpMethod = "POST"
        request.setValue("token \(login.apiKey):\(login.apiSecret)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["message_ids": ids])
        let response = try? await URLSession.shared.data(for: request).1 as? HTTPURLResponse
        check("test messages deleted", response?.statusCode == 200)
    }

    static func deleteTestMessages(of session: Session, in channel: String) async {
        let messages = (try? await session.client.messages(in: channel, limit: 100).messages) ?? []
        await delete(messages.filter { $0.authorID == session.me.id && $0.html.contains("selftest") }.map(\.id), as: session)
    }
}
#endif
