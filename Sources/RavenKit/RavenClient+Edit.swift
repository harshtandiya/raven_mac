import Foundation

extension RavenClient {
    /// Updates a message's HTML via `PUT /api/resource/Raven Message/<name>`.
    /// Returns the updated message doc from `data` (with `is_edited: 1` when text changed).
    public func edit(_ messageID: String, channelID: String, html: String) async throws -> Message {
        let reply = try await http.putResource("Raven Message", name: messageID, body: ["text": html])
        return try decoded(reply) { Message($0, id: messageID, channelID: channelID) }
    }

    /// Reads one message doc directly (used to verify whether a lost edit answer actually landed on the server).
    public func message(_ messageID: String, channelID: String) async throws -> Message {
        let reply = try await http.getResource("Raven Message", name: messageID)
        return try decoded(reply) { Message($0, id: messageID, channelID: channelID) }
    }

    /// Deletes messages via `POST raven.api.raven_message.delete_messages`.
    public func deleteMessages(_ messageIDs: [String]) async throws {
        guard !messageIDs.isEmpty else { return }
        try await http.post("raven.api.raven_message.delete_messages", ["message_ids": messageIDs])
    }
}

extension Message {
    /// Whether this message can be edited inline here, on the web, or not at all.
    public var editInspection: MessageHTML.EditInspection {
        switch kind {
        case .poll, .location, .contact, .system, .unknown:
            .unavailable
        case .text, .image, .file, .voice:
            html.isEmpty ? .unavailable : MessageHTML.inspectForEdit(html)
        }
    }

    public var editableDraft: MessageHTML.EditableDraft? {
        if case .editable(let draft) = editInspection { return draft }
        return nil
    }
}
