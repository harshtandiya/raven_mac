import Foundation
import Synchronization
import Testing
@testable import RavenKit

/// Answers requests in memory. Each test uses its own host names, so tests can run at the same time.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = "{}"
    }

    struct Seen: Sendable {
        var url: String
        var method: String
        var authorization: String?
        var body: String
    }

    typealias Handler = @Sendable (URL) throws -> Reply

    private static let handlers = Mutex<[String: Handler]>([:])
    private static let requests = Mutex<[Seen]>([])
    static let session = SiteHTTP.makeSession(protocolClasses: [StubProtocol.self])

    static func answer(_ host: String, _ handler: @escaping Handler) { handlers.withLock { $0[host] = handler } }
    static func seen(_ host: String) -> [Seen] { requests.withLock { $0.filter { URL(string: $0.url)?.host() == host } } }

    override class func canInit(with request: URLRequest) -> Bool { ["http", "https"].contains(request.url?.scheme) }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let seen = Seen(
            url: url.absoluteString, method: request.httpMethod ?? "",
            authorization: request.value(forHTTPHeaderField: "Authorization"), body: Self.body(of: request))
        Self.requests.withLock { $0.append(seen) }
        do {
            guard let handler = Self.handlers.withLock({ $0[url.host()!] }) else { throw URLError(.cannotFindHost) }
            let reply = try handler(url)
            let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!
            if let location = reply.headers["Location"].flatMap(URL.init) {
                // URLProtocol has to build the next request itself, the way URLSession does.
                var next = request
                next.url = location
                client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
                client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private static func body(of request: URLRequest) -> String {
        guard let stream = request.httpBodyStream else { return String(decoding: request.httpBody ?? Data(), as: UTF8.self) }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(contentsOf: buffer[..<count]) }
        return String(decoding: data, as: UTF8.self)
    }
}

struct ClientTests {
    private static let secret = "s3cr3t-value"

    private func client(_ host: String, _ handler: @escaping StubProtocol.Handler) -> RavenClient {
        StubProtocol.answer(host, handler)
        let credentials = Credentials(siteURL: URL(string: "https://\(host)")!, apiKey: "key", apiSecret: Self.secret)
        return RavenClient(credentials: credentials, session: StubProtocol.session)
    }

    // MARK: Site address

    @Test(arguments: [
        ("chat.example.com", "https://chat.example.com"),
        ("  HTTPS://Chat.Example.com/raven/x?y=1#z \n", "https://chat.example.com"),
        ("https://x.y:8443/raven/", "https://x.y:8443"),
        ("https://x.y:443", "https://x.y"),
        ("http://localhost:8000/app", "http://localhost:8000"),
        ("http://raven.localhost:8018", "http://raven.localhost:8018"),
        ("http://127.0.0.1", "http://127.0.0.1"),
        ("localhost:8000", "https://localhost:8000"),
    ])
    func acceptsSite(input: String, expected: String) {
        #expect(RavenClient.normalizedSiteURL(input)?.absoluteString == expected)
    }

    @Test(arguments: [
        "", "   ", "not a url", "hello", "http://chat.example.com", "http://localhost.evil.com", "http://evillocalhost",
        "ftp://x.y", "file:///etc/passwd", "javascript:alert(1)", "https://", "https://user:pw@x.y", "user@x.y",
        "https://a..b", "https://x.y:99999", "https://x.y:0", "http://127.0.0.1.evil.com", "http://localhost@evil.com",
    ])
    func refusesSite(input: String) {
        #expect(RavenClient.normalizedSiteURL(input) == nil)
    }

    // MARK: Requests

    @Test func pagesAskForTheRightThingAndComeBackOldestFirst() async throws {
        let client = client("pages.test") { _ in
            .init(body: #"{"message": {"messages": [{"name": "b", "owner": "o", "creation": "2"}, {"name": "a", "owner": "o", "creation": "1"}], "has_old_messages": true}}"#)
        }
        let page = try await client.messages(in: "c++ & more", limit: 2)
        #expect(page.messages.map(\.id) == ["a", "b"] && page.hasOlder)
        _ = try await client.messages(in: "c", before: "a")
        let seen = StubProtocol.seen("pages.test")
        #expect(seen.map(\.url) == [
            "https://pages.test/api/method/raven.api.chat_stream.get_messages?channel_id=c%2B%2B%20%26%20more&limit=2&update_last_visit=false",
            "https://pages.test/api/method/raven.api.chat_stream.get_older_messages?channel_id=c&limit=30&from_message=a",
        ])
        #expect(seen.allSatisfy { $0.method == "GET" && $0.authorization == "token key:\(Self.secret)" })
    }

    @Test func sendingAReply() async throws {
        let client = client("send.test") { _ in
            .init(body: #"{"message": {"name": "m", "channel_id": "c", "owner": "o", "creation": "1", "text": "<p>Hi</p>", "content": "Hi"}}"#)
        }
        #expect(try await client.send(html: "<p>Hi</p>", to: "c", replyingTo: "m0").plainText == "Hi")
        let seen = try #require(StubProtocol.seen("send.test").first)
        let body = try #require(WireObject(seen.body))
        #expect(seen.method == "POST")
        #expect(body.string("text") == "<p>Hi</p>" && body.flag("is_reply") == true && body.string("linked_message") == "m0")
    }

    @Test func unreadMentionsByChannel() async throws {
        let client = client("mentions.test") { url in
            .init(body: url.path().contains("mark_message") ? #"{"message": "ok"}"# : #"""
            {"message": [{"channel_id": "a", "message_id": "1", "creation": "2026-01-01 10:00:00"}, {"channel_id": "b", "message_id": "2"},
                         {"channel_id": "a", "message_id": "3"}, {"channel_id": null, "message_id": "4"}]}
            """#)
        }
        #expect(try await client.unreadMentions() == ["a": ["1": "2026-01-01 10:00:00", "3": ""], "b": ["2": ""]])
        try await client.markMentionsRead(["3", "1"])
        let seen = StubProtocol.seen("mentions.test")
        #expect(seen.map(\.method) == ["GET", "POST"])
        #expect(seen.last?.body == #"{"message_ids":["1","3"]}"#)
    }

    @Test func customReactionSendsItsName() async throws {
        let client = client("react.test") { _ in .init(body: #"{"message": "Ok"}"#) }
        try await client.toggleReaction(Reaction(value: "/files/p.gif", key: "parrot", isCustom: true, userIDs: []), on: "m")
        let body = try #require(WireObject(StubProtocol.seen("react.test").first?.body))
        #expect(body.flag("is_custom") == true && body.string("emoji_name") == "parrot" && body.string("reaction") == "/files/p.gif")
    }

    /// What the system's emoji picker can give: a skin tone, a family, a flag, a keycap, a variation selector.
    @Test(arguments: ["👍🏽", "👨‍👩‍👧‍👦", "🇮🇳", "1️⃣", "❤️"])
    func emojiOfSeveralScalarsIsSentWhole(emoji: String) async throws {
        let host = "react-\(emoji.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: "-")).test"
        let client = client(host) { _ in .init(body: #"{"message": "Ok"}"#) }
        try await client.toggleReaction(emoji, on: "m")
        let body = try #require(WireObject(StubProtocol.seen(host).first?.body))
        #expect(body.string("reaction").map { Array($0.unicodeScalars) } == Array(emoji.unicodeScalars))
        #expect(body.string("message_id") == "m" && body.flag("is_custom") != true)
    }

    @Test func readOnlySiteDoesNotCountAsRead() async {
        let client = client("readonly.test") { _ in .init(body: #"{"message": false}"#) }
        await #expect(throws: RavenError.self) { try await client.markRead("c", upTo: "2026-12-31 19:13:05") }
    }

    // MARK: Errors

    @Test func siteWithoutRaven() async {
        StubProtocol.answer("noraven.test") { _ in .init(status: 417, body: #"{"exception": "x.ValidationError: Failed to get method"}"#) }
        StubProtocol.answer("webpage.test") { _ in .init(body: "<html></html>") }
        StubProtocol.answer("broken.test") { _ in .init(status: 502, body: "<html></html>") }
        for host in ["noraven.test", "webpage.test"] {
            await #expect(throws: RavenError.ravenUnavailable) {
                try await RavenClient.siteInfo(for: URL(string: "https://\(host)")!, session: StubProtocol.session)
            }
        }
        await #expect(throws: RavenError.server(status: 502, message: "The server answered with status 502.")) {
            try await RavenClient.siteInfo(for: URL(string: "https://broken.test")!, session: StubProtocol.session)
        }
        await #expect(throws: RavenError.offline) {
            try await RavenClient.siteInfo(for: URL(string: "https://unknown.test")!, session: StubProtocol.session)
        }
    }

    @Test(arguments: [(401, RavenError.notAuthorized), (403, .notAuthorized), (404, .ravenUnavailable), (417, .ravenUnavailable)])
    func loginErrors(status: Int, expected: RavenError) async {
        let client = client("login\(status).test") { _ in .init(status: status) }
        await #expect(throws: expected) { try await client.currentUser() }
    }

    /// A channel the user may not read must not look like a dead login.
    @Test func forbiddenChannelIsNotALoginError() async {
        let client = client("forbidden.test") { _ in .init(status: 403, body: #"{"exception": "a.PermissionError: No access"}"#) }
        await #expect(throws: RavenError.server(status: 403, message: "No access")) { try await client.messages(in: "c") }
    }

    @Test func secretNeverShows() async throws {
        let client = client("echo.test") { _ in .init(status: 500, body: #"{"exception": "a.E: token key:\#(Self.secret) is bad"}"#) }
        let error = await #expect(throws: RavenError.self) { try await client.users() }
        var dumped = ""
        dump(client, to: &dumped)
        for text in ["\(try #require(error))", "\(client)", "\(client.credentials)", String(reflecting: client), dumped] {
            #expect(!text.contains(Self.secret))
        }
    }

    // MARK: Where the secret goes

    @Test func redirectToAnotherOriginDropsTheSecret() async throws {
        let client = client("files.test") { url in
            switch url.path() {
            case "/private/files/away.png": .init(status: 302, headers: ["Location": "https://cdn.test/away.png"])
            case "/private/files/port.png": .init(status: 302, headers: ["Location": "https://files.test:444/port.png"])
            case "/private/files/plain.png": .init(status: 302, headers: ["Location": "http://files.test/plain.png"])
            case "/private/files/near.png": .init(status: 302, headers: ["Location": "https://files.test/private/files/end.png"])
            default: .init(body: "end")
            }
        }
        StubProtocol.answer("cdn.test") { _ in .init(body: "cdn") }

        #expect(try await client.data(at: "/private/files/away.png") == Data("cdn".utf8))
        #expect(StubProtocol.seen("cdn.test").map(\.authorization) == [nil])
        for name in ["port", "plain", "near"] { _ = try await client.data(at: "/private/files/\(name).png") }

        let seen = Dictionary(StubProtocol.seen("files.test").map { ($0.url, $0.authorization) }) { first, _ in first }
        #expect(seen["https://files.test/private/files/away.png"] == "token key:\(Self.secret)")
        #expect(seen["https://files.test:444/port.png"] == .some(nil))
        #expect(seen["http://files.test/plain.png"] == .some(nil))
        #expect(seen["https://files.test/private/files/end.png"] == "token key:\(Self.secret)")
    }

    @Test func aMessageIsNotPostedToAnotherOrigin() async {
        let client = client("moved.test") { _ in .init(status: 307, headers: ["Location": "https://thief.test/"]) }
        StubProtocol.answer("thief.test") { _ in .init() }
        await #expect(throws: (any Error).self) { try await client.send(html: "private", to: "c") }
        #expect(StubProtocol.seen("thief.test").isEmpty)
    }

    @Test(arguments: [
        "/files/public.png", "/api/method/raven.api.raven_channel.leave_channel?channel_id=c", "/private/files/x?cmd=logout",
        "/private/files/%2e%2e/%2e%2e/api/method/logout", "https://outside.test/private/files/a.png", "//outside.test/private/files/a.png",
    ])
    func secretStaysHome(path: String) async throws {
        let client = client("home.test") { _ in .init() }
        StubProtocol.answer("outside.test") { _ in .init() }
        _ = try await client.data(at: path)
        #expect((StubProtocol.seen("home.test") + StubProtocol.seen("outside.test")).allSatisfy { $0.authorization == nil })
    }

    @Test func fileNamesWithOddCharacters() async throws {
        let client = client("odd.test") { _ in .init() }
        _ = try await client.data(at: "/private/files/नमस्ते a#1.png?fid=2")
        _ = try await client.data(at: "/private/files/a%20b.png")
        _ = try await client.data(at: "/private/files/100% done.png")
        let seen = StubProtocol.seen("odd.test")
        #expect(seen.compactMap { URL(string: $0.url)?.path(percentEncoded: false) }
            == ["/private/files/नमस्ते a#1.png", "/private/files/a b.png", "/private/files/100% done.png"])
        #expect(seen[0].url.hasSuffix("?fid=2") && seen.allSatisfy { $0.authorization != nil })
        for path in ["file:///etc/hosts", "data:text/plain,x", "http://elsewhere.test/a.png"] {
            await #expect(throws: RavenError.badResponse) { try await client.data(at: path) }
        }
    }

    @Test func noSecretOverPlainHTTP() async {
        StubProtocol.answer("plain.test") { _ in .init(status: 401) }
        let credentials = Credentials(siteURL: URL(string: "http://plain.test")!, apiKey: "key", apiSecret: Self.secret)
        _ = try? await RavenClient(credentials: credentials, session: StubProtocol.session).currentUser()
        #expect(StubProtocol.seen("plain.test").map(\.authorization) == [nil])
    }

    // MARK: Web page

    @Test func webPages() {
        let client = client("web.test") { _ in .init() }
        #expect(client.webURL(channel: Channel(id: "a b/c", name: "x", workspace: "My Team"), messageID: "m?1").absoluteString
            == "https://web.test/raven/My%20Team/a%20b%2Fc?message_id=m%3F1")
        #expect(client.webURL(channel: Channel(id: "d1", name: "x", isDirectMessage: true)).absoluteString
            == "https://web.test/raven/dm-channel/d1")
        #expect(client.webURL(channel: Channel(id: "t1", name: "x")).absoluteString == "https://web.test/raven")
    }
}
