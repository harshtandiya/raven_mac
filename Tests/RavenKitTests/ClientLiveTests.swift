import Foundation
import Testing
@testable import RavenKit

/// `.local/testserver.json`, written by `.local/seed.py`. Absent on a fresh checkout.
private struct TestServer: Decodable {
    struct Login: Decodable { var user, key, secret: String }
    var url, socketURL: URL
    var site: String
    var alice, bob: Login
    var channels, messages: [String: String]

    static let file = URL(filePath: #filePath).appending(path: "../../../.local/testserver.json").standardized
    static var exists: Bool { FileManager.default.fileExists(atPath: file.path()) }

    static func load() throws -> TestServer {
        let server = try JSONDecoder().decode(TestServer.self, from: Data(contentsOf: file))
        // Never talk to a real site, whatever the file says.
        try #require(URL.isLocal(host: server.url.host() ?? "") && URL.isLocal(host: server.socketURL.host() ?? ""))
        return server
    }

    func credentials(_ login: Login) -> Credentials {
        Credentials(siteURL: url, apiKey: login.key, apiSecret: login.secret, socketURL: socketURL)
    }
}

/// These change data on the shared server, so they run one by one and clean up after themselves.
/// They write only in `random`, because other work looks at the seeded unread counts elsewhere.
@Suite(.serialized, .enabled(if: TestServer.exists, "no local Raven server"), .timeLimit(.minutes(1)))
struct ClientLiveTests {
    private let server: TestServer
    private let alice: RavenClient
    private let bob: RavenClient
    private let random: String

    init() throws {
        server = try TestServer.load()
        alice = RavenClient(credentials: server.credentials(server.alice))
        bob = RavenClient(credentials: server.credentials(server.bob))
        random = try #require(server.channels["random"])
    }

    @Test func login() async throws {
        let info = try await RavenClient.siteInfo(for: server.url)
        #expect(info.siteName == server.site && info.timeZone.identifier == "Asia/Kolkata" && info.ravenVersion != nil)
        let user = try await alice.currentUser()
        #expect(user.id == server.alice.user && user.fullName == "Alice Tester")
        let users = try await alice.users()
        #expect(users.contains { $0.id == server.bob.user && !$0.isBot && $0.isEnabled })

        var wrong = server.credentials(server.alice)
        wrong.apiSecret = "wrong"
        await #expect(throws: RavenError.notAuthorized) { try await RavenClient(credentials: wrong).currentUser() }
    }

    /// The page that names the KLIPY key takes the API login: its boot is my own, not a guest's.
    @Test func webAppPage() async throws {
        let http = SiteHTTP(siteURL: server.url, credentials: server.credentials(server.alice))
        let boot = try #require(KlipyConfig.boot(in: try await http.webAppPage()))
        #expect((boot["user"] as? [String: Any])?["name"] as? String == server.alice.user)
        let key = boot["klipy_api_key"] as? String
        #expect(try await alice.webBoot()?.klipy?.apiKey == (key?.isEmpty == false ? key : nil))
    }

    /// Only that the method is there and answers: whether a recap is built is the server's business.
    @Test func yearRecap() async throws {
        _ = try await alice.recapYear()
    }

    @Test func channels() async throws {
        let channels = Dictionary(uniqueKeysWithValues: try await alice.channels().map { ($0.id, $0) })
        let general = try #require(channels[server.channels["general"]!])
        #expect(general.name == "general" && general.kind == .public && general.workspace == "Acme" && general.isMember)
        #expect(general.lastMessageAt != nil && general.lastMessagePreview != nil)
        #expect(channels[server.channels["design"]!]?.kind == .private)
        let chat = try #require(channels[server.channels["dm_alice_bob"]!])
        #expect(chat.isDirectMessage && chat.peerID == server.bob.user && chat.workspace == nil)
    }

    @Test func pagesHaveNoGapsAndNoDuplicates() async throws {
        let general = server.channels["general"]!
        var page = try await alice.messages(in: general, limit: 30)
        var messages = page.messages
        var requests = 1
        while page.hasOlder {
            page = try await alice.messages(in: general, before: messages[0].id, limit: 30)
            messages = page.messages + messages
            requests += 1
            try #require(requests < 100)
        }
        let whole = try await alice.messages(in: general, limit: 5000)
        #expect(!whole.hasOlder && requests > 2)
        #expect(messages.map(\.id) == whole.messages.filter { $0.createdAt <= messages.last!.createdAt }.map(\.id))
        #expect(Set(messages.map(\.id)).count == messages.count)
        #expect(messages.map(\.createdAt) == messages.map(\.createdAt).sorted())

        let byID = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
        let image = try #require(byID[server.messages["image"]!])
        #expect(image.kind == .image && image.imageWidth == 480 && image.imageHeight == 320 && image.plainText == "banner.png")
        #expect(byID[server.messages["reply"]!]?.quote?.messageID == server.messages["user_mention"])
        #expect(byID[server.messages["reactions"]!]?.reactions.count == 3)
        #expect(byID[server.messages["edited"]!]?.isEdited == true)
        #expect(byID[server.messages["thread"]!]?.isThread == true)
        #expect(messages[0].kind == .system && messages[0].plainText.hasSuffix("."))

        let picture = try await alice.data(at: try #require(image.filePath))
        #expect(picture.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func forbiddenAndMissingChannels() async throws {
        let secret = server.channels["dm_alice_carol"]!
        let forbidden = await #expect(throws: RavenError.self) { try await bob.messages(in: secret) }
        guard case .server(403, let text) = forbidden else { Issue.record("got \(String(describing: forbidden))"); return }
        #expect(!text.contains("<") && !text.isEmpty)
        await #expect(throws: RavenError.server(status: 404, message: "Raven Channel nope not found")) {
            try await alice.messages(in: "nope")
        }
    }

    @Test func messageTravelsOverTheSocket() async throws {
        let connection = RealtimeConnection(credentials: server.credentials(server.alice), siteName: server.site)
        let log = EventLog(connection)
        await connection.subscribe(to: random)
        await connection.start()
        try await eventually { log.all.first == "connected" }

        try await cleaningUp { sent in
            // The server has no answer for a subscription, so send until one arrives.
            for number in 1...10 where !log.all.contains(where: { $0.hasPrefix("message \(random): live ") }) {
                sent.append(try await bob.send(html: "<p>live \(number)</p>", to: random).id)
                try? await eventually(within: 1) { log.all.contains("message \(random): live \(number)") }
            }
            #expect(log.all.contains { $0.hasPrefix("message \(random): live ") })
            let id = try #require(sent.last)
            // Goes to the "Raven User" room, so this proves the other subscription.
            try await eventually { log.all.contains("activity \(random)") }

            let reply = try await alice.send(html: "<p>a &amp; b</p>", to: random, replyingTo: id)
            sent.append(reply.id)
            #expect(reply.plainText == "a & b" && reply.quote?.authorID == server.bob.user && reply.authorID == server.alice.user)

            try await alice.toggleReaction("🎉", on: id)
            try await eventually { log.all.contains("reactions \(id): 🎉") }
            #expect(try await reactions(of: id) == [Reaction(value: "🎉", key: "🎉", userIDs: [server.alice.user])])
            try await alice.toggleReaction("🎉", on: id)
            try await eventually { log.all.contains("reactions \(id): ") }
            #expect(try await reactions(of: id) == [])
        }
        try await eventually { log.all.contains { $0.hasPrefix("delete ") } }
        await connection.stop()
        try await eventually { log.isFinished }
    }

    @Test func markReadLowersTheUnreadCount() async throws {
        try await cleaningUp { sent in
            let before = try await alice.unreadCounts()[random] ?? 0
            let message = try await bob.send(html: "<p>unread</p>", to: random)
            sent.append(message.id)
            #expect(try await alice.unreadCounts()[random] == before + 1)
            // Reading a page must not count as a visit.
            _ = try await alice.messages(in: random)
            #expect(try await alice.unreadCounts()[random] == before + 1)
            try await alice.markRead(random, upTo: message.createdAt)
            #expect(try await alice.unreadCounts()[random] == nil)
        }
    }

    /// Threads, notifications, saved messages, presence and their events. Messages and threads go away after.
    @Test func threadsNotificationsSavedAndPresence() async throws {
        let connection = RealtimeConnection(credentials: server.credentials(server.alice), siteName: server.site)
        let log = EventLog(connection)
        await connection.subscribe(to: random)
        await connection.start()
        try await eventually { log.all.first == "connected" }
        let asAlice = SiteHTTP(siteURL: server.url, credentials: server.credentials(server.alice))
        let asBob = SiteHTTP(siteURL: server.url, credentials: server.credentials(server.bob))
        let me = server.alice.user

        #expect(try await alice.workspaces().joined.contains { $0.id == "Acme" })
        #expect(try await alice.memberIDs(of: random).contains(server.bob.user))
        #expect(try await alice.openDirectMessage(with: server.bob.user) == server.channels["dm_alice_bob"])

        let pinned = try await alice.pinnedChannelIDs()
        if !pinned.contains(random) {
            try await asAlice.post("raven.api.raven_channel.toggle_pinned_channel", ["channel_id": random])
            let now = try await alice.pinnedChannelIDs()
            try await asAlice.post("raven.api.raven_channel.toggle_pinned_channel", ["channel_id": random])
            #expect(now == pinned.union([random]))
        }

        var threads: [String] = []
        var replies: [String] = []
        try await cleaningUp { sent in
            // The server has no answer for a subscription, so send until one arrives.
            for number in 1...10 where !log.all.contains(where: { $0.hasPrefix("message \(random): probe ") }) {
                sent.append(try await bob.send(html: "<p>probe \(number)</p>", to: random).id)
                try? await eventually(within: 1) { log.all.contains("message \(random): probe \(number)") }
            }
            do {
                let token = "kit\(Int.random(in: 100_000...999_999))"
                let theirs = try await alice.send(html: "<p>\(token) one</p>", to: random)
                let mine = try await alice.send(html: "<p>\(token) two</p>", to: random)
                sent += [theirs.id, mine.id]

                // Somebody else makes a thread on my message: the live edit says so.
                threads.append(theirs.id)
                #expect(try await bob.createThread(on: theirs.id) == theirs.id)
                try await eventually { log.all.contains("edit \(theirs.id) in thread") }
                #expect(try await alice.messages(in: random).messages.first { $0.id == theirs.id }?.isThread == true)
                let summary = try await alice.threadSummary(theirs.id)
                #expect(Set(summary.memberIDs) == [me, server.bob.user] && summary.replyCount == 0)

                threads.append(mine.id)
                #expect(try await alice.createThread(on: mine.id) == mine.id)
                try await eventually { log.all.contains("edit \(mine.id) in thread") }
                #expect(try await alice.threadSummary(mine.id).memberIDs == [me])

                try await bob.join(mine.id)
                try await bob.join(mine.id)
                let mention = #"<p><span class="mention" data-type="userMention" data-id="\#(me)">@Alice</span> look</p>"#
                let reply = try await bob.send(html: mention, to: mine.id)
                replies.append(reply.id)
                try await eventually { log.all.contains("thread reply \(mine.id): 1") }
                try await eventually { log.all.contains("unread thread \(mine.id)") }
                #expect(try await alice.unreadThreads()[mine.id] == 1)

                let unread = try await alice.threads(.mine, search: token, unreadOnly: true, offset: 0, limit: 10)
                let item = try #require(unread.first { $0.id == mine.id })
                #expect(unread.count == 1 && item.replyCount == 1 && item.root.channelID == random && item.root.isThread)
                #expect(item.workspace == "Acme" && !item.isDirectMessage && item.lastReplyAt != nil)
                #expect(item.root.plainText == "\(token) two" && item.root.authorID == me)

                let second = try await bob.send(html: "<p>again</p>", to: mine.id)
                try await eventually { log.all.contains("thread reply \(mine.id): 2") }
                try await asBob.post("raven.api.raven_message.delete_messages", ["message_ids": [second.id]])
                try await eventually { log.all.contains("thread reply \(mine.id): 1 after delete") }

                try await alice.markRead(mine.id, upTo: second.createdAt)
                #expect(try await alice.unreadThreads()[mine.id] == nil)

                try await alice.leave(mine.id)
                let other = try await alice.threads(.other, search: token, unreadOnly: false, offset: 0, limit: 10)
                #expect(other.map(\.id) == [mine.id])
                #expect(try await alice.threads(.mine, search: token, unreadOnly: false, offset: 0, limit: 10).map(\.id) == [theirs.id])
                try await alice.join(mine.id)
                #expect(try await alice.threadSummary(mine.id).memberIDs.contains(me))
                #expect(try await alice.threads(.other, search: token, unreadOnly: false, offset: 0, limit: 10).isEmpty)

                try await bob.toggleReaction("🎉", on: theirs.id)
                let notifications = try await alice.notifications(offset: 0, limit: 20)
                let mentioned = try #require(notifications.first { $0.messageID == reply.id })
                #expect(mentioned.kind == .mention && mentioned.senderID == server.bob.user && !mentioned.isRead)
                #expect(mentioned.channelID == mine.id && mentioned.parentChannelID == random)
                #expect(mentioned.preview.contains("look") && !mentioned.preview.contains("<"))
                let reacted = try #require(notifications.first { $0.messageID == theirs.id })
                #expect(reacted.kind == .reaction("🎉") && reacted.senderID == server.bob.user)
                #expect(reacted.channelID == random && reacted.parentChannelID == nil && reacted.preview == "\(token) one")

                // Mark all on Bob, so Alice's seeded unread notifications stay as they are.
                let forBob = #"<p><span class="mention" data-type="userMention" data-id="\#(server.bob.user)">@Bob</span></p>"#
                let note = try await alice.send(html: forBob, to: random)
                sent.append(note.id)
                #expect(try await bob.notifications(offset: 0, limit: 5).first { $0.messageID == note.id }?.isRead == false)
                try await bob.markAllNotificationsRead()
                #expect(try await bob.notifications(offset: 0, limit: 5).first { $0.messageID == note.id }?.isRead == true)

                try await asAlice.post("raven.api.raven_message.save_message", ["message_id": reply.id, "add": "Yes"])
                let saved = try await alice.savedMessages(offset: 0, limit: 20).first { $0.id == reply.id }
                try await asAlice.post("raven.api.raven_message.save_message", ["message_id": reply.id, "add": "No"])
                #expect(saved?.parentChannelID == random && saved?.message.channelID == mine.id)

                try await alice.reportActive(true)
                #expect(try await alice.activeUserIDs().contains(me))
                try await eventually { log.all.contains("presence \(me): true") }
                try await alice.reportActive(false)
                #expect(try await !alice.activeUserIDs().contains(me))
                try await eventually { log.all.contains("presence \(me): false") }
            } catch {
                Issue.record(error, "events: \(log.all)")
            }
            // Deleting a thread skips its messages' own cleanup, so the replies go first.
            _ = try? await asBob.post("raven.api.raven_message.delete_messages", ["message_ids": replies])
            // Bob is an admin of both threads: of one he made, and of the one Alice left.
            for id in threads {
                _ = try? await asBob.post("frappe.client.delete", ["doctype": "Raven Channel", "name": id])
            }
        }
        for id in threads {
            await #expect(throws: (any Error).self) { try await alice.threadSummary(id) }
        }
        await connection.stop()
    }

    @Test func aLocalBenchNeedsNoSocketAddress() async throws {
        var credentials = server.credentials(server.alice)
        credentials.socketURL = nil
        let connection = RealtimeConnection(credentials: credentials, siteName: server.site)
        let log = EventLog(connection)
        await connection.start()
        try await eventually { log.all.first == "connected" }
        await connection.stop()
    }

    /// Node words this like a crash and Python like a refusal. Both must end as a rejection.
    @Test func badKeyIsRejectedByTheSocket() async throws {
        var wrong = server.credentials(server.alice)
        wrong.apiSecret = "wrong"
        let connection = RealtimeConnection(credentials: wrong, siteName: server.site)
        let log = EventLog(connection)
        await connection.start()
        try await eventually { !log.all.isEmpty }
        #expect(log.all.count == 1 && log.all[0].hasPrefix("rejected: Unauthorized"), "\(log.all)")
        await connection.stop()
    }

    @Test func seededMessagesRoundTripInspection() async throws {
        let general = server.channels["general"]!
        let all = try await alice.messages(in: general, limit: 5000).messages
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        let expectedPass: Set<String> = [
            "inline_code", "code_block", "code_block_no_lang", "user_mention", "channel_mention",
            "unbroken", "emoji_only", "emoji_mixed", "hindi", "arabic", "multi_paragraph",
            "reply", "reactions", "edited", "thread", "marks", "numbers", "quote", "link",
        ]
        let expectedWebOnly: Set<String> = ["bullets"]
        let expectedUnavailable: Set<String> = ["image", "pdf"]
        #expect(server.messages.count >= 20)
        for (name, id) in server.messages.sorted(by: { $0.key < $1.key }) {
            let msg = try #require(byID[id], "missing seeded message \(name)")
            print("inspect \(name): \(String(describing: msg.editInspection).prefix(11))")
            switch msg.editInspection {
            case .editable(let draft):
                #expect(expectedPass.contains(name), "unexpected editable: \(name)")
                // Re-compose and verify round-trip parses equally.
                let recomposed = MessageHTML.compose(draft.text, mentions: draft.mentions)
                #expect(MessageHTML.editableDraft(from: recomposed) == draft, "re-edit unstable for \(name)")
            case .webOnly:
                #expect(expectedWebOnly.contains(name), "unexpected webOnly: \(name) html=\(msg.html)")
            case .unavailable:
                #expect(expectedUnavailable.contains(name), "unexpected unavailable: \(name) kind=\(msg.kind) html=\(msg.html)")
            }
        }
    }

    @Test func editAndDeleteLive() async throws {
        try await cleaningUp { sent in
            let cases: [(name: String, text: String, mentions: [Mention], edit: (String) -> String)] = [
                ("fence", "Intro\n```python\nprint(\"<ok> & 1\")\n```", [], { "x" + $0 }),
                ("inline_code", "Run `bench migrate` now", [], { $0 + "!" }),
                ("bare_link", "See https://example.com/a?x=1&y=2", [], { $0 + " ok" }),
                ("blanks", "Line 1\n\nLine 2", [], { $0 + " end" }),
                ("hindi", "नमस्ते दुनिया", [], { $0 + "।" }),
                ("emoji", "Shipped 🚀🎉 👩🏽‍💻", [], { $0 + "!" }),
                ("literal_tag", "Literal <b>tag</b> here", [], { $0 + "!" }),
            ]
            for sample in cases {
                let html = MessageHTML.compose(sample.text, mentions: sample.mentions)
                let msg = try await alice.send(html: html, to: random)
                sent.append(msg.id)
                let opened = try #require(msg.editableDraft, "failed to open \(sample.name): \(msg.html)")
                #expect(opened.text == sample.text, "text mismatch for \(sample.name)")
                #expect(opened.mentions == sample.mentions, "mentions mismatch for \(sample.name)")

                // Save with one letter added and compare parsed stored HTML (server sanitizes attribute order and &quot;).
                let editedText = sample.edit(opened.text)
                let editedHTML = MessageHTML.compose(editedText, mentions: opened.mentions)
                let updated = try await alice.edit(msg.id, channelID: random, html: editedHTML)
                #expect(updated.isEdited, "isEdited false for \(sample.name)")
                let fetched = try await bob.message(msg.id, channelID: random)
                #expect(MessageHTML.parse(fetched.html) == MessageHTML.parse(editedHTML), "stored HTML mismatch for \(sample.name): \(fetched.html) vs \(editedHTML)")
                #expect(fetched.isEdited)
            }

            // Formats of the web as the site stores them: edited here, or never.
            let webOnly = [
                ("table", "<table><tbody><tr><th><p>A</p></th></tr><tr><td><p>1</p></td></tr></tbody></table>"),
                ("heading", "<h2>title</h2>"),
                ("nested_list", "<ul><li><p>one</p><ul><li><p>two</p></li></ul></li></ul>"),
            ]
            let editable = [
                ("highlight", "<p>a <mark>highlight</mark></p>"),
                ("named_link", #"<p><a href="https://example.com">the docs</a></p>"#),
                ("bold", "<p><strong>bold</strong></p>"),
                ("list", "<ul><li><p>one</p></li></ul>"),
                ("quote_block", "<blockquote><p>quoted</p></blockquote>"),
            ]
            for (name, html) in webOnly + editable {
                let msg = try await alice.send(html: html, to: random)
                sent.append(msg.id)
                let stored = try await bob.message(msg.id, channelID: random)
                if webOnly.contains(where: { $0.0 == name }) {
                    #expect(stored.editInspection == .webOnly, "\(name) offered here: \(stored.html)")
                } else {
                    #expect(stored.editableDraft != nil, "\(name) not offered here: \(stored.html)")
                }
            }

            // Mention edit keeps the message readable and Bob gets 403 on Alice's message.
            let text = "Hello @Bob Builder"
            let range = (text as NSString).range(of: "@Bob Builder")
            let mention = Mention(kind: .user, id: server.bob.user, label: "Bob Builder", range: range)
            let mentionMsg = try await alice.send(html: MessageHTML.compose(text, mentions: [mention]), to: random)
            sent.append(mentionMsg.id)
            let mentionDraft = try #require(mentionMsg.editableDraft)
            #expect(mentionDraft.mentions == [mention])

            let bobEdit = await #expect(throws: RavenError.self) {
                try await bob.edit(mentionMsg.id, channelID: random, html: "<p>nope</p>")
            }
            if case .server(403, _) = bobEdit {} else { Issue.record("expected 403, got \(String(describing: bobEdit))") }

            let bobDelete = await #expect(throws: RavenError.self) {
                try await bob.deleteMessages([mentionMsg.id])
            }
            if case .server(403, _) = bobDelete {} else { Issue.record("expected 403, got \(String(describing: bobDelete))") }

            // Delete thread root also removes the thread channel.
            let root = try await alice.send(html: "<p>root for delete</p>", to: random)
            sent.append(root.id)
            let threadID = try await alice.createThread(on: root.id)
            #expect(threadID == root.id)
            try await alice.deleteMessages([root.id])
            sent.removeAll { $0 == root.id }
            await #expect(throws: (any Error).self) { try await alice.threadSummary(threadID) }
        }
    }

    private func reactions(of id: String) async throws -> [Reaction]? {
        try await alice.messages(in: random).messages.first { $0.id == id }?.reactions
    }

    /// Deletes what the body sent, also when it throws.
    private func cleaningUp(_ body: (inout [String]) async throws -> Void) async throws {
        var sent: [String] = []
        let result: Result<Void, any Error>
        do { result = .success(try await body(&sent)) } catch { result = .failure(error) }
        // Each author deletes their own; the server refuses the others.
        for login in [server.bob, server.alice] {
            let http = SiteHTTP(siteURL: server.url, credentials: server.credentials(login))
            for id in sent { _ = try? await http.post("raven.api.raven_message.delete_messages", ["message_ids": [id]]) }
        }
        let left = try await alice.messages(in: random).messages.map(\.id).filter(sent.contains)
        #expect(left.isEmpty)
        try result.get()
    }
}
