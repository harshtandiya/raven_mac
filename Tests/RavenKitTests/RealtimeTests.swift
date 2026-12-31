import Foundation
import Testing
@testable import RavenKit

@Suite(.timeLimit(.minutes(1)))
struct RealtimeTests {
    private let site = FakeSocketServer.site

    /// REST calls go to the stub, websockets to the fake server.
    private func connect(_ server: FakeSocketServer) -> (RealtimeConnection, EventLog) {
        let connection = RealtimeConnection(credentials: server.credentials, siteName: site, session: StubProtocol.session)
        return (connection, EventLog(connection))
    }

    private func subscribed(_ channel: String) -> String { #"42/\#(site),["doc_subscribe","Raven Channel","\#(channel)"]"# }

    @Test func joinsSubscribesAndDelivers() async throws {
        let server = try await FakeSocketServer()
        let (connection, log) = connect(server)
        await connection.subscribe(to: "general")
        await connection.start()
        try await eventually { server.frames.first?.contains(subscribed("general")) == true }
        #expect(server.frames[0].prefix(2) == ["40/\(site),", #"42/\#(site),["doctype_subscribe","Raven User"]"#])
        #expect(server.headers["authorization"] == "token key:secret")
        #expect(server.headers["origin"] == server.credentials.siteURL.absoluteString)
        #expect(server.headers["x-frappe-site-name"] == site)

        await connection.subscribe(to: "random")
        await connection.subscribe(to: "random")
        await connection.unsubscribe(from: "general")
        try await eventually { server.frames[0].count == 5 }
        #expect(server.frames[0].suffix(2) == [subscribed("random"), #"42/\#(site),["doc_unsubscribe","Raven Channel","general"]"#])

        server.push(#"42/\#(site),["message_created",{"channel_id":"random","message_id":"m","message_details":{"owner":"o","creation":"t","content":"Hi"}}]"#)
        try await eventually { log.all == ["connected", "message random: Hi"] }

        await connection.stop()
        try await eventually { log.isFinished }
    }

    @Test func subscribesAgainAfterADrop() async throws {
        let server = try await FakeSocketServer()
        let (connection, log) = connect(server)
        await connection.subscribe(to: "general")
        await connection.start()
        try await eventually { log.all == ["connected"] }
        server.dropAll()
        try await eventually { log.all == ["connected", "disconnected", "reconnected"] }
        try await eventually { server.frames.count == 2 && server.frames[1].contains(subscribed("general")) }
        await connection.stop()
    }

    @Test(arguments: ["41/site.test,", "1"])
    func serverGoodbyeReconnects(frame: String) async throws {
        let server = try await FakeSocketServer()
        let (connection, log) = connect(server)
        await connection.start()
        try await eventually { log.all == ["connected"] }
        server.push(frame)
        try await eventually { log.all == ["connected", "disconnected", "reconnected"] }
        await connection.stop()
    }

    @Test func wrongNamespaceIsFinal() async throws {
        let server = try await FakeSocketServer(.init(refusal: "Invalid namespace"))
        let (connection, log) = connect(server)
        await connection.start()
        try await eventually { log.all == ["rejected: Invalid namespace"] }
        await connection.reconnectNow()
        // The first retry would come within a second.
        try await Task.sleep(for: .milliseconds(1200))
        #expect(server.frames.count == 1)
        await connection.stop()
    }

    /// "Unauthorized" can mean a bad key or a web server that is down. The site decides.
    @Test func unauthorizedAsksTheSite() async throws {
        // Both cases share the host 127.0.0.1 in the stub, so they run one after the other.
        for refusal in ["Unauthorized", "Unauthorized: TypeError: Cannot read properties of undefined (reading 'installed_apps')"] {
            StubProtocol.answer("127.0.0.1") { _ in .init(status: 401) }
            let server = try await FakeSocketServer(.init(refusal: refusal))
            let (connection, log) = connect(server)
            await connection.start()
            try await eventually { log.all == ["rejected: \(refusal)"] }
            await connection.stop()
        }
        for reply in [StubProtocol.Reply(status: 502), .init(body: #"{"message": "alice"}"#)] {
            StubProtocol.answer("127.0.0.1") { _ in reply }
            let server = try await FakeSocketServer(.init(refusal: "Unauthorized: TypeError: fetch failed"))
            let (connection, log) = connect(server)
            await connection.start()
            try await eventually { server.frames.count == 1 }
            server.change { $0.refusal = nil }
            try await eventually { log.all == ["connected"] }
            await connection.stop()
        }
    }

    @Test(arguments: [401, 403])
    func forbiddenUpgradeIsFinal(status: Int) async throws {
        let server = try await FakeSocketServer(.init(httpStatus: status))
        let (connection, log) = connect(server)
        await connection.start()
        try await eventually { log.all == ["rejected: The server refused the login."] }
        await connection.stop()
    }

    @Test(arguments: [502, 503])
    func badGatewayIsRetried(status: Int) async throws {
        let server = try await FakeSocketServer(.init(httpStatus: status))
        let (connection, log) = connect(server)
        await connection.start()
        try await eventually { server.frames.count >= 2 }
        #expect(log.all.isEmpty)
        await connection.stop()
    }

    @Test func silentServerCountsAsDead() async throws {
        let server = try await FakeSocketServer(.init(pingInterval: 150, pingTimeout: 150))
        let (connection, log) = connect(server)
        await connection.start()
        try await eventually { log.all.starts(with: ["connected", "disconnected", "reconnected"]) }
        await connection.stop()
    }

    @Test func pingsAreAnsweredAndKeepTheSocket() async throws {
        let server = try await FakeSocketServer(.init(pingInterval: 100, pingTimeout: 400, sendsPings: true))
        let (connection, log) = connect(server)
        await connection.start()
        // Ten pings take twice as long as the server's patience.
        try await eventually { (server.frames.first ?? []).count { $0 == "3" } >= 10 }
        #expect(log.all == ["connected"])
        await connection.stop()
    }

    @Test func reconnectNowKeepsAHealthySocketAndSkipsTheBackoff() async throws {
        let server = try await FakeSocketServer(.init(httpStatus: 503))
        let (connection, _) = connect(server)
        await connection.start()
        // Without the calls below, the third try comes after about 3 s.
        try await eventually { server.frames.count == 1 }
        let start = ContinuousClock.now
        for count in 2...6 {
            while server.frames.count < count {
                await connection.reconnectNow()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        #expect(ContinuousClock.now - start < .seconds(3))
        await connection.stop()

        let healthy = try await FakeSocketServer(.init(pingInterval: 200, pingTimeout: 400, sendsPings: true))
        let (second, log) = connect(healthy)
        await second.start()
        try await eventually { log.all == ["connected"] }
        for _ in 1...5 { await second.reconnectNow() }
        try await eventually { healthy.frames[0].count { $0 == "3" } >= 4 }
        #expect(log.all == ["connected"] && healthy.frames.count == 1)
        await second.stop()
    }

    @Test func callsInAnyOrderAreSafeAndNothingLeaks() async throws {
        let server = try await FakeSocketServer()
        weak var leaked: RealtimeConnection?
        do {
            let (connection, log) = connect(server)
            leaked = connection
            await connection.reconnectNow()
            await connection.unsubscribe(from: "x")
            await connection.start()
            await connection.start()
            await connection.reconnectNow()
            try await eventually { log.all == ["connected"] }
            #expect(server.frames.count == 1)
            await connection.stop()
            await connection.stop()
            await connection.start()
            await connection.reconnectNow()
            await connection.subscribe(to: "x")
            try await eventually { log.isFinished }
        }
        try await eventually { leaked == nil }

        let unused = RealtimeConnection(credentials: server.credentials, siteName: site)
        await unused.stop()
        for await _ in unused.events { Issue.record("no event expected") }
    }

    @Test func aConsumerThatGoesAwayStopsTheConnection() async throws {
        let server = try await FakeSocketServer()
        weak var leaked: RealtimeConnection?
        do {
            let connection = RealtimeConnection(credentials: server.credentials, siteName: site)
            leaked = connection
            let events = connection.events
            await connection.start()
            let consumer = Task { for await _ in events {} }
            try await eventually { server.frames.first?.isEmpty == false }
            consumer.cancel()
        }
        try await eventually { leaked == nil }
    }

    @Test func plainHTTPToAnotherHostNeverConnects() async throws {
        let credentials = Credentials(siteURL: URL(string: "http://chat.example.com")!, apiKey: "key", apiSecret: "secret")
        let connection = RealtimeConnection(credentials: credentials, siteName: site)
        let log = EventLog(connection)
        await connection.start()
        try await eventually { log.all == ["rejected: The socket address is not secure."] }
        await connection.stop()
    }
}
