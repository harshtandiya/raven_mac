import Foundation
import Synchronization
import Testing
@testable import RavenKit

/// The site's token endpoint and one API method, in memory. Every test takes a host of its own.
private final class Site: Sendable {
    struct State {
        var issued = 0
        /// So many API calls are turned down with a 401 from here on.
        var refusals = 0
        var refusal: (status: Int, body: String)?
        var isOffline = false
    }

    let host: String
    let url: URL
    let state = Mutex(State())

    init(_ host: String, reply: (@Sendable (URL) -> StubProtocol.Reply)? = nil) {
        self.host = host
        url = URL(string: "https://\(host)")!
        StubProtocol.answer(host) { [self] url in
            if url.path().hasSuffix("get_token") {
                return try state.withLock { state in
                    if state.isOffline { throw URLError(.notConnectedToInternet) }
                    if let refusal = state.refusal { return .init(status: refusal.status, body: refusal.body) }
                    state.issued += 1
                    let number = state.issued + 1
                    return .init(body: #"{"access_token":"access-\#(number)","refresh_token":"refresh-\#(number)","expires_in":3600}"#)
                }
            }
            let isRefused = state.withLock { state in
                defer { state.refusals = max(0, state.refusals - 1) }
                return state.refusals > 0
            }
            if isRefused { return .init(status: 401) }
            return reply?(url) ?? .init(body: #"{"message":[]}"#)
        }
    }

    func tokens(expiresIn: TimeInterval = 3600) -> OAuthTokens {
        OAuthTokens(
            siteURL: url, clientID: "client", accessToken: "access-1", refreshToken: "refresh-1",
            expiresAt: .now + expiresIn)
    }

    func client(_ credentials: Credentials) -> RavenClient { RavenClient(credentials: credentials, session: StubProtocol.session) }

    var seen: [StubProtocol.Seen] { StubProtocol.seen(host) }
    var tokenPosts: [StubProtocol.Seen] { seen.filter { $0.url.hasSuffix("get_token") } }
}

/// What the app was told, in order.
private final class Told: Sendable {
    let words = Mutex<[String]>([])
    var all: [String] { words.withLock { $0 } }
    func say(_ word: String) { words.withLock { $0.append(word) } }

    func hooks(login: OAuthLogin, saving fails: Bool = false) -> OAuthLogin.Hooks {
        .init(
            save: { [weak login] new in
                // Not used yet: the site already rotated, and the pair must be safe before it is relied on.
                self.say("save \(new.accessToken) while \(login?.tokens.accessToken ?? "?")")
                if fails { throw URLError(.unknown) }
            },
            saveFailed: { self.say("save failed") }, refused: { self.say("refused") })
    }
}

struct LoginTests {
    // MARK: The browser trip

    @Test func challengeOfTheRFCExample() {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        #expect(OAuth.challenge(for: verifier) == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func authorizePage() throws {
        let url = URL(string: "https://chat.example.com")!
        let (one, two) = try (
            #require(OAuth.Request(siteURL: url, clientID: "id with space")),
            #require(OAuth.Request(siteURL: url, clientID: "id with space")))
        let parts = try #require(URLComponents(url: one.url, resolvingAgainstBaseURL: false))
        let query = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
        #expect(parts.host == "chat.example.com" && parts.path == "/api/method/frappe.integrations.oauth2.authorize")
        #expect(query == [
            "client_id": "id with space", "response_type": "code", "scope": "all openid",
            "redirect_uri": "raven.thecommit.company://oauth", "state": one.state,
            "code_challenge": OAuth.challenge(for: one.verifier), "code_challenge_method": "S256",
        ])
        #expect(!one.url.absoluteString.contains(one.verifier) && !one.url.absoluteString.contains("+"))
        #expect(one.state != two.state && one.verifier != two.verifier)
        #expect(one.verifier.count == 43 && one.state.count == 22)
        #expect(one.verifier.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) })
        #expect(OAuth.Request(siteURL: URL(string: "http://chat.example.com")!, clientID: "id") == nil)
    }

    @Test func callbacks() throws {
        let request = try #require(OAuth.Request(siteURL: URL(string: "https://x.test")!, clientID: "id"))
        let state = request.state
        func answer(_ text: String) -> OAuth.Request.Answer { request.answer(in: URL(string: text)!) }
        func counts(_ text: String) -> Bool { request.isAnswered(by: URL(string: text)!) }
        let ours = "raven.thecommit.company://oauth"
        #expect(answer("\(ours)?code=abc&state=\(state)") == .code("abc"))
        #expect(answer("\(ours)/?state=\(state)&code=a%2Bb") == .code("a+b"))
        #expect(answer("\(ours)?code=abc&state=other") == .wrongState)
        #expect(answer("\(ours)?code=abc") == .wrongState)
        #expect(answer("\(ours)?error=access_denied&state=\(state)") == .denied)
        #expect(answer("\(ours)?error=access_denied") == .denied)
        #expect(answer("\(ours)?error=access_denied&state=other") == .wrongState)
        #expect(answer("\(ours)?state=\(state)") == .noCode)
        for other in [
            "raven.thecommit.company:?code=abc&state=\(state)", "raven.thecommit.company://other?code=a&state=\(state)",
            "raven.thecommit.company://oauth/x?code=a&state=\(state)", "https://oauth?code=a&state=\(state)",
            "raven.thecommit.company://u@oauth?code=a&state=\(state)",
        ] {
            #expect(answer(other) == .foreign, "\(other)")
            #expect(!counts(other))
        }
        // From outside the browser session only our own state counts, a denial without one too.
        #expect(counts("\(ours)?code=abc&state=\(state)"))
        #expect(!counts("\(ours)?code=abc&state=other") && !counts("\(ours)?error=access_denied") && !counts(ours))
    }

    @Test func exchangingTheCode() async throws {
        let site = Site("exchange.test")
        let request = try #require(OAuth.Request(siteURL: site.url, clientID: "client"))
        let tokens = try await request.tokens(for: "the code", over: StubProtocol.session)
        #expect(tokens.accessToken == "access-2" && tokens.refreshToken == "refresh-2" && tokens.clientID == "client")
        #expect(abs(tokens.expiresAt.timeIntervalSinceNow - 3600) < 30)
        let post = try #require(site.tokenPosts.first)
        #expect(post.method == "POST" && post.authorization == nil)
        #expect(post.body == "grant_type=authorization_code&code=the%20code&client_id=client"
            + "&redirect_uri=raven.thecommit.company%3A%2F%2Foauth&code_verifier=\(request.verifier)")
        site.state.withLock { $0.refusal = (400, #"{"error":"invalid_grant"}"#) }
        await #expect(throws: RavenError.server(status: 400, message: "The site didn't accept this login. Try again.")) {
            try await request.tokens(for: "spent", over: StubProtocol.session)
        }
    }

    @Test func siteInfoCarriesTheClient() async throws {
        for (host, json, expected) in [
            ("client.test", #""abc""#, Optional("abc")), ("no-client.test", "null", nil), ("empty-client.test", #""""#, nil),
        ] {
            StubProtocol.answer(host) { _ in .init(body: #"{"message":{"sitename":"s","client_id":\#(json)}}"#) }
            let info = try await RavenClient.siteInfo(for: URL(string: "https://\(host)")!, session: StubProtocol.session)
            #expect(info.clientID == expected)
        }
    }

    // MARK: Stored logins

    @Test func aLoginStoredBeforeStillDecodes() throws {
        let old = #"{"siteURL":"https:\/\/x.test","apiKey":"k","apiSecret":"s","socketURL":"http:\/\/localhost:9000"}"#
        let credentials = try JSONDecoder().decode(Credentials.self, from: Data(old.utf8))
        #expect(credentials.apiKey == "k" && credentials.apiSecret == "s" && credentials.oauth == nil)
        #expect(credentials.socketURL?.port == 9000)
        let bare = #"{"siteURL":"https://x.test","apiKey":"k","apiSecret":"s"}"#
        #expect(try JSONDecoder().decode(Credentials.self, from: Data(bare.utf8)).oauth == nil)
    }

    @Test func aBrowserLoginIsStoredAndReadBack() throws {
        let tokens = Site("stored.test").tokens()
        let credentials = Credentials(tokens: tokens)
        let read = try JSONDecoder().decode(Credentials.self, from: JSONEncoder().encode(credentials))
        #expect(read == credentials && read.oauth?.tokens == tokens && read.apiKey.isEmpty)
    }

    // MARK: Renewing

    @Test func tenRequestsAfterExpiryRefreshOnce() async throws {
        let site = Site("burst.test")
        let credentials = Credentials(tokens: site.tokens(expiresIn: -1))
        let client = site.client(credentials)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<10 { group.addTask { _ = try await client.users() } }
            try await group.waitForAll()
        }
        #expect(site.tokenPosts.count == 1)
        #expect(site.seen.count == 11)
        #expect(site.seen.dropFirst().allSatisfy { $0.authorization == "Bearer access-2" })
        #expect(credentials.oauth?.tokens.accessToken == "access-2")
        #expect(credentials.oauth?.tokens.refreshToken == "refresh-2")
        let form = "grant_type=refresh_token&refresh_token=refresh-1&client_id=client"
        #expect(site.tokenPosts[0].body == form && site.tokenPosts[0].authorization == nil)
    }

    @Test func tenRefusalsOfOneTokenRefreshOnce() async throws {
        let site = Site("refusals.test")
        let login = OAuthLogin(site.tokens())
        let found = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<10 { group.addTask { try await login.accessToken(replacing: "access-1", over: StubProtocol.session) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(found == Array(repeating: "access-2", count: 10) && site.tokenPosts.count == 1)
    }

    @Test func aRefusedTokenIsRenewedOnceAndTheRequestRepeated() async throws {
        let site = Site("repeat.test")
        site.state.withLock { $0.refusals = 1 }
        let client = site.client(Credentials(tokens: site.tokens()))
        _ = try? await client.send(html: "<p>Hi</p>", to: "c")
        #expect(site.seen.map { $0.url.hasSuffix("get_token") } == [false, true, false])
        #expect(site.seen.filter { $0.url.hasSuffix("send_message") }.map(\.authorization) == ["Bearer access-1", "Bearer access-2"])
    }

    @Test func aSecondRefusalIsFinal() async throws {
        let site = Site("twice.test") { _ in .init(status: 401) }
        let client = site.client(Credentials(tokens: site.tokens()))
        await #expect(throws: RavenError.notAuthorized) { try await client.users() }
        #expect(site.tokenPosts.count == 1 && site.seen.count == 3)
    }

    @Test(arguments: [(400, "invalid_grant", "a"), (401, "invalid_client", "b"), (403, "unauthorized_client", "c")])
    func aRefusedRefreshEndsTheLogin(status: Int, reason: String, host: String) async throws {
        let site = Site("refused-\(host).test")
        site.state.withLock { $0.refusal = (status, #"{"error":"\#(reason)"}"#) }
        let login = OAuthLogin(site.tokens(expiresIn: -1))
        let told = Told()
        login.setHooks(told.hooks(login: login))
        for _ in 0..<2 {
            await #expect(throws: RavenError.notAuthorized) {
                try await login.accessToken(replacing: "access-1", over: StubProtocol.session)
            }
        }
        #expect(told.all == ["refused"] && site.tokenPosts.count == 1)
    }

    @Test(arguments: [(0, "d"), (500, "e"), (503, "f"), (429, "g"), (404, "h")])
    func anUnansweredRefreshKeepsTheTokens(status: Int, host: String) async throws {
        let site = Site("down-\(host).test")
        site.state.withLock { state in
            if status == 0 { state.isOffline = true } else { state.refusal = (status, #"{"error":"x"}"#) }
        }
        let tokens = site.tokens(expiresIn: -1)
        let login = OAuthLogin(tokens)
        let told = Told()
        login.setHooks(told.hooks(login: login))
        await #expect {
            try await login.accessToken(replacing: nil, over: StubProtocol.session)
        } throws: { error in
            guard case .server(let found, _) = error as? RavenError else { return error as? RavenError == .offline && status == 0 }
            return found == status
        }
        #expect(login.tokens == tokens && told.all.isEmpty)
        // The next try, once the site is back.
        site.state.withLock { $0 = .init() }
        #expect(try await login.accessToken(replacing: nil, over: StubProtocol.session) == "access-2")
    }

    @Test func aTokenWithTimeLeftIsUsedWhenTheSiteIsDown() async throws {
        let site = Site("early.test")
        site.state.withLock { $0.isOffline = true }
        let login = OAuthLogin(site.tokens(expiresIn: 100))
        #expect(try await login.accessToken(replacing: nil, over: StubProtocol.session) == "access-1")
        #expect(site.tokenPosts.count == 1)
    }

    @Test func aNewPairIsSavedBeforeItIsUsed() async throws {
        let site = Site("saving.test")
        let login = OAuthLogin(site.tokens(expiresIn: 100))
        let told = Told()
        login.setHooks(told.hooks(login: login))
        #expect(try await login.accessToken(replacing: nil, over: StubProtocol.session) == "access-2")
        #expect(told.all == ["save access-2 while access-1"])
    }

    @Test func aFailedSaveIsReportedOnceAndTheLoginGoesOn() async throws {
        let site = Site("unsaved.test")
        let login = OAuthLogin(site.tokens(expiresIn: -1))
        let told = Told()
        login.setHooks(told.hooks(login: login, saving: true))
        #expect(try await login.accessToken(replacing: nil, over: StubProtocol.session) == "access-2")
        #expect(try await login.accessToken(replacing: "access-2", over: StubProtocol.session) == "access-3")
        #expect(told.all.filter { $0 == "save failed" }.count == 1 && login.tokens.refreshToken == "refresh-3")
    }

    @Test func afterLogOutNothingIsRenewedAndBothTokensAreRevoked() async throws {
        let site = Site("over.test")
        let login = OAuthLogin(site.tokens(expiresIn: -1))
        let told = Told()
        login.setHooks(told.hooks(login: login))
        login.end()
        #expect(try await login.accessToken(replacing: nil, over: StubProtocol.session) == "access-1")
        #expect(site.tokenPosts.isEmpty && told.all.isEmpty)
        await OAuth.revoke(login.tokens, over: StubProtocol.session)
        #expect(site.seen.map(\.url) == Array(repeating: "https://over.test/api/method/frappe.integrations.oauth2.revoke_token", count: 2))
        #expect(site.seen.map(\.body) == [
            "token=refresh-1&token_type_hint=refresh_token&client_id=client",
            "token=access-1&token_type_hint=access_token&client_id=client",
        ])
    }

    // MARK: Where tokens may go

    @Test func noTokenAndNoRefreshForAnotherOrigin() async throws {
        let site = Site("origin.test")
        let other = Site("elsewhere.test")
        let client = site.client(Credentials(tokens: site.tokens(expiresIn: -1)))
        _ = try await client.data(at: "https://elsewhere.test/private/files/a.png")
        #expect(other.seen.map(\.authorization) == [nil] && site.tokenPosts.isEmpty)
        _ = try await client.data(at: "/files/public.png")
        #expect(site.seen.map(\.authorization) == [nil] && site.tokenPosts.isEmpty)
        _ = try await client.data(at: "/private/files/a.png")
        #expect(site.seen.last?.authorization == "Bearer access-2")

        // Credentials whose address was changed: the tokens stay with the site that made them.
        var moved = Credentials(tokens: site.tokens())
        moved.siteURL = other.url
        _ = try? await RavenClient(credentials: moved, session: StubProtocol.session).users()
        #expect(other.seen.allSatisfy { $0.authorization == nil } && other.tokenPosts.isEmpty)
    }

    @Test func printingShowsNoSecret() async throws {
        let site = Site("quiet.test") { _ in .init(status: 500, body: #"{"exception":"Error: bad token access-1 refresh-1"}"#) }
        let request = try #require(OAuth.Request(siteURL: site.url, clientID: "client"))
        let credentials = Credentials(tokens: site.tokens())
        let client = site.client(credentials)
        var dumped = ""
        dump(credentials, to: &dumped)
        dump(credentials.oauth?.tokens, to: &dumped)
        dump(request, to: &dumped)
        dump(request.answer(in: URL(string: "raven.thecommit.company://oauth?code=the-code&state=\(request.state)")!), to: &dumped)
        dump(client, to: &dumped)
        do { _ = try await client.users() } catch { dumped += "\(error)" }
        dumped += "\(credentials) \(String(reflecting: credentials.oauth)) \(request)"
        for secret in ["access-1", "refresh-1", "the-code", request.state, request.verifier] {
            #expect(!dumped.contains(secret), "\(secret)")
        }
        #expect(dumped.contains("•••"))
    }

    // MARK: Live connection

    @Test(.timeLimit(.minutes(1)))
    func theLiveConnectionUsesTheTokenOfTheMomentAndRejoinsForANewRoom() async throws {
        let site = Site("renew.test")
        let server = try await FakeSocketServer()
        var credentials = Credentials(tokens: site.tokens(expiresIn: -1), socketURL: server.credentials.siteURL)
        let connection = RealtimeConnection(credentials: credentials, siteName: FakeSocketServer.site, session: StubProtocol.session)
        let log = EventLog(connection)
        await connection.subscribe(to: "general")
        await connection.start()
        try await eventually { log.all == ["connected"] }
        #expect(server.headers["authorization"] == "Bearer access-2")

        // A refresh leaves the connection alone.
        _ = try await credentials.oauth?.accessToken(replacing: "access-2", over: StubProtocol.session)
        await connection.unsubscribe(from: "nothing")
        try await Task.sleep(for: .milliseconds(100))
        #expect(log.all == ["connected"] && server.frames.count == 1)

        // The server checks a new room with the handshake's token, which is revoked now.
        await connection.subscribe(to: "random")
        try await eventually { log.all == ["connected", "disconnected", "reconnected"] }
        #expect(server.headers["authorization"] == "Bearer access-3")
        try await eventually {
            server.frames.count == 2 && server.frames[1].contains { $0.contains("random") }
                && server.frames[1].contains { $0.contains("general") }
        }
        await connection.stop()
        credentials.socketURL = nil
    }

    @Test(.timeLimit(.minutes(1)))
    func aLoginThatCannotBeRenewedStopsTheLiveConnection() async throws {
        let site = Site("ended.test")
        site.state.withLock { $0.refusal = (400, #"{"error":"invalid_grant"}"#) }
        let server = try await FakeSocketServer()
        let credentials = Credentials(tokens: site.tokens(expiresIn: -1), socketURL: server.credentials.siteURL)
        let connection = RealtimeConnection(credentials: credentials, siteName: FakeSocketServer.site, session: StubProtocol.session)
        let log = EventLog(connection)
        await connection.start()
        try await eventually { log.all == ["rejected: Your login has ended."] }
        #expect(server.frames.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTokenRefusedOnTheLiveConnectionIsRenewedBeforeItCounts() async throws {
        let site = Site("handshake.test")
        site.state.withLock { $0.refusals = 1 }
        let server = try await FakeSocketServer(.init(refusal: "Unauthorized: TypeError"))
        let credentials = Credentials(tokens: site.tokens(), socketURL: server.credentials.siteURL)
        let connection = RealtimeConnection(credentials: credentials, siteName: FakeSocketServer.site, session: StubProtocol.session)
        let log = EventLog(connection)
        await connection.start()
        // The site took the new token, so the refusal was not final: the next try carries it.
        try await eventually { server.headers["authorization"] == "Bearer access-2" }
        server.change { $0.refusal = nil }
        try await eventually { log.all.last == "connected" }
        #expect(!log.all.contains { $0.hasPrefix("rejected") } && site.tokenPosts.count == 1)
        await connection.stop()
    }
}
