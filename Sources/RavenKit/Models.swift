import Foundation

/// How to reach a Raven site, with an API key or with the tokens of a browser login.
/// Secrets and tokens never go into logs or error messages.
public struct Credentials: Codable, Sendable, Equatable {
    public var siteURL: URL
    public var apiKey: String
    public var apiSecret: String
    /// Only for a local bench, where the socket server has its own port. `nil` means the site origin.
    public var socketURL: URL?
    /// Set for a browser login, and then the key and secret are empty. Logins saved before there was one have none.
    public private(set) var oauth: OAuthLogin?

    public init(siteURL: URL, apiKey: String, apiSecret: String, socketURL: URL? = nil) {
        self.siteURL = siteURL
        self.apiKey = apiKey
        self.apiSecret = apiSecret
        self.socketURL = socketURL
    }

    public init(tokens: OAuthTokens, socketURL: URL? = nil) {
        self.init(siteURL: tokens.siteURL, apiKey: "", apiSecret: "", socketURL: socketURL)
        oauth = OAuthLogin(tokens)
    }

    /// Where the live server is. A bench on this Mac serves it on a port of its own, 1000 above the site's
    /// (8000 and 9000, 8001 and 9001), so that is the guess when no socket address was given.
    public var liveURL: URL {
        if let socketURL { return socketURL }
        guard URL.isLocal(host: siteURL.host(percentEncoded: false) ?? ""), let port = siteURL.port, port <= 64_535,
              var parts = URLComponents(url: siteURL, resolvingAgainstBaseURL: false) else { return siteURL }
        parts.port = port + 1000
        return parts.url ?? siteURL
    }
}

/// From `raven.api.raven_mobile.get_client_id`, which needs no login.
public struct SiteInfo: Sendable, Equatable {
    /// The socket namespace. It can differ from the URL's host on custom domains.
    public var siteName: String
    /// Frappe sends dates without an offset, in this zone.
    public var timeZone: TimeZone
    public var ravenVersion: String?
    public var frappeVersion: String?
    /// For the browser login. nil when the site has no client this app can use.
    public var clientID: String?

    public init(
        siteName: String, timeZone: TimeZone, ravenVersion: String? = nil, frappeVersion: String? = nil, clientID: String? = nil
    ) {
        self.siteName = siteName
        self.timeZone = timeZone
        self.ravenVersion = ravenVersion
        self.frappeVersion = frappeVersion
        self.clientID = clientID
    }
}

public struct User: Identifiable, Sendable, Hashable {
    public var id: String
    public var fullName: String
    /// Site-relative or absolute. Private files need the auth header: load with `RavenClient.data(at:)`.
    public var imagePath: String?
    public var isBot: Bool
    public var isEnabled: Bool

    public init(id: String, fullName: String, imagePath: String? = nil, isBot: Bool = false, isEnabled: Bool = true) {
        self.id = id
        self.fullName = fullName
        self.imagePath = imagePath
        self.isBot = isBot
        self.isEnabled = isEnabled
    }
}

public struct Channel: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable { case `public` = "Public", `private` = "Private", open = "Open" }

    public var id: String
    public var name: String
    public var kind: Kind
    public var workspace: String?
    public var about: String?
    public var isDirectMessage: Bool
    /// The other person in a DM. In a note-to-self DM it is the current user.
    public var peerID: String?
    /// False for a public channel the user can read but has not joined.
    public var isMember: Bool
    public var isMuted: Bool
    /// Raw server timestamp; compares correctly as a string.
    public var lastMessageAt: String?
    public var lastMessagePreview: String?
    /// Who wrote it: a user, or a bot.
    public var lastMessageSenderID: String?
    /// Pinned messages, the oldest pin first. Not to be confused with the favourites, `Session.pinnedIDs`.
    public var pinnedMessageIDs: [String]
    /// Whether I am one of its admins.
    public var isAdmin: Bool
    /// Who made it.
    public var createdBy: String?

    public init(
        id: String, name: String, kind: Kind = .public, workspace: String? = nil, about: String? = nil,
        isDirectMessage: Bool = false, peerID: String? = nil, isMember: Bool = true, isMuted: Bool = false,
        lastMessageAt: String? = nil, lastMessagePreview: String? = nil, lastMessageSenderID: String? = nil,
        pinnedMessageIDs: [String] = [], isAdmin: Bool = false, createdBy: String? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.workspace = workspace
        self.about = about
        self.isDirectMessage = isDirectMessage
        self.peerID = peerID
        self.isMember = isMember
        self.isMuted = isMuted
        self.lastMessageAt = lastMessageAt
        self.lastMessagePreview = lastMessagePreview
        self.lastMessageSenderID = lastMessageSenderID
        self.pinnedMessageIDs = pinnedMessageIDs
        self.isAdmin = isAdmin
        self.createdBy = createdBy
    }
}

public struct Reaction: Sendable, Hashable, Identifiable {
    /// The emoji, or an image path when `isCustom`.
    public var value: String
    /// The server's key: the emoji itself, or the custom emoji's name.
    public var key: String
    public var isCustom: Bool
    public var userIDs: [String]
    public var id: String { key }

    public init(value: String, key: String, isCustom: Bool = false, userIDs: [String]) {
        self.value = value
        self.key = key
        self.isCustom = isCustom
        self.userIDs = userIDs
    }
}

public struct Message: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable {
        case text = "Text", image = "Image", file = "File", poll = "Poll", system = "System"
        case voice = "Voice", location = "Location", contact = "Contact"
        /// A type this app does not know yet. Shown as plain content with an "Open in browser" link.
        case unknown
    }

    public struct Quote: Sendable, Hashable {
        public var messageID: String
        public var authorID: String
        public var preview: String

        public init(messageID: String, authorID: String, preview: String) {
            self.messageID = messageID
            self.authorID = authorID
            self.preview = preview
        }
    }

    public var id: String
    public var channelID: String
    /// The person or bot to show as the sender.
    public var authorID: String
    public var kind: Kind
    /// Untrusted HTML from Raven's editor. Render only through `MessageHTML.parse`.
    public var html: String
    /// Plain text of the message. For files, the caption or the file name.
    public var plainText: String
    /// Raw server timestamp ("2026-12-31 19:13:05.123456"). Compares correctly as a string.
    public var createdAt: String
    public var filePath: String?
    public var fileSize: Int?
    public var batchID: String?
    public var thumbnailPath: String?
    public var imageWidth: Double?
    public var imageHeight: Double?
    public var reactions: [Reaction]
    public var quote: Quote?
    public var isEdited: Bool
    public var isForwarded: Bool
    /// True when a thread hangs off this message. The thread's channel id equals the message id.
    public var isThread: Bool
    /// Set for `kind == .poll`.
    public var pollID: String?
    /// Server-extracted raw URLs, one per line.
    public var links: String?
    /// True when the sender hid the link preview for everyone.
    public var hideLinkPreview: Bool
    /// Everybody who saved the message. The server sends no answer for me alone, and only some calls have it.
    public var savedBy: Set<String>
    /// What `json` says, for voice, location and contact messages.
    public var payload: MessagePayload?

    public init(
        id: String, channelID: String, authorID: String, kind: Kind = .text, html: String = "",
        plainText: String = "", createdAt: String, filePath: String? = nil, fileSize: Int? = nil, batchID: String? = nil,
        thumbnailPath: String? = nil, imageWidth: Double? = nil, imageHeight: Double? = nil, reactions: [Reaction] = [],
        quote: Quote? = nil, isEdited: Bool = false, isForwarded: Bool = false, isThread: Bool = false,
        links: String? = nil, hideLinkPreview: Bool = false, pollID: String? = nil, savedBy: Set<String> = [],
        payload: MessagePayload? = nil
    ) {
        self.id = id
        self.channelID = channelID
        self.authorID = authorID
        self.kind = kind
        self.html = html
        self.plainText = plainText
        self.createdAt = createdAt
        self.filePath = filePath
        self.fileSize = fileSize
        self.batchID = batchID
        self.thumbnailPath = thumbnailPath
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.reactions = reactions
        self.quote = quote
        self.isEdited = isEdited
        self.isForwarded = isForwarded
        self.isThread = isThread
        self.pollID = pollID
        self.links = links
        self.hideLinkPreview = hideLinkPreview
        self.savedBy = savedBy
        self.payload = payload
    }

    public func isSaved(by userID: String) -> Bool { savedBy.contains(userID) }
}

public struct MessagePage: Sendable {
    /// Oldest first (the server sends newest first; the client reverses it).
    public var messages: [Message]
    public var hasOlder: Bool
    /// True when loaded around an older message or paging forward, and newer messages remain.
    public var hasNewer: Bool
    /// How far the user has read, as a raw timestamp. Only the latest page has it.
    public var lastVisit: String?
    /// Stored link previews keyed by raw URL, sent beside the messages.
    public var previews: [String: LinkPreview?]

    public init(
        messages: [Message], hasOlder: Bool, hasNewer: Bool = false, lastVisit: String? = nil,
        previews: [String: LinkPreview?] = [:]
    ) {
        self.messages = messages
        self.hasOlder = hasOlder
        self.hasNewer = hasNewer
        self.lastVisit = lastVisit
        self.previews = previews
    }
}

public enum RavenError: Error, Sendable, Equatable {
    /// 401/403 on login, or a revoked key.
    case notAuthorized
    /// The site answered but has no Raven app, or the user has no Raven User role.
    case ravenUnavailable
    case offline
    /// Readable text from the server, already stripped of HTML.
    case server(status: Int, message: String)
    case badResponse
}

public struct Workspace: Identifiable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var logoPath: String?
    /// Public and not by invite only, so that who leaves can join again.
    public var canRejoin: Bool

    public init(id: String, name: String, logoPath: String? = nil, canRejoin: Bool = false) {
        self.id = id
        self.name = name
        self.logoPath = logoPath
        self.canRejoin = canRejoin
    }
}

/// Which notifications to list. The raw value is the server's `notification_type`.
public enum NotificationFilter: String, Sendable, CaseIterable {
    case all, mention, reaction
}

/// Who is in a thread and how long it is, for the line under its first message.
public struct ThreadSummary: Sendable, Hashable {
    public var memberIDs: [String]
    public var replyCount: Int
    /// Members who muted the thread or turned its notifications off.
    public var quietIDs: Set<String>

    public init(memberIDs: [String], replyCount: Int, quietIDs: Set<String> = []) {
        self.memberIDs = memberIDs
        self.replyCount = replyCount
        self.quietIDs = quietIDs
    }
}

/// A row of the Threads list.
public struct ThreadItem: Identifiable, Sendable, Hashable {
    /// The thread's channel id, which is also the id of its first message.
    public var id: String
    /// The first message. Its `channelID` is the parent conversation.
    public var root: Message
    public var workspace: String?
    public var lastReplyAt: String?
    public var replyCount: Int
    public var isDirectMessage: Bool

    public init(
        id: String, root: Message, workspace: String? = nil, lastReplyAt: String? = nil, replyCount: Int = 0,
        isDirectMessage: Bool = false
    ) {
        self.id = id
        self.root = root
        self.workspace = workspace
        self.lastReplyAt = lastReplyAt
        self.replyCount = replyCount
        self.isDirectMessage = isDirectMessage
    }
}

public enum ThreadScope: Sendable { case mine, other }

public struct NotificationItem: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case mention, reaction(String) }

    public var id: String
    public var kind: Kind
    public var senderID: String
    public var createdAt: String
    public var isRead: Bool
    public var messageID: String
    /// May be a thread.
    public var channelID: String
    /// Set when `channelID` is a thread, if the server says so.
    public var parentChannelID: String?
    public var preview: String

    public init(
        id: String, kind: Kind, senderID: String, createdAt: String, isRead: Bool, messageID: String, channelID: String,
        parentChannelID: String? = nil, preview: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.senderID = senderID
        self.createdAt = createdAt
        self.isRead = isRead
        self.messageID = messageID
        self.channelID = channelID
        self.parentChannelID = parentChannelID
        self.preview = preview
    }
}

public struct SavedItem: Identifiable, Sendable, Hashable {
    public var id: String { message.id }
    public var message: Message
    /// Set when the message is in a thread.
    public var parentChannelID: String?

    public init(message: Message, parentChannelID: String? = nil) {
        self.message = message
        self.parentChannelID = parentChannelID
    }
}

public struct PollOption: Identifiable, Sendable, Hashable {
    public var id: String
    public var text: String
    public var votes: Int
    public var index: Int

    public init(id: String, text: String, votes: Int = 0, index: Int = 0) {
        self.id = id
        self.text = text
        self.votes = max(0, votes)
        self.index = index
    }
}

public struct Poll: Identifiable, Sendable, Hashable {
    public enum FormIssue: Sendable, Equatable {
        case emptyQuestion
        case tooFewOptions
        case duplicateOptions
    }

    public var id: String
    public var ownerID: String
    public var question: String
    public var isAnonymous: Bool
    public var isMultiChoice: Bool
    /// Nil when unlimited (server sends 0 or null).
    public var maxChoices: Int?
    public var isClosed: Bool
    /// Raw server timestamp, if set.
    public var endDate: String?
    /// Unique voters, not the sum of option votes.
    public var totalVotes: Int
    public var options: [PollOption]
    public var myVoteIDs: Set<String>
    /// Option id -> voter user ids. Always empty for anonymous polls.
    public var votesByOption: [String: [String]]

    public init(
        id: String, ownerID: String, question: String, isAnonymous: Bool = false, isMultiChoice: Bool = false,
        maxChoices: Int? = nil, isClosed: Bool = false, endDate: String? = nil, totalVotes: Int = 0,
        options: [PollOption], myVoteIDs: Set<String> = [], votesByOption: [String: [String]] = [:]
    ) {
        self.id = id
        self.ownerID = ownerID
        self.question = question
        self.isAnonymous = isAnonymous
        self.isMultiChoice = isMultiChoice
        self.maxChoices = isMultiChoice ? maxChoices.flatMap { $0 > 0 ? $0 : nil } : nil
        self.isClosed = isClosed
        self.endDate = endDate
        self.totalVotes = max(0, totalVotes)
        self.options = options
        self.myVoteIDs = myVoteIDs
        self.votesByOption = isAnonymous ? [:] : votesByOption
    }

    public var hasVoted: Bool { !myVoteIDs.isEmpty }

    /// Fraction in `0...1` of unique voters who chose this option. In multi-choice polls, options can sum over 1.
    public func share(of option: PollOption) -> Double {
        guard totalVotes > 0, option.votes > 0 else { return 0 }
        return min(1, max(0, Double(option.votes) / Double(totalVotes)))
    }

    public func percent(of option: PollOption) -> Int {
        Int((share(of: option) * 100).rounded())
    }

    /// Always empty for anonymous polls, even if initialized with leaked data.
    public func voters(for optionID: String) -> [String] {
        isAnonymous ? [] : (votesByOption[optionID] ?? [])
    }

    /// Parses `create_poll`'s message content (`question\n1. Option\n2. Option`).
    public static func parseContent(_ content: String) -> (question: String, options: [String]) {
        let lines = content.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let question = lines.first else { return ("", []) }
        let options = lines.dropFirst().map { line -> String in
            var rest = line[...]
            while let first = rest.first, first.isASCII, first.isNumber { rest = rest.dropFirst() }
            guard rest.count < line.count, rest.first == "." else { return line }
            rest = rest.dropFirst()
            if rest.first?.isWhitespace == true { return rest.trimmingCharacters(in: .whitespaces) }
            return line
        }
        return (question, options)
    }

    /// Short single-line summary for quotes, lists and notifications: `"Poll: Lunch?"` or `"Poll"`.
    public static func preview(from content: String?) -> String {
        guard let content else { return "Poll" }
        let question = parseContent(content).question
        return question.isEmpty ? "Poll" : "Poll: \(question)"
    }

    public static func normalizedOptions(_ options: [String]) -> [String] {
        options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public static func formIssue(question: String, options: [String]) -> FormIssue? {
        if question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .emptyQuestion }
        let valid = normalizedOptions(options)
        if valid.count < 2 { return .tooFewOptions }
        var seen: Set<String> = []
        for option in valid where !seen.insert(option.lowercased()).inserted {
            return .duplicateOptions
        }
        return nil
    }
}
