import Foundation

extension SiteInfo {
    init?(_ row: WireObject) {
        guard let siteName = row.string("sitename") else { return nil }
        self.init(
            siteName: siteName,
            // Frappe's own default when the setting is empty.
            timeZone: TimeZone(identifier: row.string("system_timezone") ?? "Asia/Kolkata") ?? .gmt,
            ravenVersion: row.string("raven_version"),
            frappeVersion: row.string("frappe_version"),
            clientID: row.string("client_id")
        )
    }
}

extension User {
    init?(_ row: WireObject) {
        guard let id = row.string("name") else { return nil }
        self.init(
            id: id, fullName: row.string("full_name") ?? id, imagePath: row.string("user_image"),
            isBot: row.string("type") == "Bot", isEnabled: row.flag("enabled") ?? true
        )
    }
}

extension Channel {
    init?(_ row: WireObject) {
        guard let id = row.string("name"), row.flag("is_archived") != true else { return nil }
        self.init(
            id: id, name: row.string("channel_name") ?? id,
            // An unknown kind is treated as the most restricted one.
            kind: row.string("type").flatMap(Kind.init) ?? .private,
            workspace: row.string("workspace"), about: row.string("channel_description"),
            isDirectMessage: row.flag("is_direct_message") ?? false, peerID: row.string("peer_user_id"),
            isMember: row.string("member_id") != nil, isMuted: row.flag("muted") ?? false,
            lastMessageAt: row.string("last_message_timestamp"),
            lastMessagePreview: row.object("last_message_details").flatMap(Message.preview),
            lastMessageSenderID: row.object("last_message_details").flatMap(Message.author),
            pinnedMessageIDs: Self.pinnedMessageIDs(row.string("pinned_messages_string")),
            isAdmin: row.flag("is_admin") ?? false, createdBy: row.string("owner")
        )
    }

    /// One id on each line. A repeated one would be two rows with one identity.
    static func pinnedMessageIDs(_ text: String?) -> [String] {
        var seen: Set<String> = []
        return (text ?? "").split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

extension Reaction {
    /// Reads {key: {users, reaction, is_custom}}, as an object or as JSON text.
    static func list(_ value: Any?) -> [Reaction] {
        guard let reactions = WireObject(value) else { return [] }
        // ponytail: sorted by key, because JSONSerialization loses the server's order.
        // Read the raw text if chips must stand in the order people added them.
        return reactions.fields.keys.sorted().compactMap { key in
            guard let row = reactions.object(key) else { return nil }
            let users = (row.fields["users"] as? [Any])?.compactMap { $0 as? String } ?? []
            guard !users.isEmpty else { return nil }
            return Reaction(
                value: row.string("reaction") ?? key, key: key, isCustom: row.flag("is_custom") ?? false, userIDs: users)
        }
    }
}

extension Message {
    /// `id` and `channelID` fill in for realtime payloads, which carry them outside the message.
    init?(_ row: WireObject, id: String? = nil, channelID: String? = nil) {
        guard let id = row.string("name") ?? id, let channelID = row.string("channel_id") ?? channelID,
              let createdAt = row.string("creation"), let authorID = Self.author(row)
        else { return nil }
        let content = Self.content(row)
        self.init(
            id: id, channelID: channelID, authorID: authorID, kind: Self.kind(row),
            html: content.html, plainText: content.plain, createdAt: createdAt,
            filePath: row.string("file"), fileSize: row.bytes("file_size").flatMap { $0 > 0 ? $0 : nil },
            batchID: row.string("message_batch_id"), thumbnailPath: row.string("file_thumbnail"),
            // REST pages leave out the image size. The thumbnail has the same shape.
            imageWidth: row.number("image_width") ?? row.number("thumbnail_width"),
            imageHeight: row.number("image_height") ?? row.number("thumbnail_height"),
            reactions: Reaction.list(row.fields["message_reactions"]), quote: Quote(row),
            isEdited: row.flag("is_edited") ?? false, isForwarded: row.flag("is_forwarded") ?? false,
            isThread: row.flag("is_thread") ?? false,
            links: row.fields.keys.contains("links") ? (row.string("links") ?? "") : nil,
            hideLinkPreview: row.flag("hide_link_preview") ?? false, pollID: row.string("poll_id"),
            savedBy: row.names("_liked_by"), payload: MessagePayload(kind: Self.kind(row), json: row.fields["json"])
        )
    }

    static func kind(_ row: WireObject) -> Kind {
        guard let type = row.string("message_type") else { return .text }
        return Kind(rawValue: type) ?? .unknown
    }

    static func author(_ row: WireObject) -> String? {
        let bot = row.flag("is_bot_message") == true ? row.string("bot") : nil
        return bot ?? row.string("owner")
    }

    static func content(_ row: WireObject) -> (html: String, plain: String) {
        let text = row.string("text") ?? ""
        if kind(row) == .system {
            // Plain text on the server, with names already in it. The web app shows it without parsing it too.
            let plain = row.string("text") ?? row.string("content") ?? ""
            return (escaped(plain), plain)
        }
        let plain = row.string("content") ?? (text.isEmpty ? fileName(row) ?? "" : WireError.plain(text))
        return (text, plain)
    }

    /// One line for the sidebar or a quote. A photo without a caption has no text of its own.
    static func preview(_ row: WireObject) -> String? {
        if kind(row) == .poll { return Poll.preview(from: row.string("content")) }
        if let content = row.string("content") { return content }
        switch kind(row) {
        case .image: return "Photo"
        case .file: return fileName(row) ?? "File"
        case .poll: return "Poll"
        case .voice: return "Voice message"
        case .location: return "Location"
        case .contact: return "Contact"
        case .text, .system, .unknown: return nil
        }
    }

    private static func fileName(_ row: WireObject) -> String? {
        guard let name = row.string("file")?.split(separator: "?").first?.split(separator: "/").last else { return nil }
        return name.removingPercentEncoding ?? String(name)
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

extension Message.Quote {
    /// `row` is the reply, not the message it quotes.
    init?(_ row: WireObject) {
        guard let messageID = row.string("linked_message"), let details = row.object("replied_message_details"),
              let authorID = Message.author(details)
        else { return nil }
        self.init(messageID: messageID, authorID: authorID, preview: Message.preview(details) ?? "")
    }
}

extension MessagePage {
    /// Expects the reply of `get_messages`, `get_older_messages` or `get_newer_messages`.
    init?(_ reply: Any?, channelID: String) {
        guard let page = WireObject(reply), page.fields["messages"] is [Any] else { return nil }
        let messages = WireObject.list(page.fields["messages"]).compactMap { Message($0, channelID: channelID) }
        self.init(
            messages: messages.reversed(),
            hasOlder: !messages.isEmpty && (page.flag("has_old_messages") ?? false),
            hasNewer: !messages.isEmpty && (page.flag("has_new_messages") ?? false),
            lastVisit: page.string("last_visit"),
            previews: LinkPreview.map(page.fields["previews"]))
    }
}

extension Workspace {
    /// One the user is in: only those have a member name.
    init?(_ row: WireObject) {
        guard row.string("workspace_member_name") != nil else { return nil }
        self.init(named: row)
    }

    /// One the user can join, by the web app's rule: public, not by invite only, and not joined yet.
    init?(joinable row: WireObject) {
        guard row.string("workspace_member_name") == nil, Self.isOpenToAll(row) else { return nil }
        self.init(named: row)
    }

    private static func isOpenToAll(_ row: WireObject) -> Bool {
        row.string("type") == "Public" && row.flag("can_only_join_via_invite") != true
    }

    init?(named row: WireObject) {
        guard let id = row.string("name") else { return nil }
        self.init(
            id: id, name: row.string("workspace_name") ?? id, logoPath: row.string("logo"), canRejoin: Self.isOpenToAll(row))
    }
}

extension ThreadSummary {
    init?(_ row: WireObject) {
        guard let members = row.object("members"), let replyCount = row.count("message_count") else { return nil }
        let quiet = members.fields.keys.filter {
            guard let member = members.object($0) else { return false }
            return member.flag("muted") == true || member.flag("allow_notifications") == false
        }
        self.init(memberIDs: members.fields.keys.sorted(), replyCount: replyCount, quietIDs: Set(quiet))
    }
}

extension ThreadItem {
    /// A row is the thread's channel joined with its first message: `name` is both ids,
    /// and `channel_id` and `creation` are the message's.
    init?(_ row: WireObject) {
        guard row.flag("is_ai_thread") != true, var root = Message(row) else { return nil }
        root.isThread = true
        self.init(
            id: root.id, root: root, workspace: row.string("workspace"),
            lastReplyAt: row.string("last_message_timestamp"), replyCount: row.count("reply_count") ?? 0,
            isDirectMessage: row.flag("is_dm_thread") ?? false)
    }
}

extension NotificationItem {
    init?(_ row: WireObject) {
        guard let messageID = row.string("message_id"), let channelID = row.string("channel_id"),
              let createdAt = row.string("creation")
        else { return nil }
        let id: String, kind: Kind, senderID: String
        switch row.string("notification_type") {
        case "mention":
            guard let name = row.string("name"), let author = Message.author(row) else { return nil }
            (id, kind, senderID) = ("mention-\(name)", .mention, author)
        case "reaction":
            // One row for all reactions on a message. Both lists are newest first.
            guard let reactor = (row.fields["reactors"] as? [Any])?.first as? String else { return nil }
            let latest = WireObject.list(row.fields["reactions"]).first
            // A custom emoji's value is an image path, which is no text to show.
            let emoji = latest?.flag("is_custom") == true ? "" : latest?.string("reaction") ?? ""
            (id, kind, senderID) = ("reaction-\(messageID)", .reaction(emoji), reactor)
        default:
            return nil
        }
        let html = row.string("text").map { MessageHTML.plainText(MessageHTML.parse($0)) }
        self.init(
            id: id, kind: kind, senderID: senderID, createdAt: createdAt, isRead: row.flag("is_read") ?? false,
            messageID: messageID, channelID: channelID, preview: Message.preview(row) ?? html ?? "")
    }
}

extension SavedItem {
    /// `is_thread` in these rows is about the channel the message is in, not about the message.
    init?(_ row: WireObject) {
        guard var message = Message(row) else { return nil }
        let isInThread = message.isThread
        message.isThread = false
        self.init(message: message, parentChannelID: isInThread ? row.string("parent_channel_id") : nil)
    }
}

extension Poll {
    /// Expects the reply of `raven.api.raven_poll.get_poll`.
    init?(_ row: WireObject) {
        guard let poll = row.object("poll"), let id = poll.string("name") else { return nil }
        let isAnonymous = poll.flag("is_anonymous") ?? false
        let isMultiChoice = poll.flag("is_multi_choice") ?? false
        let options = WireObject.list(poll.fields["options"])
            .enumerated()
            .compactMap { offset, item -> PollOption? in
                guard let optionID = item.string("name") else { return nil }
                return PollOption(
                    id: optionID,
                    text: item.string("option") ?? "",
                    votes: max(0, item.count("votes") ?? 0),
                    index: item.count("idx") ?? (offset + 1)
                )
            }
            .sorted { ($0.index, $0.id) < ($1.index, $1.id) }
        guard !options.isEmpty else { return nil }
        let myVoteIDs = Set(WireObject.list(row.fields["current_user_votes"]).compactMap { $0.string("option") })
        var votesByOption: [String: [String]] = [:]
        if !isAnonymous, let votes = row.object("votes") {
            for (optionID, raw) in votes.fields {
                let voters = (raw as? [Any])?.compactMap { $0 as? String }.filter { !$0.isEmpty } ?? []
                if !voters.isEmpty { votesByOption[optionID] = voters }
            }
        }
        let maxChoices = poll.count("max_choices").flatMap { $0 > 0 ? $0 : nil }
        self.init(
            id: id,
            ownerID: poll.string("owner") ?? "",
            question: poll.string("question") ?? "",
            isAnonymous: isAnonymous,
            isMultiChoice: isMultiChoice,
            maxChoices: maxChoices,
            isClosed: poll.flag("is_disabled") ?? false,
            endDate: poll.string("end_date"),
            totalVotes: max(0, poll.count("total_votes") ?? 0),
            options: options,
            myVoteIDs: myVoteIDs,
            votesByOption: votesByOption
        )
    }
}
