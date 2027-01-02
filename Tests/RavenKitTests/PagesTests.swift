import Foundation
import Testing
@testable import RavenKit

/// Workspaces, threads, notifications, saved messages and presence.
struct PagesTests {
    private func client(_ host: String, _ handler: @escaping StubProtocol.Handler) -> RavenClient {
        StubProtocol.answer(host, handler)
        let credentials = Credentials(siteURL: URL(string: "https://\(host)")!, apiKey: "key", apiSecret: "s")
        return RavenClient(credentials: credentials, session: StubProtocol.session)
    }

    private func replying(_ host: String, _ message: String) -> RavenClient {
        client(host) { _ in .init(body: #"{"message": \#(message)}"#) }
    }

    /// The method name and the query of each request.
    private func calls(_ host: String) -> [(method: String, query: [String: String], body: NSDictionary?)] {
        StubProtocol.seen(host).map { seen in
            let url = URLComponents(string: seen.url)!
            let query = Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            let body = try? JSONSerialization.jsonObject(with: Data(seen.body.utf8)) as? NSDictionary
            return (url.path.replacingOccurrences(of: "/api/method/", with: ""), query, body)
        }
    }

    @Test func workspacesIAmInAreKeptApartFromThoseICanJoin() async throws {
        let client = replying("workspaces.test", """
            [{"name": "Acme", "workspace_name": "Acme Inc", "logo": "/files/a.png", "type": "Public", "workspace_member_name": "m1"},
             {"name": "Open", "type": "Public", "can_only_join_via_invite": 0, "workspace_member_name": null},
             {"name": "Invite", "type": "Public", "can_only_join_via_invite": 1}, {"name": "Closed", "type": "Private"},
             {"workspace_member_name": "m2"}, 7]
            """)
        let list = try await client.workspaces()
        #expect(list.joined == [Workspace(id: "Acme", name: "Acme Inc", logoPath: "/files/a.png", canRejoin: true)])
        #expect(list.joinable == [Workspace(id: "Open", name: "Open", canRejoin: true)])
    }

    @Test func joiningAWorkspaceNamesIt() async throws {
        let client = replying("joinspace.test", "{}")
        try await client.joinWorkspace("Book Club")
        let call = try #require(calls("joinspace.test").first)
        #expect(call.method == "raven.api.workspaces.join_workspace" && call.body == ["workspace": "Book Club"])
    }

    @Test func pinnedChannelsAndMembers() async throws {
        let pins = replying("pins.test", #"{"name": "me", "pinned_channels": [{"channel_id": "a"}, {"idx": 2}]}"#)
        #expect(try await pins.pinnedChannelIDs() == ["a"])
        #expect(try await replying("nopins.test", #"{"name": "me"}"#).pinnedChannelIDs() == [])

        let members = replying("members.test", #"{"bob@x": {"is_admin": 0}, "al@x": {"is_admin": 1}}"#)
        #expect(try await members.memberIDs(of: "a b") == ["al@x", "bob@x"])
        #expect(calls("members.test")[0].query == ["channel_id": "a b"])

        let summary = replying("summary.test", #"{"members": {"b": {"muted": 1}, "a": {"muted": 0, "allow_notifications": 1}, "c": {"allow_notifications": 0}, "d": {}}, "message_count": "3"}"#)
        #expect(try await summary.threadSummary("t") == ThreadSummary(memberIDs: ["a", "b", "c", "d"], replyCount: 3, quietIDs: ["b", "c"]))
        #expect(calls("summary.test")[0].query == ["thread_id": "t"])
    }

    @Test func togglingAPinAnswersWithTheNewList() async throws {
        let client = replying("toggle.test", #"{"name": "me", "pinned_channels": [{"channel_id": "a"}, {"channel_id": "b"}]}"#)
        #expect(try await client.togglePinnedChannel("b") == ["a", "b"])
        #expect(calls("toggle.test")[0].method == "raven.api.raven_channel.toggle_pinned_channel")
        #expect(calls("toggle.test")[0].body == ["channel_id": "b"])
    }

    @Test(arguments: [
        ("design", "design"), ("  Design Review ", "design-review"), ("a  b\tc\u{a0}d", "a-b-c-d"), ("Q3-Plan", "q3-plan"),
        ("डिज़ाइन समीक्षा", "डिज़ाइन-समीक्षा"), ("ÉQUIPE Ünit", "équipe-ünit"), ("企画 会議", "企画-会議"), ("   ", ""), ("", ""),
    ])
    func aChannelNameIsLowerCaseWithHyphens(typed: String, expected: String) {
        #expect(Channel.serverName(typed) == expected)
    }

    @Test(arguments: [
        ("design-review_2", true), ("डिज़ाइन-समीक्षा", true), ("企画-会議", true), ("équipe-१२३", true),
        (String(repeating: "a", count: 50), true), (String(repeating: "a", count: 51), false),
        ("a/b", false), ("a.b", false), ("a?b#c", false), ("what's-new", false), ("party-🎉", false), ("a b", false), ("", false),
    ])
    func aChannelNameKeepsToLettersDigitsAndHyphens(name: String, isAllowed: Bool) {
        #expect(Channel.isAllowedName(name) == isAllowed)
    }

    @Test func creatingAChannelSendsItsDocument() async throws {
        let client = replying("create.test", #"""
            {"name": "Acme-design-review", "channel_name": "design-review", "type": "Private", "workspace": "Acme",
             "channel_description": "Crit & <notes>", "is_direct_message": 0, "is_archived": 0}
            """#)
        let channel = try await client.createChannel(" Design Review", kind: .private, about: "Crit & <notes>", in: "Acme")
        #expect(channel == Channel(
            id: "Acme-design-review", name: "design-review", kind: .private, workspace: "Acme", about: "Crit & <notes>", isAdmin: true))
        let call = try #require(calls("create.test").first)
        #expect(call.method == "frappe.client.insert" && call.body == ["doc": [
            "doctype": "Raven Channel", "channel_name": "design-review", "type": "Private", "workspace": "Acme",
            "channel_description": "Crit & <notes>",
        ]])
    }

    @Test func aTakenNameComesBackInTheServersWords() async {
        StubProtocol.answer("taken.test") { _ in
            .init(status: 417, body: #"{"_server_messages": "[\"{\\\"message\\\": \\\"A channel with this name already exists.\\\"}\"]"}"#)
        }
        // A secret of its own: the helper's one letter would be blanked out of the message.
        let credentials = Credentials(siteURL: URL(string: "https://taken.test")!, apiKey: "key", apiSecret: "secret-9f2")
        let client = RavenClient(credentials: credentials, session: StubProtocol.session)
        await #expect(throws: RavenError.server(status: 417, message: "A channel with this name already exists.")) {
            try await client.createChannel("general", kind: .public, about: "", in: "Acme")
        }
    }

    @Test func makingAWorkspaceIsAskedFirstAndSendsItsDocument() async throws {
        #expect(try await replying("maynot.test", #"{"has_permission": false}"#).canCreateWorkspace() == false)
        let may = replying("may.test", #"{"has_permission": true}"#)
        #expect(try await may.canCreateWorkspace())
        let asked = try #require(calls("may.test").first)
        #expect(asked.method == "frappe.client.has_permission")
        #expect(asked.query == ["doctype": "Raven Workspace", "docname": "", "perm_type": "create"])

        let client = replying("newspace.test", #"{"name": "Design Guild", "workspace_name": "Design Guild", "logo": null}"#)
        let workspace = try await client.createWorkspace("Design Guild", kind: .private, about: "Crit")
        #expect(workspace == Workspace(id: "Design Guild", name: "Design Guild"))
        let call = try #require(calls("newspace.test").first)
        #expect(call.method == "frappe.client.insert" && call.body == ["doc": [
            "doctype": "Raven Workspace", "workspace_name": "Design Guild", "type": "Private", "description": "Crit",
        ]])
    }

    @Test func threadListsAskForTheRightThing() async throws {
        let client = replying("threads.test", "[]")
        _ = try await client.threads(.mine, search: "", unreadOnly: false, offset: 0, limit: 10)
        _ = try await client.threads(.mine, search: "a&b +", unreadOnly: true, offset: 20, limit: 5)
        _ = try await client.threads(.other, search: "", unreadOnly: false, offset: 0, limit: 10)
        // No request: a thread I am not in cannot be unread.
        #expect(try await client.threads(.other, search: "", unreadOnly: true, offset: 0, limit: 10).isEmpty)

        let seen = calls("threads.test")
        #expect(seen.map(\.method) == [
            "raven.api.threads.get_all_threads", "raven.api.threads.get_all_threads", "raven.api.threads.get_other_threads",
        ])
        #expect(seen[0].query == ["is_ai_thread": "0", "fetch_members": "false", "start_after": "0", "limit": "10"])
        #expect(seen[1].query == [
            "is_ai_thread": "0", "fetch_members": "false", "start_after": "20", "limit": "5", "content": "a&b +",
            "only_show_unread": "true",
        ])
    }

    @Test func threadRowsSkipBadAndAIThreads() async throws {
        let client = replying("rows.test", """
            [{"name": "t1", "thread_message_id": "t1", "channel_id": "c", "owner": "o", "creation": "1", "workspace": "W",
              "last_message_timestamp": "2", "reply_count": "4", "is_dm_thread": 1, "message_type": "Text", "text": "<p>Hi</p>",
              "content": "Hi"},
             {"name": "ai", "channel_id": "c", "owner": "o", "creation": "1", "is_ai_thread": 1},
             {"name": "gone", "thread_message_id": null, "channel_id": null, "owner": null, "creation": null},
             {"name": "t2", "channel_id": "c", "owner": "o", "creation": "1", "reply_count": -5}, "junk", null]
            """)
        let items = try await client.threads(.mine, search: "", unreadOnly: false, offset: 0, limit: 10)
        try #require(items.map(\.id) == ["t1", "t2"])
        #expect(items[0].root.channelID == "c" && items[0].root.isThread && items[0].root.plainText == "Hi")
        #expect(items[0].workspace == "W" && items[0].lastReplyAt == "2" && items[0].replyCount == 4 && items[0].isDirectMessage)
        #expect(items[1].replyCount == 0 && !items[1].isDirectMessage && items[1].lastReplyAt == nil)
    }

    @Test func unreadThreadCounts() async throws {
        let client = replying("unread.test", #"[{"name": "a", "unread_count": "2"}, {"name": "b", "unread_count": 0}, {"unread_count": 3}]"#)
        #expect(try await client.unreadThreads() == ["a": 2])
    }

    @Test func notificationsDecodeAndFindTheParentOfAThread() async throws {
        let client = client("notes.test") { url in
            if url.path().hasSuffix("get_message_batch") {
                return .init(body: #"{"message": [{"name": "root", "channel_id": "parent"}]}"#)
            }
            return .init(body: """
                {"message": [
                 {"notification_type": "mention", "name": "m1", "is_read": 0, "message_id": "a", "channel_id": "root",
                  "is_thread": 1, "owner": "o", "is_bot_message": 1, "bot": "robot", "creation": "3",
                  "text": "<p>x</p>", "content": null},
                 {"notification_type": "reaction", "name": "b", "is_read": "1", "message_id": "b", "channel_id": "c",
                  "is_thread": 0, "owner": "me", "creation": "2", "content": "Done", "reactors": ["bob", "al"],
                  "reactions": [{"reaction": "🎉", "is_custom": 0}, {"reaction": "👍"}]},
                 {"notification_type": "reaction", "message_id": "c", "channel_id": "c", "creation": "1",
                  "reactors": ["bob"], "reactions": [{"reaction": "/files/x.png", "is_custom": 1}], "message_type": "Image"},
                 {"notification_type": "reaction", "message_id": "d", "channel_id": "c", "creation": "1", "reactors": []},
                 {"notification_type": "poll", "message_id": "e", "channel_id": "c", "creation": "1"},
                 {"notification_type": "mention", "message_id": "f"}
                ]}
                """)
        }
        let items = try await client.notifications(offset: 5, limit: 20)
        try #require(items.map(\.id) == ["mention-m1", "reaction-b", "reaction-c"])
        #expect(items[0] == NotificationItem(
            id: "mention-m1", kind: .mention, senderID: "robot", createdAt: "3", isRead: false, messageID: "a",
            channelID: "root", parentChannelID: "parent", preview: "x"))
        #expect(items[1].kind == .reaction("🎉") && items[1].senderID == "bob" && items[1].isRead && items[1].preview == "Done")
        #expect(items[1].parentChannelID == nil)
        #expect(items[2].kind == .reaction("") && items[2].preview == "Photo")
        let seen = calls("notes.test")
        #expect(seen[0].query == ["start": "5", "limit": "20"])
        #expect(seen.dropFirst().map(\.query) == [["message_id": "root"]])
        _ = try await client.notifications(.reaction, unreadOnly: true, offset: 0, limit: 20)
        #expect(calls("notes.test").contains {
            $0.query == ["start": "0", "limit": "20", "notification_type": "reaction", "unread_only": "1"]
        })
    }

    @Test func savedMessagesKnowTheirThread() async throws {
        let client = replying("saved.test", """
            [{"name": "a", "channel_id": "t", "owner": "o", "creation": "2", "is_thread": 1, "parent_channel_id": "c"},
             {"name": "b", "channel_id": "c", "owner": "o", "creation": "1", "is_thread": 0, "parent_channel_id": "c"}, {}]
            """)
        let items = try await client.savedMessages(offset: 0, limit: 0)
        #expect(items.map(\.id) == ["a", "b"] && items.map(\.parentChannelID) == ["c", nil])
        #expect(items.allSatisfy { !$0.message.isThread })
        #expect(calls("saved.test")[0].query == ["start": "0", "limit": "1"])
    }

    @Test func writesSendTheRightBody() async throws {
        let client = client("writes.test") { url in
            switch url.path().split(separator: "/").last {
            case "raven.api.raven_users.get_current_raven_user": .init(body: #"{"message": {"name": "me@x"}}"#)
            case "raven.api.threads.create_thread": .init(body: #"{"message": {"channel_id": "c", "thread_id": "m"}}"#)
            case "raven.api.raven_channel.create_direct_message_channel": .init(body: #"{"message": "dm1"}"#)
            default: .init(body: #"{"message": "ok"}"#)
            }
        }
        #expect(try await client.createThread(on: "m") == "m")
        try await client.join("t")
        try await client.leave("t")
        #expect(try await client.openDirectMessage(with: "bob@x") == "dm1")
        try await client.markAllNotificationsRead()
        try await client.reportActive(true)
        try await client.reportActive(false)

        let posts = calls("writes.test").filter { $0.body != nil }
        #expect(posts.map(\.method) == [
            "raven.api.threads.create_thread", "frappe.client.insert", "raven.api.raven_channel.leave_channel",
            "raven.api.raven_channel.create_direct_message_channel", "raven.api.notifications.mark_all_notifications_read",
            "raven.api.user_availability.refresh_user_active_state", "raven.api.user_availability.refresh_user_active_state",
        ])
        #expect(posts.map(\.body) == [
            ["message_id": "m"],
            ["doc": ["doctype": "Raven Channel Member", "channel_id": "t", "user_id": "me@x"]],
            ["channel_id": "t"], ["user_id": "bob@x"], [:], ["deactivate": false], ["deactivate": true],
        ])
    }

    @Test func joiningTwiceIsFineAndOtherRefusalsAreNot() async throws {
        let answer = { (status: Int) in
            self.client("join\(status).test") { url in
                url.path().hasSuffix("insert") ? .init(status: status) : .init(body: #"{"message": {"name": "me"}}"#)
            }
        }
        try await answer(409).join("t")
        await #expect(throws: RavenError.self) { try await answer(403).join("t") }
    }

    @Test func activeUsers() async throws {
        #expect(try await replying("active.test", #"["a", null, "b", "a", 3]"#).activeUserIDs() == ["a", "b"])
    }

    @Test(arguments: ["null", "7", #""x""#, "{}", "true"])
    func aWrongShapeIsABadResponse(message: String) async {
        let client = replying("shape\(message.hashValue).test", message)
        func bad(_ call: () async throws -> some Sendable) async {
            await #expect(throws: RavenError.badResponse) { try await call() }
        }
        await bad { try await client.workspaces() }
        await bad { try await client.canCreateWorkspace() }
        await bad { try await client.threads(.mine, search: "", unreadOnly: false, offset: 0, limit: 1) }
        await bad { try await client.unreadThreads() }
        await bad { try await client.notifications(offset: 0, limit: 1) }
        await bad { try await client.savedMessages(offset: 0, limit: 1) }
        await bad { try await client.activeUserIDs() }
        await bad { try await client.createThread(on: "m") }
        await bad { try await client.threadSummary("t") }
        // An empty object is a fair answer to these two: no members, no pins.
        guard message != "{}" else { return }
        await bad { try await client.memberIDs(of: "c") }
        await bad { try await client.pinnedChannelIDs() }
        // A DM id is a string, so "x" is one.
        if message != #""x""# { await bad { try await client.openDirectMessage(with: "u") } }
    }
}
