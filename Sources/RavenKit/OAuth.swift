import CryptoKit
import Foundation
import Synchronization

/// What a browser login leaves behind. Bound to its site, so the tokens cannot be sent anywhere else.
public struct OAuthTokens: Codable, Sendable, Equatable {
    public var siteURL: URL
    public var clientID: String
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date

    public init(siteURL: URL, clientID: String, accessToken: String, refreshToken: String?, expiresAt: Date) {
        self.siteURL = siteURL
        self.clientID = clientID
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }
}

/// The live tokens of one login. A class, so every copy of the credentials sees the same ones and the whole app
/// refreshes once: Frappe rotates the refresh token, and a second refresh with the old one ends the login.
public final class OAuthLogin: Codable, Sendable, Equatable {
    public struct Hooks: Sendable {
        /// Stores a new pair. It is used only after this returns.
        var save: @Sendable (OAuthTokens) async throws -> Void
        /// At most once. The tokens stay good in memory.
        var saveFailed: @Sendable () async -> Void
        /// The site will not renew this login: only a new one helps.
        var refused: @Sendable () async -> Void

        public init(
            save: @escaping @Sendable (OAuthTokens) async throws -> Void,
            saveFailed: @escaping @Sendable () async -> Void, refused: @escaping @Sendable () async -> Void
        ) {
            self.save = save
            self.saveFailed = saveFailed
            self.refused = refused
        }
    }

    private struct State {
        var tokens: OAuthTokens
        var running: Task<OAuthTokens, any Error>?
        var hooks: Hooks?
        var isEnded = false
        var isRefused = false
        var didReportSaveFailure = false
    }

    private let state: Mutex<State>

    public init(_ tokens: OAuthTokens) { state = Mutex(State(tokens: tokens)) }

    public convenience init(from decoder: any Decoder) throws {
        self.init(try OAuthTokens(from: decoder))
    }

    public func encode(to encoder: any Encoder) throws { try tokens.encode(to: encoder) }

    public static func == (one: OAuthLogin, other: OAuthLogin) -> Bool { one === other || one.tokens == other.tokens }

    public var tokens: OAuthTokens { state.withLock { $0.tokens } }

    public func setHooks(_ hooks: Hooks) { state.withLock { $0.hooks = hooks } }

    /// The access token to send now. Renews it when it is about to run out, or when `spent` is the one the site
    /// just turned down. Throws `.notAuthorized` when the site ends the login, and `.offline` or a server error
    /// when it cannot be asked; the tokens stay then.
    public func accessToken(replacing spent: String? = nil) async throws -> String {
        try await accessToken(replacing: spent, over: SiteHTTP.sharedSession)
    }

    func accessToken(replacing spent: String?, over session: URLSession) async throws -> String {
        let (current, task) = try state.withLock { state -> (OAuthTokens, Task<OAuthTokens, any Error>?) in
            if state.isRefused { throw RavenError.notAuthorized }
            let current = state.tokens
            // Refused already asked for, or somebody renewed it meanwhile.
            let isWanted = spent.map { $0 == current.accessToken } ?? (Date.now >= current.expiresAt - Self.margin)
            guard isWanted, !state.isEnded else { return (current, nil) }
            let task = state.running ?? Task { try await self.refresh(current, over: session) }
            state.running = task
            return (current, task)
        }
        guard let task else { return current.accessToken }
        do {
            return try await task.value.accessToken
        } catch where spent == nil && error as? RavenError != .notAuthorized && Date.now < current.expiresAt {
            // The site did not answer, and the token has some time left.
            return current.accessToken
        }
    }

    /// True while a connection made with `token` could still ask the site for something.
    func isCurrent(_ token: String) -> Bool {
        let tokens = tokens
        return tokens.accessToken == token && Date.now < tokens.expiresAt
    }

    /// Log out: nothing is renewed or stored from here on.
    public func end() { state.withLock { $0.isEnded = true } }

    /// Best effort. Also revokes what a refresh that is still on its way brings back.
    public func revoke() async {
        let (tokens, running) = state.withLock { state in
            state.isEnded = true
            return (state.tokens, state.running)
        }
        await OAuth.revoke(tokens)
        if let newer = try? await running?.value { await OAuth.revoke(newer) }
    }

    /// A token this close to its end is renewed before it is sent.
    private static let margin: TimeInterval = 300

    private func refresh(_ old: OAuthTokens, over session: URLSession) async throws -> OAuthTokens {
        defer { state.withLock { $0.running = nil } }
        let new: OAuthTokens
        do {
            new = try await OAuth.refresh(old, over: session)
        } catch RavenError.notAuthorized {
            let hooks = state.withLock { state in
                let hooks = state.isEnded ? nil : state.hooks
                (state.isEnded, state.isRefused) = (true, true)
                return hooks
            }
            await hooks?.refused()
            throw RavenError.notAuthorized
        }
        if let hooks = state.withLock({ $0.isEnded ? nil : $0.hooks }) {
            do {
                try await hooks.save(new)
            } catch {
                let isFirst = state.withLock { state in
                    defer { state.didReportSaveFailure = true }
                    return !state.didReportSaveFailure
                }
                if isFirst { await hooks.saveFailed() }
            }
        }
        state.withLock { $0.tokens = new }
        return new
    }
}

/// Frappe's OAuth code flow with PKCE, for a public client: what Raven's own mobile app does.
public enum OAuth {
    public static let scheme = "raven.thecommit.company"
    static let redirect = "\(scheme)://oauth"
    private static let scope = "all openid"

    /// One trip to the browser.
    public struct Request: Sendable {
        /// The page to open.
        public let url: URL
        let siteURL: URL
        let clientID: String
        let state: String
        let verifier: String

        /// nil for a site whose address cannot take the request.
        public init?(siteURL: URL, clientID: String) {
            let (state, verifier) = (OAuth.random(16), OAuth.random(32))
            let query = [
                ("client_id", clientID), ("response_type", "code"), ("scope", OAuth.scope),
                ("redirect_uri", OAuth.redirect), ("state", state),
                ("code_challenge", OAuth.challenge(for: verifier)), ("code_challenge_method", "S256"),
            ].map { "\($0.0)=\(SiteHTTP.encode($0.1))" }.joined(separator: "&")
            guard siteURL.isSafeForSecrets,
                  let url = URL(string: "/api/method/frappe.integrations.oauth2.authorize?\(query)", relativeTo: siteURL)
            else { return nil }
            (self.url, self.siteURL, self.clientID, self.state, self.verifier) =
                (url.absoluteURL, siteURL, clientID, state, verifier)
        }

        /// What a callback address says.
        public enum Answer: Equatable, Sendable {
            case code(String), denied, wrongState, noCode
            /// Not our redirect address at all.
            case foreign
        }

        public func answer(in url: URL) -> Answer {
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme?.lowercased() == OAuth.scheme,
                  parts.host == "oauth", parts.port == nil, parts.user == nil, ["", "/"].contains(parts.path)
            else { return .foreign }
            func value(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
            // Some versions of Frappe leave the state out of a denial.
            if value("error") != nil, value("state") == nil || value("state") == state { return .denied }
            guard value("state") == state else { return .wrongState }
            guard let code = value("code"), !code.isEmpty else { return .noCode }
            return .code(code)
        }

        /// For a callback that arrives from outside the browser session: only one that carries our state counts.
        public func isAnswered(by url: URL) -> Bool {
            let isOurs = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .contains { $0.name == "state" && $0.value == state } == true
            return isOurs && answer(in: url) != .foreign
        }

        /// Exchanges the code for tokens. A code works once.
        public func tokens(for code: String) async throws -> OAuthTokens {
            try await tokens(for: code, over: SiteHTTP.sharedSession)
        }

        func tokens(for code: String, over session: URLSession) async throws -> OAuthTokens {
            let form = [
                ("grant_type", "authorization_code"), ("code", code), ("client_id", clientID),
                ("redirect_uri", OAuth.redirect), ("code_verifier", verifier),
            ]
            do {
                return try await OAuth.exchange(form, site: siteURL, clientID: clientID, keeping: nil, over: session)
            } catch RavenError.notAuthorized {
                throw RavenError.server(status: 400, message: "The site didn't accept this login. Try again.")
            }
        }
    }

    static func refresh(_ old: OAuthTokens, over session: URLSession) async throws -> OAuthTokens {
        // Without one there is nothing to try.
        guard let token = old.refreshToken else { throw RavenError.notAuthorized }
        let form = [("grant_type", "refresh_token"), ("refresh_token", token), ("client_id", old.clientID)]
        return try await exchange(form, site: old.siteURL, clientID: old.clientID, keeping: token, over: session)
    }

    static func revoke(_ tokens: OAuthTokens, over session: URLSession = SiteHTTP.sharedSession) async {
        let all = [(tokens.refreshToken, "refresh_token"), (tokens.accessToken, "access_token")]
        for case (let token?, let hint) in all {
            _ = try? await post(
                "revoke_token", [("token", token), ("token_type_hint", hint), ("client_id", tokens.clientID)],
                to: tokens.siteURL, over: session)
        }
    }

    /// base64url of random bytes from the system's secure generator.
    static func random(_ bytes: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<bytes).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// `.notAuthorized` means the site looked and said no. Anything else says nothing about the tokens.
    /// No text of the site's answer goes into the error: it could repeat what was sent.
    private static func exchange(
        _ form: [(String, String)], site: URL, clientID: String, keeping refreshToken: String?, over session: URLSession
    ) async throws -> OAuthTokens {
        let (status, reply) = try await post("get_token", form, to: site, over: session)
        if [400, 401, 403].contains(status), reply?.string("error") != nil { throw RavenError.notAuthorized }
        guard (200..<300).contains(status), let reply, let access = reply.string("access_token") else {
            throw RavenError.server(status: status, message: "The site couldn't finish the login (status \(status)). Try again.")
        }
        return OAuthTokens(
            siteURL: site, clientID: clientID, accessToken: access,
            refreshToken: reply.string("refresh_token") ?? refreshToken,
            expiresAt: .now + (reply.number("expires_in") ?? 3600))
    }

    private static func post(
        _ method: String, _ form: [(String, String)], to site: URL, over session: URLSession
    ) async throws -> (status: Int, reply: WireObject?) {
        guard site.isSafeForSecrets,
              let url = URL(string: "/api/method/frappe.integrations.oauth2.\(method)", relativeTo: site)
        else { throw RavenError.badResponse }
        var request = URLRequest(url: url.absoluteURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form.map { "\($0.0)=\(SiteHTTP.encode($0.1))" }.joined(separator: "&").utf8)
        do {
            let (data, response) = try await session.data(for: request)
            guard let status = (response as? HTTPURLResponse)?.statusCode else { throw RavenError.badResponse }
            return (status, WireObject(data))
        } catch let error as URLError {
            throw SiteHTTP.readable(error)
        }
    }
}

/// Printing or dumping any of these must not show a token, a code or a verifier.
extension OAuthTokens: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "OAuthTokens(\(siteURL.origin ?? "?"))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["siteURL": siteURL]) }
}

extension OAuthLogin: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "OAuthLogin(\(tokens.siteURL.origin ?? "?"))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension OAuth.Request: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "OAuth.Request(\(siteURL.origin ?? "?"))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["siteURL": siteURL]) }
}

extension OAuth.Request.Answer: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        switch self {
        case .code: "code"
        case .denied: "denied"
        case .wrongState: "wrongState"
        case .noCode: "noCode"
        case .foreign: "foreign"
        }
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}
