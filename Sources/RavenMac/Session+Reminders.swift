import Foundation
import Observation
import RavenKit

/// The parts of Later.
enum LaterPart: Hashable { case saved, reminders, scheduled }

/// Reminders, scheduled messages and their sheet. See also `Session+Scheduled.swift`.
@Observable
final class LaterState {
    var part = LaterPart.saved
    var reminders: [Reminder] = []
    var scheduled: [ScheduledMessage] = []
    var remindersLoaded = false
    var scheduledLoaded = false
    var remindersError: String?
    var scheduledError: String?
    /// The sheet that asks for a time. See `TimeSheet.swift`.
    var timeForm: TimeForm?
    /// Delete was chosen for it, and the window asks whether to.
    var scheduledToDelete: ScheduledMessage?
    /// Conversations whose draft is on its way into the schedule, or out of it. Their Send waits.
    var busyConversations: Set<String> = []
    var nextWorkingDay: String?
    var isCompletedOpen = false
    /// The fired reminders of the last load. Nil before the first: what fired earlier is not news.
    @ObservationIgnored var knownFired: Set<String>?
    @ObservationIgnored var reminderRequest = 0
    @ObservationIgnored var scheduledRequest = 0
}

extension Session {
    /// Also after a reconnect.
    func loadLater() {
        Task { await loadReminders() }
        Task { await loadScheduled() }
        Task {
            let day = try? await client.nextWorkingDay()
            if let day, !isStopped { laterState.nextWorkingDay = day }
        }
    }

    func reloadRemindersSoon() { later("reminders", after: .milliseconds(300)) { Task { await self.loadReminders() } } }
    func reloadScheduledSoon() { later("scheduled", after: .milliseconds(300)) { Task { await self.loadScheduled() } } }

    /// The rows of the part of Later on screen, for ⌃Tab.
    var laterRowIDs: [String] {
        switch laterState.part {
        case .saved: return savedList.items.map(\.id)
        case .reminders:
            let sections = Self.reminderSections(laterState.reminders)
            return (sections.open + (laterState.isCompletedOpen ? sections.completed : [])).map(\.id)
        case .scheduled: return laterState.scheduled.map(\.id)
        }
    }

    func openLaterRow(_ id: String, focus: Bool = true) {
        switch laterState.part {
        case .saved: savedList.items.first { $0.id == id }.map { open($0, focus: focus) }
        case .reminders: laterState.reminders.first { $0.id == id }.map { open($0, focus: focus) }
        case .scheduled: laterState.scheduled.first { $0.id == id }.map { open($0, focus: focus) }
        }
    }

    /// Later, at one of its parts.
    func showLater(_ part: LaterPart) {
        laterState.part = part
        openedRow = nil
        show(.saved, focus: false)
    }

    func date(ofServerTime raw: String) -> Date? { ServerDate.parse(raw, in: site.timeZone) }

    /// Fired and not done: the badge.
    var dueReminderCount: Int { laterState.reminders.count { $0.isFired && !$0.isRead } }

    /// The fired ones first, the latest on top, then those to come by their time. And the done ones, newest first.
    static func reminderSections(_ reminders: [Reminder]) -> (open: [Reminder], completed: [Reminder]) {
        let fired = reminders.filter { $0.isFired && !$0.isRead }.sorted { $0.remindAt > $1.remindAt }
        let upcoming = reminders.filter { !$0.isFired }.sorted { $0.remindAt < $1.remindAt }
        let completed = reminders.filter { $0.isFired && $0.isRead }.sorted { $0.remindAt > $1.remindAt }
        return (fired + upcoming, completed)
    }

    func loadReminders() async {
        laterState.reminderRequest += 1
        let request = laterState.reminderRequest
        do {
            let found = try await client.reminders()
            guard !isStopped, request == laterState.reminderRequest else { return }
            let fired = found.filter(\.isFired)
            // The time with it: a snoozed one fires again.
            let key = { (reminder: Reminder) in "reminder \(reminder.id) \(reminder.remindAt)" }
            if let known = laterState.knownFired {
                for reminder in fired where !reminder.isRead && !known.contains(key(reminder)) {
                    notifier.postReminder(
                        id: key(reminder), channelID: reminder.channelID, messageID: reminder.messageID,
                        body: reminder.note.isEmpty ? reminder.preview : reminder.note)
                }
            }
            laterState.knownFired = Set(fired.map(key))
            laterState.reminders = found
            laterState.remindersLoaded = true
            laterState.remindersError = nil
        } catch {
            guard !isStopped, request == laterState.reminderRequest else { return }
            laterState.remindersError = error.userText
        }
    }

    /// The menu's presets.
    func remind(_ message: Message, _ preset: ReminderPreset) {
        let date = preset.date()
        changeReminders("Couldn't set the reminder.") {
            try await self.client.createReminder(on: message.id, at: ServerTime.wire(date, in: self.site.timeZone))
        } then: {
            self.show(notice: "Reminder set for \(laterText(date)).")
        }
    }

    func snooze(_ reminder: Reminder, _ preset: ReminderPreset) {
        let date = preset.date()
        changeReminders("Couldn't snooze the reminder.") {
            try await self.client.snoozeReminder(reminder.id, to: ServerTime.wire(date, in: self.site.timeZone))
        } then: {
            self.show(notice: "Reminder set for \(laterText(date)).")
        }
    }

    func deleteReminder(_ reminder: Reminder) {
        laterState.reminders.removeAll { $0.id == reminder.id }
        changeReminders("Couldn't delete the reminder.") { try await self.client.deleteReminder(reminder.id) }
    }

    /// The server takes the message, so all its fired reminders are done.
    func completeReminders(on messageID: String) {
        guard laterState.reminders.contains(where: { $0.messageID == messageID && $0.isFired && !$0.isRead }) else { return }
        for index in laterState.reminders.indices where laterState.reminders[index].messageID == messageID && laterState.reminders[index].isFired {
            laterState.reminders[index].isRead = true
        }
        changeReminders("Couldn't mark the reminder as done.") { try await self.client.markReminderRead(on: messageID) }
    }

    /// Then the list as the server has it, after a refusal too.
    private func changeReminders(
        _ failure: String, _ request: @escaping () async throws -> Void, then: @escaping () -> Void = {}
    ) {
        Task {
            do {
                try await request()
                if !isStopped { then() }
            } catch {
                if !isStopped { show(notice: "\(failure) \(error.userText)") }
            }
            await loadReminders()
        }
    }

    func open(_ reminder: Reminder, focus: Bool = true) {
        openConversation(reminder.channelID, parent: nil, at: reminder.messageID, focus: focus)
        openedRow = reminder.id
        completeReminders(on: reminder.messageID)
    }

    /// A click on its notification. It may be for one the list does not have yet.
    func openReminder(channelID: String, messageID: String) {
        openConversation(channelID, parent: nil, at: messageID, focus: true)
        completeReminders(on: messageID)
    }
}
