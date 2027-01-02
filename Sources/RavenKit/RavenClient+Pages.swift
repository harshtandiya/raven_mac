import Foundation

extension Channel {
    /// The name Raven gives a channel for what was typed: lower case, with hyphens for spaces. Empty for only spaces.
    public static func serverName(_ typed: String) -> String {
        typed.split(whereSeparator: \.isWhitespace).joined(separator: "-").lowercased()
    }

    /// Whether a name in the server's form may be used. It becomes part of the channel's id and web address, and the
    /// server does not check it. Combining marks are in, or Hindi and many others could not be written.
    public static func isAllowedName(_ name: String) -> Bool {
        name.unicodeScalars.count <= 50
            && name.wholeMatch(of: /[\p{L}\p{M}\p{Nd}_\-]+/.matchingSemantics(.unicodeScalar)) != nil
    }
}

/// The calls behind workspaces, threads, notifications, saved messages and presence.
extension RavenClient {
    /// The workspaces the user is in, in the user's own order, and apart from them those the user can join.
    public func workspaces() async throws -> (joined: [Workspace], joinable: [Workspace]) {
        let list = try rows(await http.get("raven.api.workspaces.get_list"))
        return (list.compactMap { Workspace($0) }, list.compactMap { Workspace(joinable: $0) })
    }

    public func joinWorkspace(_ id: String) async throws {
        try await http.post("raven.api.workspaces.join_workspace", ["workspace": id])
    }

    /// Takes my channels in it with it. Refused for its last admin.
    public func leaveWorkspace(_ id: String) async throws {
        try await http.post("raven.api.workspaces.leave_workspace", ["workspace": id])
    }

    /// Only Raven admins and system managers may.
    public func canCreateWorkspace() async throws -> Bool {
        // `docname` has to be there, also empty.
        let reply = try await http.get(
            "frappe.client.has_permission", [("doctype", "Raven Workspace"), ("docname", ""), ("perm_type", "create")])
        return try decoded(reply) { $0.flag("has_permission") }
    }

    /// A new workspace, with me as its admin. Its name is its id. `kind` is public or private.
    public func createWorkspace(_ name: String, kind: Channel.Kind, about: String) async throws -> Workspace {
        let reply = try await http.post("frappe.client.insert", ["doc": [
            "doctype": "Raven Workspace", "workspace_name": name, "type": kind.rawValue, "description": about,
        ]])
        return try decoded(reply) { Workspace(named: $0) }
    }

    /// The web app calls these Favorites. They live on the user's own `Raven User`.
    public func pinnedChannelIDs() async throws -> Set<String> {
        try pins(await http.get("raven.api.raven_users.get_current_raven_user"))
    }

    /// Pins the channel, or unpins it when it is pinned: the server only toggles. Returns the pinned channels after it.
    public func togglePinnedChannel(_ channelID: String) async throws -> Set<String> {
        try pins(await http.post("raven.api.raven_channel.toggle_pinned_channel", ["channel_id": channelID]))
    }

    /// Both calls answer with the user's own `Raven User`.
    private func pins(_ reply: Any?) throws -> Set<String> {
        Self.pinnedIDs(in: try decoded(reply) { $0 })
    }

    static func pinnedIDs(in user: WireObject) -> Set<String> {
        Set(WireObject.list(user.fields["pinned_channels"]).compactMap { $0.string("channel_id") })
    }

    /// Sorted by id. An open channel has everybody in its workspace.
    public func memberIDs(of channelID: String) async throws -> [String] {
        let reply = try await http.get("raven.api.raven_channel_member.get_channel_members", [("channel_id", channelID)])
        return try decoded(reply) { $0.fields.keys.sorted() }
    }

    public func threadSummary(_ id: String) async throws -> ThreadSummary {
        try decoded(await http.get("raven.api.threads.get_thread_details", [("thread_id", id)]), ThreadSummary.init)
    }

    /// Latest reply first. AI threads are left out. `.other` has no unread threads: only members can be behind.
    public func threads(
        _ scope: ThreadScope, search: String, unreadOnly: Bool, offset: Int, limit: Int
    ) async throws -> [ThreadItem] {
        guard !(scope == .other && unreadOnly) else { return [] }
        var parameters = [
            ("is_ai_thread", "0"), ("fetch_members", "false"), ("start_after", String(offset)), ("limit", String(limit)),
        ]
        if !search.isEmpty { parameters.append(("content", search)) }
        if unreadOnly { parameters.append(("only_show_unread", "true")) }
        let method = scope == .mine ? "get_all_threads" : "get_other_threads"
        return try rows(await http.get("raven.api.threads.\(method)", parameters)).compactMap(ThreadItem.init)
    }

    /// Thread id to unread count, for threads the user is in. Threads with nothing unread are absent.
    public func unreadThreads() async throws -> [String: Int] {
        unreadByID(try rows(await http.get("raven.api.threads.get_unread_threads")))
    }

    /// Returns the thread's id, which is `messageID`.
    public func createThread(on messageID: String) async throws -> String {
        let reply = try await http.post("raven.api.threads.create_thread", ["message_id": messageID])
        return try decoded(reply) { $0.string("thread_id") }
    }

    /// Joins a thread or a public channel. Being a member already is fine.
    public func join(_ channelID: String) async throws {
        let me = try await currentUser().id
        do {
            try await http.post("frappe.client.insert", [
                "doc": ["doctype": "Raven Channel Member", "channel_id": channelID, "user_id": me],
            ])
        } catch RavenError.server(409, _) {
            // DuplicateEntryError.
        }
    }

    /// A new channel in a workspace, with me as its admin. The server refuses a name the workspace has already.
    public func createChannel(_ name: String, kind: Channel.Kind, about: String, in workspace: String) async throws -> Channel {
        let reply = try await http.post("frappe.client.insert", ["doc": [
            "doctype": "Raven Channel", "channel_name": Channel.serverName(name), "type": kind.rawValue,
            "workspace": workspace, "channel_description": about,
        ]])
        var channel = try decoded(reply, Channel.init)
        // The document does not say it, and the server has just made me a member.
        channel.isMember = true
        channel.isAdmin = true
        return channel
    }

    /// For me only. The server refuses a channel I am not in.
    public func setMuted(_ muted: Bool, channelID: String) async throws {
        try await http.post("raven.api.raven_channel_member.set_channel_muted", ["channel_id": channelID, "muted": muted])
    }

    public func leave(_ channelID: String) async throws {
        try await http.post("raven.api.raven_channel.leave_channel", ["channel_id": channelID])
    }

    /// The id of the DM with this user, made first if there is none. One's own id gives the notes-to-self DM.
    public func openDirectMessage(with userID: String) async throws -> String {
        let reply = try await http.post("raven.api.raven_channel.create_direct_message_channel", ["user_id": userID])
        guard let id = reply as? String, !id.isEmpty else { throw RavenError.badResponse }
        return id
    }

    /// Mentions and reactions, newest first. The server caps `limit` at 100.
    public func notifications(
        _ filter: NotificationFilter = .all, unreadOnly: Bool = false, offset: Int, limit: Int
    ) async throws -> [NotificationItem] {
        var parameters = [("start", String(offset)), ("limit", String(limit))]
        if filter != .all { parameters.append(("notification_type", filter.rawValue)) }
        if unreadOnly { parameters.append(("unread_only", "1")) }
        let rows = try rows(await http.get("raven.api.notifications.get_notifications", parameters))
        var items = rows.compactMap(NotificationItem.init)
        // The list says which rows are in a thread, but not where the thread hangs.
        let parents = await channelIDs(ofMessages: Set(rows.filter { $0.flag("is_thread") == true }.compactMap { $0.string("channel_id") }))
        for index in items.indices { items[index].parentChannelID = parents[items[index].channelID] }
        return items
    }

    public func markAllNotificationsRead() async throws {
        try await http.post("raven.api.notifications.mark_all_notifications_read", [:])
    }

    /// Newest first. `message.isThread` is always false here, because the list does not say.
    public func savedMessages(offset: Int, limit: Int) async throws -> [SavedItem] {
        // Without a limit the server returns everything, oldest first.
        let parameters = [("start", String(offset)), ("limit", String(max(1, limit)))]
        return try rows(await http.get("raven.api.raven_message.get_saved_messages", parameters)).compactMap(SavedItem.init)
    }

    public func activeUserIDs() async throws -> Set<String> {
        guard let ids = try await http.get("raven.api.user_availability.get_active_users") as? [Any] else {
            throw RavenError.badResponse
        }
        return Set(ids.compactMap { $0 as? String })
    }

    /// The server forgets an active user after 15 minutes, so say it again while the app is in use.
    public func reportActive(_ isActive: Bool) async throws {
        try await http.post("raven.api.user_availability.refresh_user_active_state", ["deactivate": !isActive])
    }

    /// Message id to the channel it is in. A message that cannot be read is left out.
    private func channelIDs(ofMessages ids: Set<String>) async -> [String: String] {
        await withTaskGroup(of: (String, String)?.self) { group in
            for id in ids {
                group.addTask {
                    let reply = try? await http.get("raven.api.raven_message.get_message_batch", [("message_id", id)])
                    let row = WireObject.list(reply).first { $0.string("name") == id }
                    return row?.string("channel_id").map { (id, $0) }
                }
            }
            return await group.reduce(into: [:]) { if let pair = $1 { $0[pair.0] = pair.1 } }
        }
    }
}
