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

    @Test func whoLooksHearsWhoTypes() async throws {
        let server = try await FakeSocketServer()
        let (connection, log) = connect(server)
        func sent(_ name: String, _ channel: String) -> String { #"42/\#(site),["\#(name)","\#(channel)"]"# }
        func room(_ name: String, _ channel: String) -> String { #"42/\#(site),["\#(name)","Raven Channel","\#(channel)"]"# }
        await connection.setTyping(true, in: "general")
        await connection.view(["general"])
        await connection.start()
        try await eventually { server.frames.first?.count == 4 }
        #expect(server.frames[0].suffix(2) == [room("doc_open", "general"), sent("raven_channel_get_typers", "general")])

        await connection.view(["general"])
        await connection.setTyping(true, in: "general")
        await connection.setTyping(false, in: "general")
        await connection.view(["random"])
        try await eventually { server.frames[0].count == 9 }
        #expect(server.frames[0].suffix(5) == [
            sent("raven_channel_typing", "general"), sent("raven_channel_typing_stopped", "general"),
            room("doc_close", "general"), room("doc_open", "random"), sent("raven_channel_get_typers", "random"),
        ])
        server.push(#"42/\#(site),["raven_channel_typers",{"channel":"random","users":["a@x","b@x"]}]"#)
        try await eventually { log.all == ["connected", "typers random: a@x b@x"] }

        server.dropAll()
        try await eventually { server.frames.count == 2 && server.frames[1].contains(room("doc_open", "random")) }
        #expect(!server.frames[1].contains(room("doc_open", "general")))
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

    @Test func aMissingSocketServerIsSaidAndOneThatComesBackConnects() async throws {
        let gone = try await FakeSocketServer(.init(httpStatus: 404))
        let (connection, log) = connect(gone)
        let port = gone.port
        await connection.start()
        try await eventually { log.all == ["unreachable 127.0.0.1:\(port)"] }
        #expect(gone.frames.count == 3)
        try await gone.close()
        // Nobody asks for it: the slow tries in the background find it.
        let back = try await FakeSocketServer(port: port)
        try await eventually(within: 20) { log.all.last == "connected" }
        #expect(log.all.count == 2 && back.frames.count >= 1)
        await connection.stop()
    }

    @Test(arguments: [
        ("http://localhost:8000", nil, "http://localhost:9000"),
        ("http://raven-mac.localhost:8018", nil, "http://raven-mac.localhost:9018"),
        ("http://127.0.0.1:8001", nil, "http://127.0.0.1:9001"),
        ("http://localhost", nil, "http://localhost"),
        ("https://chat.example.com:8443", nil, "https://chat.example.com:8443"),
        ("http://localhost:8000", "http://localhost:8000", "http://localhost:8000"),
        ("http://localhost:8000", "http://localhost:9999", "http://localhost:9999"),
    ])
    func theLiveAddress(siteURL: String, given: String?, expected: String) {
        let credentials = Credentials(
            siteURL: URL(string: siteURL)!, apiKey: "key", apiSecret: "secret", socketURL: given.flatMap(URL.init(string:)))
        #expect(credentials.liveURL.absoluteString == expected)
    }

    @Test func aGuessedAddressIsReachedWithTheKeyAndNoOtherPortIs() async throws {
        let server = try await FakeSocketServer()
        var credentials = server.credentials
        credentials.siteURL = URL(string: "http://127.0.0.1:\(server.port - 1000)")!
        credentials.socketURL = nil
        let connection = RealtimeConnection(credentials: credentials, siteName: site, session: StubProtocol.session)
        let log = EventLog(connection)
        await connection.start()
        try await eventually { log.all == ["connected"] }
        #expect(server.headers["authorization"] == "token key:secret")
        await connection.stop()

        let http = SiteHTTP(siteURL: credentials.siteURL, credentials: credentials, session: StubProtocol.session)
        var other = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port + 1)/")!)
        http.authorize(&other)
        #expect(other.value(forHTTPHeaderField: "Authorization") == nil)
    }

    /// A port that nothing listens on, and that a site 1000 below it would guess.
    private func deadPort() async throws -> UInt16 {
        // Below the range macOS gives out by itself (49152 and up), or another test or program gets the port at once.
        while true {
            let port = UInt16.random(in: 21000..<48000)
            guard let server = try? await FakeSocketServer(port: port) else { continue }
            try await server.close()
            return port
        }
    }

    /// As after a login with no socket address typed.
    private func guessing(site port: UInt16) -> (RealtimeConnection, EventLog) {
        let url = URL(string: "http://127.0.0.1:\(port)")!
        let connection = RealtimeConnection(
            credentials: Credentials(siteURL: url, apiKey: "key", apiSecret: "secret"), siteName: site, session: StubProtocol.session)
        return (connection, EventLog(connection))
    }

    @Test(arguments: [nil, 404])
    func aWrongGuessFallsBackToTheSitesOwnAddressAndStaysThere(guessStatus: Int?) async throws {
        let guess = try await deadPort()
        // nil: the guess is refused. 404: something is there, but no socket server.
        let other = guessStatus.map { status in Task { try await FakeSocketServer(.init(httpStatus: status), port: guess) } }
        let notSocket = try await other?.value
        let own = try await FakeSocketServer(port: guess - 1000)
        let (connection, log) = guessing(site: own.port)
        await connection.start()
        try await eventually { log.all == ["connected"] }
        #expect(own.frames.count == 1 && (notSocket.map { $0.frames.count == 1 } ?? true))

        // A socket server turns up at the guessed port. The one that joined is kept all the same.
        try await notSocket?.close()
        let late = try await FakeSocketServer(port: guess)
        own.dropAll()
        try await eventually { log.all.last == "reconnected" }
        #expect(late.frames.isEmpty && own.frames.count == 2)
        await connection.stop()
    }

    @Test(arguments: [(nil, nil), (404, 404), (nil, 404), (404, nil)] as [(Int?, Int?)])
    func noServerAtEitherAddressIsSaid(atGuess: Int?, atSite: Int?) async throws {
        let guess = try await deadPort()
        var servers: [FakeSocketServer] = []
        if let atGuess { servers.append(try await FakeSocketServer(.init(httpStatus: atGuess), port: guess)) }
        if let atSite { servers.append(try await FakeSocketServer(.init(httpStatus: atSite), port: guess - 1000)) }
        let (connection, log) = guessing(site: guess - 1000)
        await connection.start()
        try await eventually { log.all == ["unreachable 127.0.0.1:\(guess) or 127.0.0.1:\(guess - 1000)"] }
        await connection.stop()
        withExtendedLifetime(servers) {}
    }

    @Test func aTypedAddressIsTheOnlyOneTried() async throws {
        let dead = try await deadPort()
        let own = try await FakeSocketServer()
        var credentials = own.credentials
        credentials.socketURL = URL(string: "http://127.0.0.1:\(dead)")!
        let connection = RealtimeConnection(credentials: credentials, siteName: site, session: StubProtocol.session)
        let log = EventLog(connection)
        await connection.start()
        // Refused, not 404: that gets the same line.
        try await eventually { log.all == ["unreachable 127.0.0.1:\(dead)"] }
        #expect(own.frames.isEmpty)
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
