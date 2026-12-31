import Foundation

/// Frappe REST calls. Stateless and safe to share.
public struct RavenClient: Sendable {
    public let credentials: Credentials

    public init(credentials: Credentials) { self.credentials = credentials }

    /// Turns what a person types ("chat.example.com", "https://x.y/raven/") into a site origin.
    /// Returns nil for http, except on localhost, because the API secret travels in a header.
    public static func normalizedSiteURL(_ input: String) -> URL? { fatalError("stub") }

    /// Needs no login. Throws `.ravenUnavailable` when the site has no Raven.
    public static func siteInfo(for siteURL: URL) async throws -> SiteInfo { fatalError("stub") }

    public func currentUser() async throws -> User { fatalError("stub") }
    public func users() async throws -> [User] { fatalError("stub") }
    /// Channels and DMs together, archived ones left out.
    public func channels() async throws -> [Channel] { fatalError("stub") }
    /// Channel id to unread count. Channels with nothing unread are absent.
    public func unreadCounts() async throws -> [String: Int] { fatalError("stub") }

    /// The latest page. Never moves the read marker; use `markRead`.
    public func messages(in channelID: String, limit: Int = 30) async throws -> MessagePage { fatalError("stub") }
    public func messages(in channelID: String, before messageID: String, limit: Int = 30) async throws -> MessagePage { fatalError("stub") }

    /// `html` must already be escaped (see `MessageHTML.escape`).
    public func send(html: String, to channelID: String, replyingTo messageID: String? = nil) async throws -> Message { fatalError("stub") }
    /// Adds the reaction, or removes it when the user already reacted with it.
    public func toggleReaction(_ emoji: String, on messageID: String) async throws { fatalError("stub") }
    /// Marks everything up to `createdAt` (a raw server timestamp) as read.
    public func markRead(_ channelID: String, upTo createdAt: String) async throws { fatalError("stub") }

    /// Downloads a file. The auth header is sent only to the site's own origin, never elsewhere,
    /// and is dropped when a redirect leaves the site.
    public func data(at path: String) async throws -> Data { fatalError("stub") }
    /// Page to open in the browser for things this app does not support.
    public func webURL(channel: Channel, messageID: String? = nil) -> URL { fatalError("stub") }
}
