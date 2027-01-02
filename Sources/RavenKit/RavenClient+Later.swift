import Foundation

/// A reminder about a message. It belongs to me alone.
public struct Reminder: Identifiable, Sendable, Hashable {
    public var id: String
    public var messageID: String
    /// A conversation or a thread.
    public var channelID: String
    /// Raw server time, in the site's time zone.
    public var remindAt: String
    public var note: String
    public var isFired: Bool
    public var isRead: Bool
    /// Empty when the message is gone.
    public var authorID: String
    public var preview: String

    public init(
        id: String, messageID: String, channelID: String, remindAt: String, note: String = "", isFired: Bool = false,
        isRead: Bool = false, authorID: String = "", preview: String = ""
    ) {
        (self.id, self.messageID, self.channelID, self.remindAt) = (id, messageID, channelID, remindAt)
        (self.note, self.isFired, self.isRead, self.authorID, self.preview) = (note, isFired, isRead, authorID, preview)
    }
}

/// A message the site sends later. One that was sent is not listed.
public struct ScheduledMessage: Identifiable, Sendable, Hashable {
    public var id: String
    public var channelID: String
    /// Untrusted, as a message's.
    public var html: String
    /// Raw server time, in the site's time zone.
    public var scheduledAt: String
    /// Why it could not be sent. Nil while it waits.
    public var failure: String?
    public var isSilent: Bool
    public var fileNames: [String]
    public var replyID: String?
    /// The message replied to. Nil when it is gone, or I may not see it.
    public var reply: Message?
    /// Set when `channelID` is a thread.
    public var parentChannelID: String?

    public init(
        id: String, channelID: String, html: String, scheduledAt: String, failure: String? = nil, isSilent: Bool = false,
        fileNames: [String] = [], replyID: String? = nil, reply: Message? = nil, parentChannelID: String? = nil
    ) {
        (self.id, self.channelID, self.html, self.scheduledAt, self.failure) = (id, channelID, html, scheduledAt, failure)
        (self.isSilent, self.fileNames, self.replyID, self.reply, self.parentChannelID) = (isSilent, fileNames, replyID, reply, parentChannelID)
    }

    /// The words, or what it holds without any.
    public var preview: String {
        // A picture without words would show its address.
        let words = html.replacingOccurrences(of: "<img[^>]*>", with: "", options: .regularExpression)
        let text = MessageHTML.plainText(MessageHTML.parse(words)).split(whereSeparator: \.isNewline).joined(separator: " ")
        if !text.isEmpty { return text }
        if fileNames.count > 1 { return "\(fileNames.count) files" }
        return fileNames.first ?? (html.contains("<img") ? "GIF" : "Message")
    }
}

extension Reminder {
    init?(_ row: WireObject) {
        guard let id = row.string("name"), let messageID = row.string("message"), let channelID = row.string("channel_id"),
              let remindAt = row.string("remind_at")
        else { return nil }
        // The message's fields come with a prefix. A deleted one leaves them empty.
        var fields: [String: Any] = [:]
        for (key, prefixed) in [
            ("message_type", "message_type"), ("content", "message_content"), ("text", "message_text"), ("file", "message_file"),
            ("owner", "message_owner"), ("is_bot_message", "message_is_bot"), ("bot", "message_bot"),
        ] { fields[key] = row.fields[prefixed] }
        let message = WireObject(fields)
        self.init(
            id: id, messageID: messageID, channelID: channelID, remindAt: remindAt, note: row.string("description") ?? "",
            isFired: row.flag("notified") ?? false, isRead: row.flag("is_read") ?? false,
            authorID: message.flatMap { Message.author($0) } ?? "",
            preview: message.map { Message.preview($0) ?? Message.content($0).plain } ?? "")
    }
}

extension ScheduledMessage {
    init?(_ row: WireObject) {
        guard let id = row.string("name"), let channelID = row.string("channel_id"), let at = row.string("scheduled_time")
        else { return nil }
        self.init(
            id: id, channelID: channelID, html: row.string("text") ?? "", scheduledAt: at,
            failure: row.string("status") == "Failed" ? row.string("error") ?? "It couldn't be sent." : nil,
            isSilent: row.flag("send_silently") ?? false,
            fileNames: WireObject.list(row.fields["files"]).compactMap { file in
                file.string("file_url")?.split(separator: "?").first?.split(separator: "/").last.map {
                    String($0).removingPercentEncoding ?? String($0)
                }
            },
            replyID: row.string("linked_message"), reply: row.object("reply_preview").flatMap { Message($0) },
            parentChannelID: row.string("thread_parent_channel"))
    }
}

/// A file that is on the site already, for a scheduled message.
public struct ScheduledFile: Sendable, Equatable {
    public var fileURL: String
    public var fileSize: Int64
    public var width: Int?
    public var height: Int?

    public init(fileURL: String, fileSize: Int64, width: Int? = nil, height: Int? = nil) {
        (self.fileURL, self.fileSize, self.width, self.height) = (fileURL, fileSize, width, height)
    }
}

/// Reminders and scheduled messages. Times are the site's wall clock, to the second.
extension RavenClient {
    public func reminders() async throws -> [Reminder] {
        try rows(await http.get("raven.api.reminders.get_reminders")).compactMap { Reminder($0) }
    }

    public func createReminder(on messageID: String, at: String, note: String = "") async throws {
        try await http.post(
            "raven.api.reminders.create_reminder", ["message_id": messageID, "remind_at": at, "description": note])
    }

    /// A new time, also for one that has fired.
    public func snoozeReminder(_ id: String, to at: String) async throws {
        try await http.post("raven.api.reminders.snooze_reminder", ["reminder": id, "remind_at": at])
    }

    /// Only before it fires.
    public func updateReminder(_ id: String, at: String, note: String) async throws {
        try await http.post(
            "raven.api.reminders.update_reminder", ["reminder": id, "remind_at": at, "description": note])
    }

    public func deleteReminder(_ id: String) async throws {
        try await http.post("raven.api.reminders.delete_reminder", ["reminder": id])
    }

    /// Every fired reminder on the message.
    public func markReminderRead(on messageID: String) async throws {
        try await http.post("raven.api.reminders.mark_reminder_read", ["message_id": messageID])
    }

    /// The waiting and the failed ones, the next first.
    public func scheduledMessages() async throws -> [ScheduledMessage] {
        try rows(await http.get("raven.api.scheduled_message.get_scheduled_messages")).compactMap { ScheduledMessage($0) }
    }

    /// `html` as for `send`.
    public func schedule(
        html: String, files: [ScheduledFile] = [], to channelID: String, at: String, replyingTo messageID: String? = nil,
        silently: Bool = false
    ) async throws {
        var body: [String: Any] = ["channel_id": channelID, "scheduled_time": at, "text": html, "send_silently": silently]
        body["files"] = files.map { file in
            var row: [String: Any] = ["file_url": file.fileURL, "file_size": file.fileSize]
            row["width"] = file.width
            row["height"] = file.height
            return row
        }
        if let messageID { body["linked_message"] = messageID }
        try await http.post("raven.api.scheduled_message.create_scheduled_message", body)
    }

    public func sendScheduledNow(_ id: String) async throws {
        try await http.post("raven.api.scheduled_message.send_now", ["name": id])
    }

    /// Also takes a failed one back into the queue.
    public func reschedule(_ id: String, at: String, silently: Bool) async throws {
        try await http.post("frappe.client.set_value", [
            "doctype": "Raven Scheduled Message", "name": id,
            "fieldname": ["scheduled_time": at, "status": "Scheduled", "send_silently": silently ? 1 : 0] as [String: Any],
        ])
    }

    public func deleteScheduled(_ id: String) async throws {
        try await http.post("frappe.client.delete", ["doctype": "Raven Scheduled Message", "name": id])
    }

    /// "2027-01-04": the first working day after the site's today.
    public func nextWorkingDay() async throws -> String {
        guard let day = try await http.get("raven.api.scheduled_message.get_next_working_day") as? String else {
            throw RavenError.badResponse
        }
        return day
    }
}
