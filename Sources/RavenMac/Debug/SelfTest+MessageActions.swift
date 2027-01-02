#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// Copy Message Link, Save, Mark as Unread and Read By, from the menus to the site.
extension SelfTest {
    private static let markCall = "mark_channel_as_unread", readCall = "track_visit", saveCall = "save_message"

    static func checkMessageActions() async {
        checkMessageMenus()
        await checkSaving()
        await checkMarkUnread()
        await checkMarkUnreadRaces()
        await checkReaders()
    }

    // MARK: Menus

    /// The right-click menu of a message, with "" for a line, as the conversation `id` of the session has it.
    static func menu(_ message: Message, in id: String, _ session: Session) -> (right: [NSMenuItem], more: NSMenu) {
        let model = TranscriptModel()
        model.currentUserID = session.me.id
        model.canModifyMessages = true
        model.rules = session.messageRules(in: id)
        model.polls = session.polls
        model.actions = TranscriptActions(
            loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in }, react: { _, _ in },
            openThread: { _ in }, openChannel: { _ in }, openInBrowser: { _ in }, loadData: { _ in Data() },
            replyInThread: { _ in }, threadAppeared: { _ in })
        let controller = TranscriptController(model: model)
        defer { controller.stop() }
        let row = TranscriptRow(id: "m", content: .message(TranscriptItem(message: message, id: message.id), date: .now, isFirst: true))
        let toolbar = HoverToolbar(message: message, canCreateThread: false, canModify: true, model: model)
        let isOwn = message.authorID == session.me.id
        return (controller.menuForChecks(row)?.items ?? [], NSHostingMenu(rootView: toolbar.moreItems(message, isOwnModifiable: isOwn)))
    }

    private static func checkMessageMenus() {
        let session = syntheticSession()
        session.channels["dm0"] = Channel(id: "dm0", name: "dm", isDirectMessage: true, peerID: "u0")
        let link = "Copy Message Link", forward = "Forward…", pin = "Pin", save = "Save", unread = "Mark as Unread", readers = "Read By…"
        let remind = "Remind Me"
        let new = Set(MessageCommand.allCases.map(\.title) + [remind])
        let theirs = message(1, by: "u1"), mine = message(2, by: "u0")
        func expect(_ name: String, _ message: Message, in id: String, _ titles: [String]) {
            let (right, more) = menu(message, in: id, session)
            let inRight = right.map(\.title).filter(new.contains), inMore = items(more).map(\.title).filter(new.contains)
            check("message menu: \(name)", inRight == titles && inMore == titles)
            if inRight != titles || inMore != titles { print("      right click: \(inRight), More: \(inMore)") }
        }
        expect("another's message in a channel", theirs, in: "general", [link, forward, pin, save, remind, unread, readers])
        expect("mine cannot become unread", mine, in: "general", [link, forward, pin, save, remind, readers])
        expect("a DM has no link", theirs, in: "dm1", [forward, pin, save, remind, unread, readers])
        expect("my own DM has no readers either", mine, in: "dm0", [forward, pin, save, remind])
        expect("an open channel, a member or not", theirs, in: "random", [link, forward, pin, save, remind, unread, readers])
        expect("not where I am no member", theirs, in: "news", [link, forward, save, remind, readers])
        session.seed([theirs], in: "general")
        session.openThread(theirs)
        expect("a thread is not marked", theirs, in: theirs.id, [link, forward, save, remind, readers])
        var saved = theirs
        saved.savedBy = ["u0", "u2"]
        expect("a saved one offers Unsave", saved, in: "general", [link, forward, pin, "Unsave", remind, unread, readers])
        var poll = theirs
        poll.kind = .poll
        expect("a poll not loaded may be anonymous, and no poll is forwarded", poll, in: "general", [link, pin, save, remind, unread])
        let option = PollOption(id: "o", text: "Yes")
        session.polls[poll.id] = .loaded(Poll(id: "p", ownerID: "u1", question: "?", isAnonymous: true, options: [option]))
        expect("an anonymous poll has no readers", poll, in: "general", [link, pin, save, remind, unread])
        session.polls[poll.id] = .loaded(Poll(id: "p", ownerID: "u1", question: "?", options: [option]))
        expect("an open poll has", poll, in: "general", [link, pin, save, remind, unread, readers])
        session.account.profile.sendsReadReceipts = false
        expect("who hides receipts sees none", theirs, in: "general", [link, forward, pin, save, remind, unread])
        session.account.profile.sendsReadReceipts = true

        let order = menu(mine, in: "general", session).right.map(\.title)
        check("message menu: reply, copy, mark, browser, own", order == [
            "Reply", "", "Copy Text", link, "", forward, pin, save, remind, readers, "", "Open in Browser", "", "Edit", "Delete…",
        ])
        print("      \(order)")
        check("message menu: every symbol exists",
              MessageCommand.allCases.allSatisfy { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil) != nil })
        session.stop()
    }

    static func messageMenuScene() -> AnyView {
        let session = syntheticSession()
        var theirs = message(1, by: "u1")
        theirs.html = #"<p><a href="https://example.com/a">a link</a></p>"#
        return drawnMenus([
            ("Another's, with a link", menu(theirs, in: "general", session).right),
            ("Mine", menu(message(2, by: "u0"), in: "general", session).right),
            ("In a DM", menu(message(3, by: "u1"), in: "dm1", session).right),
        ])
    }

    // MARK: Save

    private static func checkSaving() async {
        let session = syntheticSession(client: FakeSite.client())
        session.seed([message(1), message(2), message(3)], in: "general")
        session.savedList.seed([SavedItem(message: message(3)), SavedItem(message: message(1))])
        func isSaved() -> Bool { session.windows["general"]?.items[1].message.isSaved(by: "u0") == true }
        func listed() -> [String] { session.savedList.items.map(\.id) }
        func now() -> Message { session.windows["general"]!.items[1].message }

        FakeSite.hold(saveCall)
        session.perform(.save, on: now())
        check("save: at once on the row and in its place in the list", isSaved() && listed() == ["m3", "m2", "m1"])
        session.perform(.unsave, on: now())
        await wait(until: { FakeSite.count(saveCall) == 1 })
        session.handle(.messageSaved(channelID: "general", messageID: "m2", userIDs: []))
        check("save: an older event does not undo it while it runs", isSaved())
        FakeSite.release(saveCall, nil)
        await wait("save: a refusal says so") { session.notice?.hasPrefix("Couldn't save the message.") == true }
        check("save: and moves back", !isSaved() && listed() == ["m3", "m1"] && FakeSite.count(saveCall) == 1)
        check("save: the request", FakeSite.bodies(saveCall).first.map { $0.contains(#""add":"Yes""#) && $0.contains(#""message_id":"m2""#) } == true)

        await wait(until: { session.busyIDs.isEmpty })
        session.handle(.messageSaved(channelID: "general", messageID: "m2", userIDs: ["u0", "u1"]))
        check("save: one from the web shows here", isSaved() && listed() == ["m3", "m2", "m1"])
        session.handle(.messageEdited(MessageEdit(
            channelID: "general", messageID: "m2", html: "<p>new</p>", plainText: "new", isEdited: true, isThread: false, reactions: [])))
        check("save: an edit keeps it", isSaved() && now().plainText == "new")
        session.handle(.messageSaved(channelID: "general", messageID: "m2", userIDs: ["u1"]))
        check("save: and unsaved there", !isSaved() && listed() == ["m3", "m1"])
        session.stop()
    }

    // MARK: Mark as unread

    private static let marked = #"{"unread_count": 2, "last_visit": "2026-12-31 10:00:02.999999", "mark_id": "x"}"#

    /// A channel in front with four messages, all seen. The last is mine.
    private static func readSession() -> Session {
        let session = syntheticSession(client: FakeSite.client())
        session.seed([message(1), message(2), message(3), message(4), message(5, by: "u0")], in: "general")
        session.seed([reply(1, in: "design")], in: "design")
        session.isWindowActive = true
        session.select("general")
        session.didSee(message(5, by: "u0"))
        return session
    }

    private static func checkMarkUnread() async {
        let session = readSession()
        FakeSite.answer(markCall, marked)
        FakeSite.answer(readCall, "true")
        session.perform(.markUnread, on: message(3))
        check("mark unread: count and divider at once, mine not counted",
              session.unread["general"] == 2 && session.firstUnreadIDs["general"] == "m3")
        check("mark unread: the read that waited is dropped", session.unsentReads["general"] == nil)
        await wait("mark unread: the site confirms") { session.unsentMarks.isEmpty }
        session.flushReads()
        session.didSee(message(5, by: "u0"))
        session.isWindowActive = false
        session.didSee(message(5, by: "u0"))
        session.isWindowActive = true
        check("mark unread: on screen, and coming back to the app, read nothing",
              session.unread["general"] == 2 && session.unsentReads.isEmpty && FakeSite.count(readCall) == 0)

        session.handle(.messageCreated(message(6)))
        session.handle(.channelActivity(ChannelActivity(
            channelID: "general", kind: .newMessage, senderID: "bob", isDirectMessage: false, at: message(6).createdAt, preview: nil)))
        await wait("mark unread: a new message counts too") { session.unread["general"] == 3 }
        check("mark unread: under the same divider", session.firstUnreadIDs["general"] == "m3")

        session.select("design")
        session.select("general")
        check("mark unread: back in the channel the divider is there", session.firstUnreadIDs["general"] == "m3")
        session.didSee(message(6))
        check("mark unread: and now it is read", session.unread["general"] == nil && session.unsentReads["general"] == message(6).createdAt)

        session.perform(.markUnread, on: message(3))
        session.markAsRead("general")
        check("mark unread: Mark as Read ends it", session.unread["general"] == nil && session.keptUnread.isEmpty)
        session.perform(.markUnread, on: message(3))
        session.drafts["general"] = .init(text: "hello")
        session.send(in: "general")
        check("mark unread: so does sending", session.keptUnread.isEmpty)
        session.stop()
    }

    private static func checkMarkUnreadRaces() async {
        var session = readSession()
        func order() -> [String] { FakeSite.log.map(\.method).filter { [markCall, readCall].contains($0) } }
        FakeSite.hold(readCall)
        FakeSite.hold(markCall)
        session.flushReads()
        await wait(until: { order() == [readCall] })
        session.perform(.markUnread, on: message(3))
        // The fake site answers nothing else, so a few turns are enough for a request that should not be there.
        for _ in 0..<50 { await Task.yield() }
        check("mark unread: waits for a read on its way", order() == [readCall] && session.unread["general"] == 2)
        FakeSite.release(readCall, "true")
        await wait("mark unread: then goes out") { order() == [readCall, markCall] }
        check("mark unread: the read's answer undoes nothing", session.unread["general"] == 2)
        session.markAsRead("general")
        for _ in 0..<50 { await Task.yield() }
        check("mark unread: a later read waits for the mark", order() == [readCall, markCall])
        FakeSite.release(markCall, marked)
        await wait("mark unread: and follows it") { order() == [readCall, markCall, readCall] }
        check("mark unread: the mark's late answer undoes no reading", session.unread["general"] == nil)
        session.stop()

        session = readSession()
        session.perform(.markUnread, on: message(3))
        await wait("mark unread: a refusal says so") { session.notice?.hasPrefix("Couldn't mark it as unread.") == true }
        check("mark unread: and all is as before", session.unread["general"] == nil && session.firstUnreadIDs["general"] == nil
            && session.keptUnread.isEmpty && session.unsentReads["general"] == message(5).createdAt)
        session.stop()
    }

    // MARK: Read by

    private static func checkReaders() async {
        let session = syntheticSession(client: FakeSite.client())
        FakeSite.answer("get_message_readers", #"[{"user_id": "u2"}, {"user_id": "u1"}]"#)
        session.seed([message(1), message(2)], in: "general")
        session.select("general")
        let window = offscreenWindow(ConversationBody(session: session, id: "general"), width: 600, height: 400)
        defer { window.contentView = nil }
        guard let host = window.contentView, let table = views(TranscriptNSTableView.self, in: host).first,
              let controller = table.delegate as? TranscriptController
        else { return check("read by: a transcript to check", false) }
        await wait(until: { table.numberOfRows > 2 })
        host.layoutSubtreeIfNeeded()
        var shown: (card: ReadersCard, place: NSRect)?
        controller.presentReaders = { shown = ($0, $1) }
        controller.modelForChecks.run(.readers, on: message(2))
        guard let shown else { return check("read by: shows a card", false) }
        let row = controller.rows.firstIndex { $0.item?.id == "m2" }.map { table.rect(ofRow: $0) }
        check("read by: a card over the message", row?.contains(shown.place) == true)
        let ids = try? await shown.card.readers()
        check("read by: in the site's order, for that message", ids == ["u2", "u1"]
            && FakeSite.log.last { $0.method == "get_message_readers" }?.text.contains("message_id=m2") == true)
        session.stop()
    }

    enum ReadersCase { case people, empty, failed }

    static func readersCard(_ kind: ReadersCase) -> AnyView {
        let names = ["Alice Tester", "प्रिया शर्मा", "Bartholomew Maximilian Featherstonehaugh-Worthington", "محمد العبدالله", "佐藤 明日香",
                     "Bob Builder", "Carol Danvers", "박지민", "Erin", "Frank"]
        let model = TranscriptModel()
        model.users = Dictionary(uniqueKeysWithValues: names.enumerated().map { ("u\($0)", User(id: "u\($0)", fullName: $1)) })
        model.currentUserID = "u0"
        return AnyView(ReadersCard(model: model) {
            switch kind {
            case .people: names.indices.map { "u\($0)" }
            case .empty: []
            case .failed: throw RavenError.offline
            }
        })
    }

    // MARK: Live

    /// Alice saves a message of Bob's, marks it as unread and reads it; Bob sees that she did.
    static func checkMessageActionsLive(_ aliceLogin: Credentials, _ bobLogin: Credentials, room: String) async {
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let there = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier()),
              let sent = try? await bob.client.send(html: "<p>selftest actions \(UUID().uuidString)</p>", to: room)
        else { return check("actions live: sessions open and Bob writes", false) }
        func serverCount() async -> Int? { (try? await alice.client.unreadCounts())?[room] ?? 0 }
        func item(_ session: Session) -> Message? { session.windows[room]?.items.last { $0.message.id == sent.id }?.message }
        for session in [alice, there] {
            session.start()
            session.select(room)
        }
        await wait("actions live: both of Alice's have it") { item(alice) != nil && item(there) != nil }
        // Subscriptions have no confirmation.
        try? await Task.sleep(for: .seconds(2))

        for isSaved in [true, false] {
            guard let message = item(alice) else { break }
            alice.setSaved(isSaved, message)
            await wait("actions live: \(isSaved ? "saved" : "unsaved") on the other device") {
                item(there)?.isSaved(by: there.me.id) == isSaved && alice.busyIDs.isEmpty
            }
            let listed = try? await alice.client.savedMessages(offset: 0, limit: 30)
            check("actions live: and in the site's list", listed?.contains { $0.id == sent.id } == isSaved)
            let page = try? await alice.client.messages(in: room)
            check("actions live: and in the page", page?.messages.last { $0.id == sent.id }?.isSaved(by: alice.me.id) == isSaved)
        }

        alice.isWindowActive = true
        alice.didSee(sent)
        // The read is on its way when the mark is made.
        alice.flushReads()
        alice.markUnread(from: sent)
        await wait("actions live: the site confirms the mark") { alice.unsentMarks.isEmpty }
        alice.didSee(sent)
        alice.flushReads()
        await alice.positionWork[room]?.value
        var count = await serverCount()
        check("actions live: unread here and on the site", alice.unread[room] == 1 && count == 1)
        alice.markAsRead(room)
        await alice.positionWork[room]?.value
        count = await serverCount()
        check("actions live: read again", alice.unread[room] == nil && count == 0)
        let readers = try? await bob.client.readers(of: sent.id)
        check("actions live: Bob sees that Alice read it", readers?.contains(alice.me.id) == true && readers?.contains(bob.me.id) == false)

        await delete([sent.id], as: bob)
        [alice, there, bob].forEach { $0.stop() }
    }
}
#endif
