#if DEBUG
import AppKit
@testable import RavenKit
import SwiftUI

/// A thread opened on a message that has none: nothing goes to the server until the first send, which makes it.
extension SelfTest {
    private static let root = "root-1"

    private static func rootMessage(by author: String = "u1", in channel: String = "general") -> Message {
        var message = message(1, by: author, "Which database?")
        (message.id, message.channelID) = (root, channel)
        return message
    }

    private static func sent(_ number: Int, _ text: String) -> String {
        #"{"name": "s\#(number)", "channel_id": "root-1", "owner": "u0", "creation": "2026-12-31 12:00:0\#(number)", "#
            + #""message_type": "Text", "text": "<p>\#(text)</p>", "content": "\#(text)"}"#
    }

    /// `general` on screen with the message, and a connection that is never started, to see what it is told.
    private static func room(by author: String = "u1") -> (Session, Message, RealtimeConnection) {
        let session = syntheticSession(client: FakeSite.client())
        let message = rootMessage(by: author)
        session.memberIDs["general"] = ["u0", "u1"]
        session.seed([message], in: "general")
        session.select("general")
        let connection = RealtimeConnection(
            credentials: Credentials(siteURL: URL(string: "http://127.0.0.1:9")!, apiKey: "", apiSecret: ""), siteName: "checks")
        session.connection = connection
        FakeSite.answer("create_thread", #"{"thread_id": "root-1"}"#)
        FakeSite.answer("send_message", sent(1, "one"))
        return (session, message, connection)
    }

    private static func rooms(_ session: Session, _ connection: RealtimeConnection) async -> Set<String> {
        await session.connectionWork?.value
        return await connection.roomsForChecks
    }

    private static func say(_ text: String, _ session: Session) {
        session.drafts[root] = .init(text: text)
        session.send(in: root)
    }

    private static func failures(_ session: Session) -> [String] {
        (session.outbox[root] ?? []).compactMap { if case .failed(let reason) = $0.item.state { reason } else { nil } }
    }

    /// The order of the calls that make and fill a thread.
    private static func writes() -> [String] {
        FakeSite.log.map(\.method).filter {
            ["create_thread", "insert", "send_message", "send_message_with_attachments", "create_poll"].contains($0)
        }
    }

    private static func rest() async { try? await Task.sleep(for: .milliseconds(300)) }

    static func checkNewThread() async {
        await checkUnmadeSilence()
        await checkFirstSend()
        await checkMakingFails()
        await checkMadeElsewhere()
        await checkFilesAndPollsMake()
        await checkRootDeleted()
        await checkDoubleClick()
        await checkDoubleClickInWindow()
    }

    private static func checkUnmadeSilence() async {
        let (session, message, connection) = room()
        session.replyInThread(on: message)
        check("new thread: the pane opens beside the channel", session.thread?.id == root && session.selectedID == "general")
        check("new thread: empty and loaded, its composer asked to take the keyboard",
              session.windows[root]?.isLoaded == true && session.items(in: root).isEmpty && session.composerFocus.id == root)
        session.drafts[root] = .init(text: "half a thought")
        session.noteTyping("half a thought", in: root)
        session.load(root)
        session.loadSummary(root)
        session.loadMembers(root)
        await rest()
        check("new thread: opening and typing ask the server nothing", FakeSite.log.isEmpty)
        var told = await rooms(session, connection)
        check("new thread: and say nothing about it on the connection", session.typingIn == nil && told == ["general"])

        session.handle(.connected(isReconnect: true))
        session.handle(.channelListChanged)
        session.refreshExtras()
        try? await Task.sleep(for: .milliseconds(900))
        check("new thread: a reconnect and a refresh ask things, but nothing about it",
              !FakeSite.log.isEmpty && !FakeSite.log.contains { $0.text.contains(root) })
        told = await rooms(session, connection)
        check("new thread: nor is the connection told then", !told.contains(root))

        let calls = FakeSite.log.filter { $0.text.contains(root) }.count
        session.closeThread()
        await rest()
        told = await rooms(session, connection)
        check("new thread: closing leaves nothing, here or there",
              session.unmadeThreads.isEmpty && session.windows[root] == nil && calls == 0
                  && !FakeSite.log.contains { $0.text.contains(root) } && !told.contains(root))
        session.replyInThread(on: message)
        check("new thread: and the draft is there when it opens again",
              session.thread?.id == root && session.drafts[root]?.text == "half a thought")
        session.select("design")
        check("new thread: another conversation closes it the same way", session.unmadeThreads.isEmpty && session.windows[root] == nil)

        session.seed([rootMessage(in: "news")], in: "news")
        session.replyInThread(on: rootMessage(in: "news"))
        session.replyInThread(on: rootMessage(in: "another-thread"))
        check("new thread: none in a channel I am not in, or inside a thread", session.thread == nil && session.unmadeThreads.isEmpty)
        var threaded = message
        threaded.isThread = true
        session.select("general")
        session.replyInThread(on: threaded)
        await wait("new thread: a message with a thread opens that one") {
            session.thread?.id == root && session.unmadeThreads.isEmpty && FakeSite.count("get_messages") > 0
        }
        session.stop()
    }

    private static func checkFirstSend() async {
        let (session, message, connection) = room()
        session.replyInThread(on: message)
        FakeSite.hold("create_thread")
        say("one", session)
        say("two", session)
        await wait("first send: it makes the thread") { FakeSite.count("create_thread") == 1 }
        await rest()
        check("first send: and nothing is sent before it is made", writes() == ["create_thread"] && session.items(in: root).count == 2)
        FakeSite.release("create_thread", #"{"thread_id": "root-1"}"#)
        await wait("first send: both go out") { FakeSite.count("send_message") == 2 }
        let bodies = FakeSite.bodies("send_message")
        check("first send: once made, in the order typed",
              writes() == ["create_thread", "send_message", "send_message"] && bodies[0].contains("one") && bodies[1].contains("two"))
        await wait("first send: then the thread is loaded, for the server's lines") {
            FakeSite.log.contains { $0.method == "get_messages" && $0.text.contains(root) }
        }
        var told = await rooms(session, connection)
        check("first send: it is a thread like any other now",
              session.unmadeThreads.isEmpty && session.windows["general"]?.items.first?.message.isThread == true
                  && session.warmIDs.contains(root) && told.contains(root))
        session.closeThread()
        check("first send: and stays loaded when closed", session.windows[root] != nil)
        session.stop()

        // Closed while the thread is being made: the message still goes.
        let (left, other, _) = room()
        left.replyInThread(on: other)
        FakeSite.hold("create_thread")
        say("one", left)
        await wait("first send: the pane closes while the thread is made") { FakeSite.count("create_thread") == 1 }
        left.closeThread()
        check("first send: what waits keeps the thread", left.unmadeThreads[root] != nil)
        FakeSite.release("create_thread", #"{"thread_id": "root-1"}"#)
        await wait("first send: and still goes out") { left.outbox[root]?.isEmpty == true && left.unmadeThreads.isEmpty }
        left.stop()
    }

    private static func checkMakingFails() async {
        let (session, message, connection) = room()
        session.replyInThread(on: message)
        FakeSite.answer("create_thread", nil)
        say("one", session)
        say("two", session)
        await wait("failure: every waiting row fails with the reason") { failures(session).count == 2 }
        await rest()
        check("failure: nothing sent, the words kept, no notice on top",
              FakeSite.count("send_message") == 0 && session.items(in: root).map(\.message.plainText) == ["one", "two"]
                  && failures(session).allSatisfy { !$0.isEmpty } && session.notice == nil)
        let told = await rooms(session, connection)
        check("failure: one try for both, and still no thread here",
              FakeSite.count("create_thread") == 1 && session.unmadeThreads[root] != nil && !told.contains(root))
        session.closeThread()
        session.replyInThread(on: message)
        check("failure: closed and opened, the rows are there to retry", failures(session).count == 2)

        FakeSite.answer("create_thread", #"{"thread_id": "root-1"}"#)
        if let item = session.outbox[root]?.first?.item { session.retry(item) }
        await wait("failure: Retry makes the thread and sends") { FakeSite.count("send_message") == 1 && session.unmadeThreads.isEmpty }
        check("failure: the other row waits for its own Retry", failures(session).count == 1)
        session.stop()

        let (other, again, _) = room()
        other.replyInThread(on: again)
        FakeSite.answer("create_thread", nil)
        say("one", other)
        await wait("failure: a row to discard") { failures(other).count == 1 }
        if let item = other.outbox[root]?.first?.item { other.discard(item) }
        other.closeThread()
        check("failure: discarded and closed, nothing is left", other.unmadeThreads.isEmpty && other.windows[root] == nil)
        other.stop()
    }

    private static func checkMadeElsewhere() async {
        let (session, message, connection) = room()
        session.replyInThread(on: message)
        session.drafts[root] = .init(text: "half a thought")
        session.handle(.messageEdited(MessageEdit(
            channelID: "general", messageID: root, html: message.html, plainText: message.plainText, isEdited: false,
            isThread: true, reactions: [])))
        await wait("made elsewhere: the event turns it into a real thread") {
            session.unmadeThreads.isEmpty && FakeSite.log.contains { $0.method == "get_messages" && $0.text.contains(root) }
        }
        let told = await rooms(session, connection)
        check("made elsewhere: subscribed, still open, and the draft kept",
              session.thread?.id == root && session.drafts[root]?.text == "half a thought"
                  && told.contains(root) && FakeSite.count("create_thread") == 0)
        session.stop()

        // No event: the send is refused, and the message says why.
        let (late, again, _) = room()
        late.replyInThread(on: again)
        FakeSite.answer("create_thread", nil)
        FakeSite.answer(root, #"{"name": "root-1", "channel_id": "general", "owner": "u1", "creation": "2026-12-31 10:00:01", "is_thread": 1}"#)
        FakeSite.answer("get_current_raven_user", #"{"name": "u0"}"#)
        FakeSite.answer("insert", "{}")
        say("one", late)
        await wait("made elsewhere: a refused create joins and sends") {
            FakeSite.count("send_message") == 1 && late.outbox[root]?.isEmpty == true
        }
        check("made elsewhere: in that order, and it is a real thread",
              writes() == ["create_thread", "insert", "send_message"] && late.unmadeThreads.isEmpty)
        late.stop()
    }

    private static func checkFilesAndPollsMake() async {
        let file = FileManager.default.temporaryDirectory.appending(path: "raven-check-\(UUID().uuidString).txt")
        try? Data("ok".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let uploaded = #"{"name": "f1", "file_url": "/private/files/note.txt", "file_name": "note.txt", "file_size": 2}"#

        let (session, message, _) = room()
        session.replyInThread(on: message)
        FakeSite.answer("upload_file", nil)
        session.stageFiles([file], in: root)
        await wait("file: an upload fails before any thread") { session.drafts[root]?.files.first?.isFailed == true }
        session.removeStagedFile(session.drafts[root]!.files[0].id, in: root)
        FakeSite.hold("upload_file")
        session.stageFiles([file], in: root)
        await wait("file: it is on its way") { FakeSite.count("upload_file") > 1 }
        session.send(in: root)
        await rest()
        check("file: no thread while it uploads", FakeSite.count("create_thread") == 0)
        FakeSite.answer("send_message_with_attachments", #"[{"name": "a1", "channel_id": "root-1", "owner": "u0", "creation": "2026-12-31 12:00:01", "message_type": "File", "file": "/private/files/note.txt"}]"#)
        FakeSite.release("upload_file", uploaded)
        await wait("file: then the thread is made and the file sent") { session.outbox[root]?.isEmpty == true }
        check("file: in that order", writes() == ["create_thread", "send_message_with_attachments"] && session.unmadeThreads.isEmpty)
        session.stop()

        let (poll, again, _) = room()
        poll.replyInThread(on: again)
        FakeSite.answer("create_poll", #""p1""#)
        let form = CreatePollForm()
        form.question = "Which?"
        (form.options[0].text, form.options[1].text) = ("This", "That")
        var closed = 0
        await form.create(in: root, of: poll) { closed += 1 }
        check("poll: the thread is made first", writes() == ["create_thread", "create_poll"] && closed == 1 && poll.unmadeThreads.isEmpty)
        await wait("poll: and loaded") { FakeSite.log.contains { $0.method == "get_messages" && $0.text.contains(root) } }
        poll.stop()

        let (both, third, _) = room()
        both.replyInThread(on: third)
        FakeSite.answer("create_poll", #""p1""#)
        FakeSite.hold("create_thread")
        say("one", both)
        let second = CreatePollForm()
        second.question = "Which?"
        (second.options[0].text, second.options[1].text) = ("This", "That")
        let creating = Task { await second.create(in: root, of: both) {} }
        await wait("poll: with a send, one thread is asked for") { FakeSite.count("create_thread") == 1 }
        await rest()
        check("poll: and neither goes before it", writes() == ["create_thread"])
        FakeSite.release("create_thread", #"{"thread_id": "root-1"}"#)
        await creating.value
        await wait("poll: then both go") { FakeSite.count("create_poll") == 1 && FakeSite.count("send_message") == 1 }
        check("poll: made once", FakeSite.count("create_thread") == 1)
        both.stop()
    }

    private static func checkRootDeleted() async {
        let (session, message, _) = room()
        session.replyInThread(on: message)
        session.handle(.messageDeleted(channelID: "general", messageID: root))
        check("deleted: the pane closes and nothing of it is left",
              session.thread == nil && session.unmadeThreads.isEmpty && session.windows[root] == nil)
        session.stop()

        // My own delete that the site refuses puts the pane back as it was.
        let (mine, own, _) = room(by: "u0")
        mine.replyInThread(on: own)
        FakeSite.answer("delete_messages", nil)
        mine.deleteMessage(own)
        await wait("deleted: a refused delete brings the pane back, still to be made") {
            mine.thread?.id == root && mine.unmadeThreads[root] != nil
        }
        await rest()
        check("deleted: asking nothing about the thread",
              !FakeSite.log.contains { ["get_messages", "get_thread_details"].contains($0.method) && $0.text.contains(root) })
        mine.stop()
    }

    // MARK: Double click

    /// A click number `count` on a window that is never on screen, after the ones before it, as a mouse gives them:
    /// AppKit counts on that. Through the app's own queue, as real ones go.
    private static func click(_ window: NSWindow, at point: NSPoint, count: Int = 2, flags: NSEvent.ModifierFlags = []) {
        for number in 1...count {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: number, pressure: 1)!,
                    atStart: false)
            }
            // A view that tracks the mouse takes the mouse-up out of the queue itself.
            while let event = NSApp.nextEvent(
                matching: [.leftMouseDown, .leftMouseUp], until: .now, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        }
        // Or the checks that follow would open their threads as by mouse, with motion.
        NSApp.postEvent(NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            subtype: 0, data1: 0, data2: 0)!, atStart: false)
        _ = NSApp.nextEvent(matching: .applicationDefined, until: .now, inMode: .default, dequeue: true)
    }

    private static func checkDoubleClick() async {
        let session = syntheticSession()
        func item(_ id: String, _ minute: Int, _ change: (inout Message) -> Void = { _ in }) -> TranscriptItem {
            var message = Message(
                id: id, channelID: "general", authorID: "u1", html: "<p>Which database should we use?</p>",
                plainText: "Which database should we use?", createdAt: "2026-12-31 10:\(minute):00.000000")
            change(&message)
            return TranscriptItem(message: message, id: id)
        }
        var items = [
            item("text", 10),
            item("chip", 11) { $0.reactions = [Reaction(value: "👍", key: "👍", userIDs: ["u2"])] },
            item("file", 12) { ($0.kind, $0.filePath, $0.fileSize) = (.file, "/private/files/a.pdf", 1000) },
            item("poll", 13) { ($0.kind, $0.pollID) = (.poll, "p") },
            item("quote", 14) { $0.quote = .init(messageID: "text", authorID: "u1", preview: "Which database?") },
            item("code", 15) { $0.html = "<pre><code>let x = 1</code></pre>" },
            item("thread", 16) { $0.isThread = true },
            item("channel", 17) { $0.html = #"<p><span data-type="channelMention" data-id="design">#design</span></p>"# },
            item("system", 18) { $0.kind = .system },
            item("waiting", 19),
        ]
        items[items.count - 1].state = .sending
        var opened: [String] = [], reactions = 0, channels: [String] = []
        var actions = TranscriptActions(
            loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in }, react: { _, _ in reactions += 1 },
            openThread: { _ in }, openChannel: { channels.append($0) }, openInBrowser: { _ in },
            loadData: { _ in throw CancellationError() }, replyInThread: { opened.append($0.id) }, threadAppeared: { _ in })
        actions.files = session.attachments
        let view = TranscriptView(
            channelID: "general", items: items, users: session.users, channelNames: session.channelNames,
            currentUserID: session.me.id, timeZone: .gmt, hasOlder: false, isLoadingOlder: false, firstUnreadID: nil,
            threads: [:], onlineIDs: [], canCreateThread: true, actions: actions)
        let window = OffscreenWindow(
            contentRect: NSRect(x: -30000, y: -30000, width: 600, height: 1000), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        guard !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) })
        else { return check("double click: the test window is off every screen", false) }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        window.orderFrontRegardless()
        lookKey(window)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            session.stop()
        }
        try? await Task.sleep(for: .milliseconds(600))
        guard let table = views(NSTableView.self, in: host).first, let controller = table.delegate as? TranscriptController
        else { return check("double click: a transcript to check", false) }
        func cell(_ id: String) -> NSView? {
            controller.rows.firstIndex { $0.item?.id == id }.flatMap { table.view(atColumn: 0, row: $0, makeIfNecessary: false) }
        }
        /// The middle of a view of the row, in the window.
        func middle(_ view: NSView) -> NSPoint { view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }
        /// A point of the row: `x` from its left edge, at its height's middle.
        func spot(_ id: String, x: CGFloat) -> NSPoint? {
            cell(id).map { $0.convert(NSPoint(x: x, y: $0.bounds.midY), to: nil) }
        }
        func part(_ id: String, _ name: String) -> NSPoint? {
            cell(id).flatMap { views(PartAnchorView.self, in: $0).first { $0.part == (name.isEmpty ? "" : TranscriptModel.part(id, name)) } }
                .map(middle)
        }

        /// On the words of a row that has its author above them.
        func word(_ id: String, x: CGFloat) -> NSPoint? {
            cell(id).map { $0.convert(NSPoint(x: x, y: $0.bounds.maxY - 16), to: nil) }
        }
        let words = word("text", x: 100)
        guard let words, let blank = spot("text", x: 500) else { return check("double click: a row to click", false) }
        /// What a double click there opens.
        func opens(_ point: NSPoint?, count: Int = 2, flags: NSEvent.ModifierFlags = []) async -> [String] {
            guard let point else { return ["no such place"] }
            opened = []
            click(window, at: point, count: count, flags: flags)
            await rest()
            return opened
        }
        var got = await opens(words)
        check("double click: on the words it opens the thread", got == ["text"])
        check("double click: and selects no word",
              (window.firstResponder as? NSText).map { $0.selectedRange.length == 0 } ?? true)
        got = await opens(blank)
        check("double click: and on the empty part of the row", got == ["text"])
        got = await opens(blank, count: 3)
        check("double click: a third click does nothing more", got == ["text"])
        let one = await opens(blank, count: 1), command = await opens(blank, flags: .command), shift = await opens(blank, flags: .shift)
        check("double click: not one click, and not with a key held", one == [] && command == [] && shift == [])

        let chip = cell("chip").flatMap { views(ChipAnchorView.self, in: $0).first }.map(middle)
        let file = cell("file").flatMap { views(AttachmentSourceView.self, in: $0).first }.map(middle)
        let code = part("code", "")
        let targets: [(String, NSPoint?)] = [
            ("its Save button", part("file", "save")), ("a poll", part("poll", "")), ("a quote", part("quote", "quote")),
            ("the button that copies code", code), ("a thread line", part("thread", "thread")),
        ]
        for (name, point) in targets {
            got = await opens(point)
            check("double click: not on \(name)", got == [])
        }
        // A click on the card asks for the file, which nothing answers.
        got = await opens(file)
        check("double click: not on a file card", got == [])
        let system = await opens(spot("system", x: 300)), waiting = await opens(spot("waiting", x: 500))
        check("double click: nor on a system line, or a message on its way", system == [] && waiting == [])
        got = await opens(spot("chip", x: 500))
        check("double click: beside a reaction it opens", got == ["chip"])
        reactions = 0
        got = await opens(chip)
        check("double click: two quick clicks on a reaction still toggle twice (\(reactions))", reactions == 2 && got == [])

        // A link in the words: its first click follows it, and the second must not open a thread too.
        got = await opens(word("channel", x: 90))
        check("double click: a link is followed (\(channels)) and opens no thread", channels.first == "design" && got == [])
        try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1))
        got = await opens(word("channel", x: 500))
        check("double click: later, beside the link, it does", got == ["channel"])
    }

    /// The whole window: the pane comes with the composer focused, and inside it a double click does nothing.
    private static func checkDoubleClickInWindow() async {
        let (session, _, _) = room()
        guard let (window, host) = realWindow(session, width: 1200, height: 600) else { return }
        defer {
            window.orderOut(nil)
            window.contentView = nil
            session.stop()
        }
        lookKey(window)
        await rest()
        func transcripts() -> [TranscriptController] {
            views(TranscriptNSTableView.self, in: host).compactMap { $0.delegate as? TranscriptController }
        }
        /// The empty part of the row of a message.
        func point(_ id: String, _ controller: TranscriptController) -> NSPoint? {
            let table = controller.table
            guard let row = controller.rows.firstIndex(where: { $0.item?.id == id }) else { return nil }
            let rect = table.rect(ofRow: row)
            return table.convert(NSPoint(x: rect.maxX - 40, y: rect.midY), to: nil)
        }
        guard let channel = transcripts().first, let there = point(root, channel) else { return check("double click: a channel", false) }
        click(window, at: there)
        await wait("double click: the pane opens with its composer focused") {
            session.thread?.id == root && (window.firstResponder as? InputTextView)?.channelID == root
        }
        check("double click: as one opened by mouse, and nothing asked about it",
              session.isThreadOpenedByMouse && FakeSite.log.allSatisfy { !$0.text.contains(root) })

        var reply = reply(2, in: root)
        reply.channelID = root
        session.seed([reply], in: root)
        await rest()
        guard let pane = transcripts().first(where: { $0.rows.contains { $0.item?.id == reply.id } }), let inside = point(reply.id, pane)
        else { return check("double click: a reply in the pane", false) }
        click(window, at: inside)
        await rest()
        check("double click: inside a thread it does nothing", session.thread?.id == root && session.unmadeThreads.count == 1)
    }
}
#endif
