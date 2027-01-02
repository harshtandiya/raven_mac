import Foundation

/// Somebody in a channel.
public struct ChannelMember: Identifiable, Sendable, Hashable {
    public var id: String { userID }
    public var userID: String
    public var isAdmin: Bool
    /// The id of the membership document. Nil in an open channel for somebody who never joined.
    public var memberID: String?

    public init(userID: String, isAdmin: Bool = false, memberID: String? = nil) {
        self.userID = userID
        self.isAdmin = isAdmin
        self.memberID = memberID
    }
}

/// The calls behind Channel Details.
extension RavenClient {
    /// In no order. An open channel has everybody in its workspace.
    public func members(of channelID: String) async throws -> [ChannelMember] {
        let reply = try await http.get("raven.api.raven_channel_member.get_channel_members", [("channel_id", channelID)])
        return try decoded(reply) { object in
            object.fields.map { userID, value in
                let row = WireObject(value)
                return ChannelMember(
                    userID: userID, isAdmin: row?.flag("is_admin") ?? false, memberID: row?.string("channel_member_name"))
            }
        }
    }

    public func workspaceMemberIDs(_ workspace: String) async throws -> [String] {
        try rows(await http.get("raven.api.workspaces.fetch_workspace_members", [("workspace", workspace)]))
            .compactMap { $0.string("user") }
    }

    public func addChannelMembers(_ userIDs: [String], to channelID: String) async throws {
        try await http.post(
            "raven.api.raven_channel_member.add_channel_members", ["channel_id": channelID, "members": userIDs])
    }

    public func removeChannelMember(_ userID: String, from channelID: String) async throws {
        try await http.post(
            "raven.api.raven_channel_member.remove_channel_member", ["user_id": userID, "channel_id": channelID])
    }

    public func setChannelAdmin(_ isAdmin: Bool, memberID: String) async throws {
        try await setValue("Raven Channel Member", memberID, ["is_admin": isAdmin ? 1 : 0])
    }

    /// The server's own answer to whether I may change the channel: its admins may, and Raven admins who are in it.
    public func canManageChannel(_ channelID: String) async throws -> Bool {
        let reply = try await http.get(
            "frappe.client.has_permission", [("doctype", "Raven Channel"), ("docname", channelID), ("perm_type", "write")])
        return try decoded(reply) { $0.flag("has_permission") }
    }

    /// `name` in the server's form, see `Channel.serverName`. The channel's id stays.
    public func renameChannel(_ channelID: String, to name: String) async throws {
        try await setValue("Raven Channel", channelID, ["channel_name": name])
    }

    public func setChannelDescription(_ channelID: String, _ text: String) async throws {
        try await setValue("Raven Channel", channelID, ["channel_description": text])
    }

    public func setChannelKind(_ channelID: String, _ kind: Channel.Kind) async throws {
        try await setValue("Raven Channel", channelID, ["type": kind.rawValue])
    }

    public func archiveChannel(_ channelID: String) async throws {
        try await setValue("Raven Channel", channelID, ["is_archived": 1])
    }

    /// With all its messages, for everyone.
    public func deleteChannel(_ channelID: String) async throws {
        try await http.post("frappe.client.delete", ["doctype": "Raven Channel", "name": channelID])
    }

    /// The first messages of a channel's threads, newest first. `last` is the last row of the page before. The server
    /// says neither replies nor faces: `threadSummary` does.
    public func channelThreads(_ channelID: String, after last: ThreadItem? = nil, limit: Int = 30) async throws -> [ThreadItem] {
        var parameters = [("channel_id", channelID), ("limit", String(limit))]
        // Both or neither: by the date alone, rows that share one would be skipped.
        if let last { parameters += [("cursor_creation", last.root.createdAt), ("cursor_id", last.id)] }
        return try rows(await http.get("raven.api.threads.get_channel_threads", parameters)).compactMap { row in
            guard let id = row.string("name"), let createdAt = row.string("creation"), let author = row.string("author")
            else { return nil }
            let root = Message(
                id: id, channelID: channelID, authorID: author, plainText: row.string("content") ?? "",
                createdAt: createdAt, isThread: true)
            return ThreadItem(id: id, root: root)
        }
    }

    private func setValue(_ doctype: String, _ name: String, _ values: [String: Any]) async throws {
        try await http.post("frappe.client.set_value", ["doctype": doctype, "name": name, "fieldname": values])
    }
}
