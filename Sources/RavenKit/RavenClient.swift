import Foundation

/// Frappe REST calls. Stateless and safe to share.
public struct RavenClient: Sendable {
    public let credentials: Credentials
    let http: SiteHTTP

    public init(credentials: Credentials) { self.init(credentials: credentials, session: SiteHTTP.sharedSession) }

    init(credentials: Credentials, session: URLSession) {
        self.credentials = credentials
        http = SiteHTTP(siteURL: credentials.siteURL, credentials: credentials, session: session)
    }

    /// Turns what a person types ("chat.example.com", "https://x.y/raven/") into a site origin.
    /// Returns nil for http, except on localhost, because the API secret travels in a header.
    public static func normalizedSiteURL(_ input: String) -> URL? {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = input.contains("://") ? input : "https://\(input)"
        // Without `encodingInvalidCharacters: false`, "not a url" would become a host.
        guard let url = URL(string: text, encodingInvalidCharacters: false), url.user == nil, url.password == nil,
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host(percentEncoded: false), isHostName(host),
              url.port.map({ (1...65_535).contains($0) }) ?? true,
              url.isSafeForSecrets, let origin = url.origin
        else { return nil }
        return URL(string: origin)
    }

    /// Needs no login. Throws `.ravenUnavailable` when the site has no Raven.
    public static func siteInfo(for siteURL: URL) async throws -> SiteInfo {
        try await siteInfo(for: siteURL, session: SiteHTTP.sharedSession)
    }

    public func siteInfo() async throws -> SiteInfo {
        try await Self.siteInfo(for: credentials.siteURL, session: http.session)
    }

    static func siteInfo(for siteURL: URL, session: URLSession) async throws -> SiteInfo {
        do {
            let reply = try await SiteHTTP(siteURL: siteURL, session: session).get("raven.api.raven_mobile.get_client_id")
            guard let info = WireObject(reply).flatMap(SiteInfo.init) else { throw RavenError.ravenUnavailable }
            return info
        } catch RavenError.badResponse {
            throw RavenError.ravenUnavailable
        } catch RavenError.server(let status, _) where (300..<500).contains(status) && status != 408 && status != 429 {
            throw RavenError.ravenUnavailable
        }
    }

    public func currentUser() async throws -> User {
        do {
            return try decoded(await http.get("raven.api.raven_users.get_current_raven_user"), User.init)
        } catch RavenError.server(403, _) {
            throw RavenError.notAuthorized
        } catch RavenError.server(let status, _) where status == 404 || status == 417 {
            // 417: no such method, or no Raven User role. 404: the role, but no Raven User record.
            throw RavenError.ravenUnavailable
        }
    }

    public func users() async throws -> [User] {
        try rows(await http.get("raven.api.raven_users.get_list")).compactMap(User.init)
    }

    /// Channels and DMs together, archived ones left out.
    public func channels() async throws -> [Channel] {
        let reply = try decoded(await http.get("raven.api.raven_channel.get_all_channels")) { $0 }
        return ["channels", "dm_channels"].flatMap { WireObject.list(reply.fields[$0]) }.compactMap(Channel.init)
    }

    /// Channel id to unread count. Channels with nothing unread are absent.
    public func unreadCounts() async throws -> [String: Int] {
        let rows = try rows(await http.get("raven.api.raven_message.get_unread_count_for_channels"))
        return unreadByID(rows)
    }

    /// Channel or thread id to the unread messages that mention me, each with its creation time. Only the latest 100.
    public func unreadMentions() async throws -> [String: [String: String]] {
        let rows = try rows(await http.get(
            "raven.api.notifications.get_notifications",
            [("notification_type", "mention"), ("unread_only", "true"), ("limit", "100")]))
        return rows.reduce(into: [:]) { result, row in
            guard let channelID = row.string("channel_id"), let messageID = row.string("message_id") else { return }
            result[channelID, default: [:]][messageID] = row.string("creation") ?? ""
        }
    }

    /// Reading a channel does not mark its mentions as read. Raven keeps the two apart.
    public func markMentionsRead(_ messageIDs: Set<String>) async throws {
        try await http.post("raven.api.notifications.mark_message_notifications_read", ["message_ids": messageIDs.sorted()])
    }

    /// The latest page. Never moves the read marker; use `markRead`.
    public func messages(in channelID: String, limit: Int = 30) async throws -> MessagePage {
        try await page("get_messages", in: channelID, limit: limit, ("update_last_visit", "false"))
    }

    public func messages(in channelID: String, before messageID: String, limit: Int = 30) async throws -> MessagePage {
        try await page("get_older_messages", in: channelID, limit: limit, ("from_message", messageID))
    }

    /// `html` must already be escaped (see `MessageHTML.escape`).
    public func send(html: String, to channelID: String, replyingTo messageID: String? = nil, silently: Bool = false) async throws -> Message {
        var body: [String: Any] = ["channel_id": channelID, "text": html]
        if silently { body["send_silently"] = true }
        if let messageID {
            body["is_reply"] = true
            body["linked_message"] = messageID
        }
        let reply = try await http.post("raven.api.raven_message.send_message", body)
        return try decoded(reply) { Message($0, channelID: channelID) }
    }

    /// Adds the reaction, or removes it when the user already reacted with it.
    public func toggleReaction(_ emoji: String, on messageID: String) async throws {
        try await http.post("raven.api.reactions.react", ["message_id": messageID, "reaction": emoji])
    }

    /// The same for a reaction already on the message. Custom emoji only work this way, because Raven needs their name too.
    public func toggleReaction(_ reaction: Reaction, on messageID: String) async throws {
        guard reaction.isCustom else { return try await toggleReaction(reaction.value, on: messageID) }
        try await http.post("raven.api.reactions.react", [
            "message_id": messageID, "reaction": reaction.value, "is_custom": true, "emoji_name": reaction.key,
        ])
    }

    /// Marks everything up to `createdAt` (a raw server timestamp) as read.
    public func markRead(_ channelID: String, upTo createdAt: String) async throws {
        let reply = try await http.post(
            "raven.api.raven_channel_member.track_visit", ["channel_id": channelID, "last_visit": createdAt])
        if reply as? Bool == false {
            throw RavenError.server(status: 503, message: "The site is read-only right now.")
        }
    }

    /// Downloads a file. The auth header is sent only for the site's own private files, never elsewhere,
    /// and is dropped when a redirect leaves the site.
    public func data(at path: String) async throws -> Data { try await http.data(at: path) }

    /// Page to open in the browser for things this app does not support.
    public func webURL(channel: Channel, messageID: String? = nil) -> URL {
        let folder = channel.isDirectMessage ? "dm-channel" : channel.workspace
        guard let folder, let site = credentials.siteURL.origin else { return credentials.siteURL.appending(path: "raven") }
        let page = "\(site)/raven/\(SiteHTTP.encode(folder))/\(SiteHTTP.encode(channel.id))"
        let query = messageID.map { "?message_id=\(SiteHTTP.encode($0))" } ?? ""
        return URL(string: page + query) ?? credentials.siteURL
    }

    /// Tells a bad key from a server in trouble. True only when the site itself refuses the key.
    func isKeyRefused() async -> Bool {
        do {
            _ = try await http.get("frappe.auth.get_logged_user")
            return false
        } catch RavenError.notAuthorized, RavenError.server(403, _) {
            return true
        } catch {
            return false
        }
    }

    private func page(
        _ method: String, in channelID: String, limit: Int, _ extra: (String, String)
    ) async throws -> MessagePage {
        let parameters = [("channel_id", channelID), ("limit", String(limit)), extra]
        let reply = try await http.get("raven.api.chat_stream.\(method)", parameters)
        guard let page = MessagePage(reply, channelID: channelID) else { throw RavenError.badResponse }
        return page
    }

    /// Rows of {name, unread_count}.
    func unreadByID(_ rows: [WireObject]) -> [String: Int] {
        let counts = rows.compactMap { row -> (String, Int)? in
            guard let id = row.string("name"), let count = row.count("unread_count"), count >= 1 else { return nil }
            return (id, count)
        }
        return Dictionary(counts) { first, _ in first }
    }

    func rows(_ reply: Any?) throws -> [WireObject] {
        guard reply is [Any] else { throw RavenError.badResponse }
        return WireObject.list(reply)
    }

    func decoded<Value>(_ reply: Any?, _ decode: (WireObject) -> Value?) throws -> Value {
        guard let value = WireObject(reply).flatMap(decode) else { throw RavenError.badResponse }
        return value
    }

    /// A dotted name or localhost. A single word is almost always a typo, not a server.
    private static func isHostName(_ host: String) -> Bool {
        if URL.isLocal(host: host) { return true }
        if host.contains(":") { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count > 1 && labels.allSatisfy { label in
            !label.isEmpty && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        }
    }
}
