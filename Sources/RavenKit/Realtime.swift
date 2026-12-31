import Foundation

public enum RealtimeEvent: Sendable {
    /// Joined the site. `isReconnect` means events were missed: refetch channels, unread counts and the open channel.
    case connected(isReconnect: Bool)
    case disconnected
    /// The server refused the login. The connection stops trying.
    case rejected(reason: String)
    case messageCreated(Message)
    case messageEdited(MessageEdit)
    case messageDeleted(channelID: String, messageID: String)
    case reactionsChanged(channelID: String, messageID: String, reactions: [Reaction])
    case channelActivity(ChannelActivity)
    case mentioned(channelID: String, messageID: String)
    case channelListChanged
}

/// `message_edited` leaves out id fields and author, so it is a patch and not a `Message`.
public struct MessageEdit: Sendable, Equatable {
    public var channelID: String
    public var messageID: String
    public var html: String
    public var plainText: String
    public var isEdited: Bool
    public var isThread: Bool
    public var reactions: [Reaction]

    public init(channelID: String, messageID: String, html: String, plainText: String, isEdited: Bool, isThread: Bool, reactions: [Reaction]) {
        self.channelID = channelID
        self.messageID = messageID
        self.html = html
        self.plainText = plainText
        self.isEdited = isEdited
        self.isThread = isThread
        self.reactions = reactions
    }
}

/// `raven:unread_channel_count_updated`: something happened in a channel, open or not.
/// Despite its name it has no count.
public struct ChannelActivity: Sendable, Equatable {
    public enum Kind: Sendable { case newMessage, edited, deleted, other }
    public var channelID: String
    public var kind: Kind
    public var senderID: String?
    public var isDirectMessage: Bool
    /// Raw server timestamp. Absent on edits.
    public var at: String?
    /// Only sent for DMs.
    public var preview: String?

    public init(channelID: String, kind: Kind, senderID: String?, isDirectMessage: Bool, at: String?, preview: String?) {
        self.channelID = channelID
        self.kind = kind
        self.senderID = senderID
        self.isDirectMessage = isDirectMessage
        self.at = at
        self.preview = preview
    }
}

/// Live connection to Frappe's Socket.IO server. Reconnects by itself until `stop()`.
public actor RealtimeConnection {
    /// One consumer. Finishes after `stop()`.
    public nonisolated let events: AsyncStream<RealtimeEvent>

    public init(credentials: Credentials, siteName: String) { fatalError("stub") }

    public func start() { fatalError("stub") }
    public func stop() { fatalError("stub") }
    /// Call on wake from sleep and when the network returns: checks the socket now instead of waiting for backoff.
    public func reconnectNow() { fatalError("stub") }
    /// Receive live messages of this channel. Kept across reconnects.
    public func subscribe(to channelID: String) { fatalError("stub") }
    public func unsubscribe(from channelID: String) { fatalError("stub") }
}
