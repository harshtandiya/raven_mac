import Foundation

/// One text frame of Socket.IO v5 over Engine.IO v4, seen from a client that uses a single namespace.
enum SocketFrame {
    case open(pingInterval: Duration, pingTimeout: Duration)
    case ping
    case joined
    case refused(String)
    case closed
    case event(name: String, payload: WireObject?)
    case ignored

    init(_ text: String, site: String) {
        let body = text.dropFirst()
        self = switch text.first {
        case "0": Self.open(body)
        case "1": .closed
        case "2": .ping
        case "4": Self.message(body, site: site)
        default: .ignored
        }
    }

    static func join(site: String) -> String { "40/\(site)," }
    static let pong = "3"

    static func emit(_ event: [String], site: String) -> String {
        let json = try? JSONSerialization.data(withJSONObject: event, options: .withoutEscapingSlashes)
        return "42/\(site)," + String(decoding: json ?? Data("[]".utf8), as: UTF8.self)
    }

    private static func open(_ body: Substring) -> SocketFrame {
        let handshake = WireObject(String(body))
        func milliseconds(_ key: String, default value: Double) -> Duration {
            // A zero or a huge number from a broken server must not spin or switch off the watchdog.
            .milliseconds(min(max(handshake?.number(key) ?? value, 10), 300_000))
        }
        return .open(
            pingInterval: milliseconds("pingInterval", default: 25_000),
            pingTimeout: milliseconds("pingTimeout", default: 20_000))
    }

    /// `<type>[/namespace,][ack id][json]`
    private static func message(_ body: Substring, site: String) -> SocketFrame {
        var rest = body.dropFirst()
        var namespace = "/"
        if rest.first == "/" {
            namespace = String(rest.prefix { $0 != "," })
            rest = rest.dropFirst(namespace.count + 1)
        }
        guard namespace == "/\(site)" else { return .ignored }
        switch body.first {
        case "0": return .joined
        case "1": return .closed
        case "2": return event(rest.drop { ("0"..."9").contains($0) })
        case "4": return .refused(reason(String(rest)))
        default: return .ignored
        }
    }

    private static func event(_ json: Substring) -> SocketFrame {
        guard let items = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any],
              let name = items.first as? String
        else { return .ignored }
        return .event(name: name, payload: items.count > 1 ? WireObject(items[1]) : nil)
    }

    /// Node sends {"message": text}; the Python server can also send a bare string.
    private static func reason(_ json: String) -> String {
        if let message = WireObject(json)?.string("message") { return message }
        let bare = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed) as? String
        return bare ?? "The server refused the connection."
    }
}

extension RealtimeEvent {
    /// nil for events this app does not use, and for ones it cannot read.
    init?(name: String, payload: WireObject?) {
        if name == "channel_list_updated" {
            self = .channelListChanged
            return
        }
        if name == "raven_reminders_updated" {
            self = .remindersUpdated
            return
        }
        if name == "raven_scheduled_message_updated" {
            self = .scheduledUpdated
            return
        }
        if name == "raven_mention", let payload, payload.flag("removed") == true {
            guard let messageID = payload.string("message_id") else { return nil }
            self = .mentionRemoved(messageID: messageID)
            return
        }
        if name == "raven:user_active_state_updated" {
            guard let userID = payload?.string("user"), let isActive = payload?.flag("active") else { return nil }
            self = .presenceChanged(userID: userID, isActive: isActive)
            return
        }
        if name == "raven_channel_typers" {
            guard let channelID = payload?.string("channel"), let userIDs = payload?.fields["users"] as? [String] else { return nil }
            self = .typersChanged(channelID: channelID, userIDs: userIDs)
            return
        }
        if name == "raven_reaction_notification" {
            guard let messageID = payload?.string("message_id") else { return nil }
            self = .reactionNotification(messageID: messageID, removed: payload?.flag("removed") == true)
            return
        }
        guard let payload, let channelID = payload.string("channel_id") else { return nil }
        if name == "thread_reply" {
            // Here `channel_id` is the thread. The server does not name the parent.
            self = .threadReply(
                threadID: channelID, parentID: nil, replyCount: payload.count("number_of_replies"),
                lastReplyAt: payload.string("last_message_timestamp"))
            return
        }
        if name == "raven:unread_thread_count_updated" {
            // A delete can only lower the count. Its `thread_reply` (without a time) covers it.
            guard payload.string("event_type") != "message_deleted" else { return nil }
            self = .unreadThread(threadID: channelID, senderID: payload.string("sent_by"),
                at: payload.string("last_message_timestamp"))
            return
        }
        if name == "raven:unread_channel_count_updated" {
            self = .channelActivity(ChannelActivity(payload, channelID: channelID))
            return
        }
        if name == "link_previews_updated" {
            // The server event omits `status` and only sends fetched previews.
            let previews = WireObject.list(payload.fields["previews"]).compactMap { LinkPreview($0, defaultStatus: .fetched) }
            self = .linkPreviewsUpdated(channelID: channelID, previews: previews)
            return
        }
        guard let messageID = payload.string("message_id") else { return nil }
        let details = payload.object("message_details")
        switch name {
        case "message_created":
            guard let message = details.flatMap({ Message($0, id: messageID, channelID: channelID) }) else { return nil }
            self = .messageCreated(message)
        case "message_edited":
            guard let edit = details.flatMap({ MessageEdit($0, id: messageID, channelID: channelID) }) else { return nil }
            self = .messageEdited(edit)
        case "message_deleted":
            self = .messageDeleted(channelID: channelID, messageID: messageID)
        case "message_reacted":
            self = .reactionsChanged(
                channelID: channelID, messageID: messageID, reactions: Reaction.list(payload.fields["reactions"]))
        case "message_saved":
            self = .messageSaved(channelID: channelID, messageID: messageID, userIDs: payload.names("liked_by"))
        case "raven_mention":
            self = .mentioned(channelID: channelID, messageID: messageID)
        case "poll_update":
            guard let pollID = payload.string("poll_id") else { return nil }
            self = .pollUpdated(channelID: channelID, messageID: messageID, pollID: pollID)
        default:
            return nil
        }
    }
}

extension MessageEdit {
    init?(_ row: WireObject, id: String, channelID: String) {
        // When a thread is deleted, Raven sends an "edit" that holds only is_thread.
        // As a MessageEdit it would wipe the message's text, so it is left for the next refetch.
        guard row.fields.keys.contains("text") else { return nil }
        let content = Message.content(row)
        let links: String? = row.fields.keys.contains("links") ? (row.string("links") ?? "") : nil
        self.init(
            channelID: channelID, messageID: id, html: content.html, plainText: content.plain,
            isEdited: row.flag("is_edited") ?? false, isThread: row.flag("is_thread") ?? false,
            reactions: Reaction.list(row.fields["message_reactions"]),
            links: links, hideLinkPreview: row.flag("hide_link_preview"))
    }
}

extension ChannelActivity {
    init(_ row: WireObject, channelID: String) {
        let at = row.string("last_message_timestamp")
        let kind: Kind = switch row.string("event_type") {
        case "new_message": .newMessage
        case "message_edited": .edited
        case "message_deleted": .deleted
        // Older servers name no type and only send this event for new messages.
        case nil where at != nil: .newMessage
        default: .other
        }
        self.init(
            channelID: channelID, kind: kind, senderID: row.string("sent_by"),
            isDirectMessage: row.flag("is_dm_channel") ?? false, at: at,
            preview: row.object("last_message_details").flatMap(Message.preview),
            isThread: row.flag("is_thread") ?? false)
    }
}
