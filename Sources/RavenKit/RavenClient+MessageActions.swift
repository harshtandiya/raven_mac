import Foundation

/// Where a message is forwarded to. A person gets it in our direct message, which the server makes if it has to.
public enum ForwardReceiver: Sendable, Hashable {
    case user(String), channel(String)
}

/// The calls behind a message's menu.
extension RavenClient {
    /// The web app's address for any message. It finds the channel or thread by itself.
    public func messageURL(_ messageID: String) -> URL {
        let site = credentials.siteURL.origin ?? ""
        return URL(string: "\(site)/raven/message/\(SiteHTTP.encode(messageID))") ?? credentials.siteURL
    }

    /// For me only. The server takes the words "Yes" and "No".
    public func setSaved(_ isSaved: Bool, messageID: String) async throws {
        try await http.post(
            "raven.api.raven_message.save_message", ["message_id": messageID, "add": isSaved ? "Yes" : "No"])
    }

    /// Moves my read position to just before the message. The one call that moves it back.
    public func markUnread(from messageID: String, in channelID: String) async throws -> (count: Int, lastVisit: String) {
        let reply = try await http.post(
            "raven.api.raven_channel_member.mark_channel_as_unread", ["channel_id": channelID, "message_id": messageID])
        return try decoded(reply) { row in
            guard let count = row.count("unread_count"), let lastVisit = row.string("last_visit") else { return nil }
            return (count, lastVisit)
        }
    }

    /// Who has read the message, the latest reader first. Without its author and those who hide their receipts.
    public func readers(of messageID: String) async throws -> [String] {
        try rows(await http.get("raven.api.raven_message.get_message_readers", [("message_id", messageID)]))
            .compactMap { $0.string("user_id") }
    }

    /// A file batch goes as a whole. Not atomic: after a refusal some receivers may have it, so nothing retries by itself.
    public func forward(_ messageID: String, to receivers: [ForwardReceiver]) async throws {
        let list = receivers.map { receiver in
            switch receiver {
            case .user(let id): ["type": "User", "name": id]
            case .channel(let id): ["type": "Channel", "name": id]
            }
        }
        try await http.post(
            "raven.api.raven_message.forward_message", ["message_receivers": list, "message_id": messageID])
    }

    /// Pins the message, or unpins it when it is pinned: the server only toggles.
    public func togglePin(_ messageID: String, in channelID: String) async throws {
        try await http.post("raven.api.raven_channel.toggle_pin_message", ["channel_id": channelID, "message_id": messageID])
    }

    /// In no order that says anything: the channel's `pinnedMessageIDs` has the order.
    public func pinnedMessages(in channelID: String) async throws -> [Message] {
        try rows(await http.get("raven.api.raven_message.get_pinned_messages", [("channel_id", channelID)]))
            .compactMap { Message($0) }
    }
}
