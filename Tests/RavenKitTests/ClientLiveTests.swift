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
