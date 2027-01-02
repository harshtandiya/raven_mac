#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// Later: the times offered, reminders, and what is said when one fires.
extension SelfTest {
    private static func zoned(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    /// "2027-01-08 23:50" there.
    private static func at(_ text: String, _ calendar: Calendar) -> Date {
        let n = text.split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: n[0], month: n[1], day: n[2], hour: n[3], minute: n[4]))!
    }

    private static func wall(_ date: Date, _ calendar: Calendar) -> String {
        String(ServerTime.wire(date, in: calendar.timeZone).prefix(16))
    }

    static func checkLater() async {
        checkReminderPresets()
        checkZones()
        checkReminderOrder()
        await checkReminderMenus()
        await checkFiring()
        await checkReminderSheet()
        checkSlots()
        await checkScheduling()
        await checkScheduledActions()
        await checkSilentSend()
    }

    private static func checkSilentSend() async {
        let session = syntheticSession(client: FakeSite.client())
        session.seed([message(1)], in: "general")
        FakeSite.answer("get_messages", #"{"messages": [], "has_old_messages": false, "has_new_messages": false}"#)
        func isFailed() -> Bool {
            if case .failed = session.outbox["general"]?.first?.item.state { true } else { false }
        }
        session.drafts["general"] = .init(text: "quietly")
        session.send(in: "general", silently: true)
        await wait("silent: a refused send stays") { isFailed() }
        session.retry(session.outbox["general"]![0].item)
        await wait("silent: the retry is sent") { FakeSite.count("send_message") == 2 && isFailed() }
        check("silent: both tries say so",
              FakeSite.bodies("send_message").allSatisfy { $0.contains(#""send_silently":true"#) })
        session.discard(session.outbox["general"]![0].item)
        session.drafts["general"] = .init(text: "aloud")
        session.send(in: "general")
        await wait("silent: an ordinary send does not") { isFailed() }
        check("silent: nor says so", FakeSite.bodies("send_message").last?.contains("send_silently") == false)
        session.stop()
    }

    private static func checkReminderPresets() {
        let calendar = zoned("Europe/Berlin")
        func offered(_ now: String) -> [String] {
            let now = at(now, calendar)
            return ReminderPreset.offered(at: now, calendar: calendar).map { wall($0.date(from: now, calendar: calendar), calendar) }
        }
        // 2027-01-06 is a Wednesday.
        check("later: late on a Wednesday", offered("2027-01-06 23:50") == [
            "2027-01-07 00:10", "2027-01-07 00:50", "2027-01-07 02:50", "2027-01-07 09:00"])
        check("later: up to the next 5 minutes, and one on them stays", offered("2027-01-06 10:01").prefix(2) == [
            "2027-01-06 10:25", "2027-01-06 11:05"] && offered("2027-01-06 10:00").first == "2027-01-06 10:20")
        check("later: Monday too on a Friday", offered("2027-01-08 23:50").suffix(2) == ["2027-01-09 09:00", "2027-01-11 09:00"])
        check("later: and on a Saturday", offered("2027-01-09 08:00").suffix(2) == ["2027-01-10 09:00", "2027-01-11 09:00"])
        check("later: not on a Sunday, whose tomorrow is Monday",
              offered("2027-01-10 12:00").count == 4 && offered("2027-01-10 12:00").last == "2027-01-11 09:00")
    }

    private static func checkZones() {
        // Germany goes to summer time on 2027-03-28, at 2.
        let berlin = zoned("Europe/Berlin")
        let eve = at("2027-03-27 12:00", berlin)
        let tomorrow = ReminderPreset.tomorrow.date(from: eve, calendar: berlin)
        check("later: tomorrow at 9 across a change of clocks is 9, 20 hours on",
              wall(tomorrow, berlin) == "2027-03-28 09:00" && tomorrow.timeIntervalSince(eve) == 20 * 3600)
        let night = at("2027-03-28 01:30", berlin)
        check("later: 3 hours are 3 hours there too",
              wall(ReminderPreset.threeHours.date(from: night, calendar: berlin), berlin) == "2027-03-28 05:30")
        // The site gets its own wall clock: this Mac in Berlin, the site in Kolkata or New York.
        let nine = at("2027-01-07 09:00", berlin)
        let kolkata = TimeZone(identifier: "Asia/Kolkata")!, newYork = TimeZone(identifier: "America/New_York")!
        check("later: sent in the site's time zone, to the second",
              ServerTime.wire(nine, in: kolkata) == "2027-01-07 13:30:00" && ServerTime.wire(nine, in: newYork) == "2027-01-07 03:00:00")
        check("later: and read back", ServerDate.parse("2027-01-07 13:30:00", in: kolkata) == nine)
        // New York changes on 2027-03-14, two weeks before Germany.
        check("later: the two change their clocks on different days",
              ServerTime.wire(at("2027-03-20 09:00", berlin), in: newYork) == "2027-03-20 04:00:00")
        let kathmandu = zoned("Asia/Kathmandu")
        check("later: the 5 minutes hold in a zone of quarter hours",
              wall(roundedUp(at("2027-01-07 09:01", kathmandu)), kathmandu) == "2027-01-07 09:05")
    }

    private static func reminder(
        _ id: String, _ time: String, fired: Bool = false, read: Bool = false, note: String = ""
    ) -> Reminder {
        Reminder(
            id: id, messageID: "m1", channelID: "general", remindAt: time, note: note, isFired: fired, isRead: read,
            authorID: "u1", preview: "Release notes")
    }

    private static func checkReminderOrder() {
        let sections = Session.reminderSections([
            reminder("later", "2027-01-09 09:00:00"), reminder("old", "2027-01-01 09:00:00", fired: true, read: true),
            reminder("fired", "2027-01-02 09:00:00", fired: true), reminder("soon", "2027-01-03 09:00:00"),
            reminder("done", "2027-01-02 10:00:00", fired: true, read: true),
            reminder("fired2", "2027-01-02 11:00:00", fired: true),
        ])
        check("reminders: fired first, then the next ones", sections.open.map(\.id) == ["fired2", "fired", "soon", "later"])
        check("reminders: done ones apart, newest first", sections.completed.map(\.id) == ["done", "old"])
    }

    private static func checkReminderMenus() async {
        let session = syntheticSession(client: FakeSite.client())
        let (right, more) = menu(message(1, by: "u1"), in: "general", session)
        let wanted = ReminderPreset.offered().map(\.title) + ["", "Choose Date and Time…"]
        for (name, found) in [("right click", right), ("More", more.items)] {
            let sub = found.first { $0.title == "Remind Me" }?.submenu
            sub?.delegate?.menuNeedsUpdate?(sub!)
            check("reminders: the presets under Remind Me, in \(name)",
                  sub?.items.map { $0.isSeparatorItem ? "" : $0.title } == wanted)
        }
        var system = message(2, by: "u1")
        system.kind = .system
        check("reminders: none for a system message", !menu(system, in: "general", session).right.contains { $0.title == "Remind Me" })
        session.perform(.remind, on: message(1, by: "u1"))
        check("reminders: Choose opens the sheet, an hour on",
              session.laterState.timeForm?.title == "Remind Me" && session.laterState.timeForm?.canConfirm == true)
        session.stop()
    }

    private static func row(_ id: String, _ time: String, fired: Int, read: Int = 0) -> String {
        """
        {"name": "\(id)", "message": "m\(id)", "channel_id": "general", "remind_at": "\(time)", "notified": \(fired), \
        "is_read": \(read), "description": null, "message_type": "Text", "message_content": "Words of \(id)", "message_owner": "u1"}
        """
    }

    private static func checkFiring() async {
        let session = syntheticSession(client: FakeSite.client())
        let notifier = session.notifier
        func answer(_ rows: [String]) { FakeSite.answer("get_reminders", "[\(rows.joined(separator: ","))]") }
        answer([row("1", "2027-01-01 09:00:00", fired: 1), row("2", "2027-01-05 09:00:00", fired: 0)])
        await session.loadReminders()
        check("reminders: one that had fired before is not news", notifier.postedIDs.isEmpty && session.dueReminderCount == 1)
        check("reminders: read from the list", session.laterState.reminders.first?.preview == "Words of 1"
            && session.laterState.reminders.first?.authorID == "u1")
        answer([row("1", "2027-01-01 09:00:00", fired: 1), row("2", "2027-01-05 09:00:00", fired: 1)])
        session.handle(.remindersUpdated)
        await wait("reminders: one that fired now is posted") { notifier.postedIDs.count == 1 }
        let content = notifier.lastContentForChecks
        check("reminders: its words, and where a click goes", content?.title == "Reminder" && content?.body == "Words of 2"
            && content?.userInfo["reminderMessageID"] as? String == "m2" && session.dueReminderCount == 2)
        await session.loadReminders()
        check("reminders: once", notifier.postedIDs.count == 1)
        // Snoozed, and fired again.
        answer([row("2", "2027-01-05 09:20:00", fired: 0)])
        await session.loadReminders()
        answer([row("2", "2027-01-05 09:20:00", fired: 1)])
        await session.loadReminders()
        check("reminders: a snoozed one is said again", notifier.postedIDs.count == 2)

        FakeSite.hold("mark_reminder_read")
        session.open(session.laterState.reminders[0])
        check("reminders: opening a fired one completes it", session.dueReminderCount == 0 && session.openedRow == "2")
        await wait(until: { FakeSite.count("mark_reminder_read") == 1 })
        FakeSite.release("mark_reminder_read", nil)
        await wait("reminders: a refusal says so, and the list is the server's again") {
            session.notice?.hasPrefix("Couldn't mark the reminder as done.") == true && session.dueReminderCount == 1
        }
        session.stop()
    }

    private static func checkReminderSheet() async {
        let session = syntheticSession(client: FakeSite.client())
        session.perform(.remind, on: message(1, by: "u1"))
        guard let form = session.laterState.timeForm else { return check("reminders: a sheet", false) }
        form.date = .now - 3600
        await form.confirm(in: session)
        check("reminders: no time in the past is sent",
              !form.canConfirm && form.failure != nil && FakeSite.count("create_reminder") == 0)
        form.date = .now + 86400
        form.note = "  ask Bob  "
        await form.confirm(in: session)
        check("reminders: a refusal keeps the sheet and says why",
              session.laterState.timeForm === form && !form.isSending && form.failure?.isEmpty == false)
        FakeSite.answer("create_reminder", #""r1""#)
        await form.confirm(in: session)
        let sent = FakeSite.bodies("create_reminder").last ?? ""
        check("reminders: what is sent", session.laterState.timeForm == nil && sent.contains(#""message_id":"m1""#)
            && sent.contains(#""description":"ask Bob""#)
            && sent.contains(ServerTime.wire(roundedUp(form.date), in: .gmt)))
        session.stop()
    }

    private static func checkSlots() {
        let calendar = zoned("Europe/Berlin")
        func list(_ now: String, _ next: String?) -> [[String]] {
            ScheduleSection.list(at: at(now, calendar), nextWorkingDay: next, calendar: calendar)
                .map { $0.slots.map { String(wall($0.date, calendar).suffix(11)) } }
        }
        check("send later: what is left of today, and tomorrow", list("2027-01-06 13:00", "2027-01-07") == [
            ["01-06 18:00"], ["01-07 09:00", "01-07 13:00", "01-07 18:00"]])
        check("send later: no Today late at night", list("2027-01-06 23:50", nil).count == 1)
        check("send later: on a Friday the next working day too", list("2027-01-08 10:00", "2027-01-11").map(\.first) == [
            "01-08 13:00", "01-09 09:00", "01-11 09:00"])
        check("send later: a day that is not after tomorrow here adds nothing",
              list("2027-01-10 10:00", "2027-01-11").count == 2 && list("2027-01-10 10:00", "2027-01-10").count == 2)
        check("send later: nonsense from the site adds nothing", list("2027-01-06 10:00", "soon").count == 2)
    }

    private static func scheduledRow(
        _ id: String, status: String = "Scheduled", text: String = "<p>Standup notes</p>", more: String = ""
    ) -> String {
        """
        {"name": "\(id)", "channel_id": "general", "text": "\(text)", "scheduled_time": "2027-01-09 09:00:00", \
        "status": "\(status)", "send_silently": 0\(more)}
        """
    }

    private static func checkScheduling() async {
        let session = syntheticSession(client: FakeSite.client())
        session.seed([message(1)], in: "general")
        let create = "create_scheduled_message"
        check("send later: nothing to send, nothing to schedule", !session.canSchedule(in: "general"))
        session.drafts["general"] = .init(text: "Ship it <now>", replyTo: message(1))
        check("send later: with words it can", session.canSchedule(in: "general") && !session.canSchedule(in: "news"))
        FakeSite.hold(create)
        let date = at("2027-01-09 09:00", zoned("GMT"))
        let sending = Task { try await session.schedule(in: "general", at: date, silently: true) }
        await wait(until: { FakeSite.count(create) == 1 })
        check("send later: Send waits while it is on its way", !session.canSend(in: "general"))
        FakeSite.release(create, nil)
        let failed = await sending.result
        check("send later: a refusal keeps the draft",
              (try? failed.get()) == nil && session.drafts["general"]?.text == "Ship it <now>" && session.canSend(in: "general"))
        let body = FakeSite.bodies(create).first
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        check("send later: what is sent", body?["channel_id"] as? String == "general"
            && body?["scheduled_time"] as? String == "2027-01-09 09:00:00" && body?["linked_message"] as? String == "m1"
            && body?["send_silently"] as? Bool == true && (body?["text"] as? String)?.contains("Ship it &lt;now&gt;") == true)

        FakeSite.answer("get_scheduled_messages", "[\(scheduledRow("s1"))]")
        let again = Task { try await session.schedule(in: "general", at: date) }
        await wait(until: { FakeSite.count(create) == 2 })
        FakeSite.release(create, "{}")
        _ = await again.result
        check("send later: success empties the composer", session.drafts["general"] == nil)
        check("send later: and the line over it knows", session.scheduled(in: "general").map(\.id) == ["s1"])

        session.drafts["general"] = .init(text: "a past one")
        session.schedule(in: "general", slot: .now - 60)
        check("send later: a slot that has passed is not sent",
              session.notice?.hasPrefix("That time has passed") == true && session.drafts["general"] != nil)
        session.stop()
    }

    private static func checkScheduledActions() async {
        let session = syntheticSession(client: FakeSite.client())
        session.seed([message(1)], in: "general")
        FakeSite.answer("get_scheduled_messages", "[" + [
            scheduledRow("s1"),
            scheduledRow("s2", status: "Failed", more: #", "error": "The message you replied to was deleted.""#),
            scheduledRow("s3", more: #", "files": [{"file_url": "/private/files/a%20b.pdf", "file_size": 3}]"#),
            scheduledRow("s4", text: "<p><img src='/x.gif'></p>"),
        ].joined(separator: ",") + "]")
        session.handle(.scheduledUpdated)
        await wait("scheduled: the site's change loads the list") { session.laterState.scheduled.count == 4 }
        let items = session.laterState.scheduled
        check("scheduled: a failure and its reason",
              items.map(\.failure) == [nil, "The message you replied to was deleted.", nil, nil])
        check("scheduled: what a row says", items.map(\.preview) == ["Standup notes", "Standup notes", "Standup notes", "GIF"])
        check("scheduled: text goes back only when nothing would be lost",
              items.map(session.canEditText) == [true, true, false, false])
        session.drafts["general"] = .init(text: "half a sentence")
        check("scheduled: not over what is typed", !session.canEditText(items[0]))
        session.drafts["general"] = nil

        FakeSite.hold("delete")
        session.editText(items[0])
        check("scheduled: Edit Text puts it in the composer, and Send waits",
              session.drafts["general"]?.text == "Standup notes" && !session.canSend(in: "general"))
        await wait(until: { FakeSite.count("delete") == 1 })
        FakeSite.release("delete", nil)
        await wait("scheduled: a refused delete takes the words out again") {
            session.drafts["general"] == nil && session.laterState.busyConversations.isEmpty
        }
        session.editText(items[0])
        await wait(until: { FakeSite.count("delete") == 2 })
        FakeSite.release("delete", "null")
        await wait("scheduled: off the schedule, the words stay") { session.laterState.busyConversations.isEmpty }
        check("scheduled: and can be sent", session.drafts["general"]?.text == "Standup notes")

        session.sendNow(items[1])
        await wait("scheduled: Send Now that fails says so") { session.notice?.hasPrefix("Couldn't send the message.") == true }
        let form = TimeForm(.reschedule(items[1]))
        form.date = at("2027-02-01 09:00", zoned("GMT"))
        session.laterState.timeForm = form
        FakeSite.answer("set_value", "{}")
        await form.confirm(in: session)
        let sent = FakeSite.bodies("set_value").last ?? ""
        check("scheduled: a new time puts a failed one back", session.laterState.timeForm == nil
            && sent.contains(#""status":"Scheduled""#) && sent.contains("2027-02-01 09:00:00"))
        session.stop()
    }

    // MARK: Live

    /// Alice makes, changes and deletes a reminder and a scheduled message, and Bob reads what she sends now.
    static func checkLaterLive(_ aliceLogin: Credentials, _ bobLogin: Credentials, room: String) async {
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier())
        else { return check("later live: both sessions open", false) }
        let client = alice.client, mark = "selftest later \(UUID().uuidString.prefix(8))"
        alice.select(room)
        await wait("later live: the channel loads") { alice.windows[room]?.isLoaded == true }

        func theirs() async -> [Message] { (try? await bob.client.messages(in: room, limit: 30).messages) ?? [] }

        alice.drafts[room] = .init(text: "\(mark) quiet")
        alice.send(in: room, silently: true)
        await wait("later live: a silent send is taken") { alice.outbox[room]?.isEmpty != false }
        let sent = await theirs().first { $0.html.contains("\(mark) quiet") }
        check("later live: and Bob has it", sent != nil)

        if let sent {
            alice.remind(sent, .tomorrow)
            func mine() -> Reminder? { alice.laterState.reminders.first { $0.messageID == sent.id } }
            await wait("later live: the reminder is made") { mine() != nil }
            if let made = mine() {
                let later = ServerTime.wire(roundedUp(.now + 3 * 86_400), in: alice.site.timeZone)
                try? await client.updateReminder(made.id, at: later, note: "\(mark) note")
                await alice.loadReminders()
                check("later live: time and note change, and the time comes back as sent",
                      mine()?.note == "\(mark) note" && mine()?.remindAt.hasPrefix(later) == true)
                alice.snooze(made, .tomorrow)
                await wait("later live: snoozed") { mine().map { !$0.remindAt.hasPrefix(later) } == true }
                alice.deleteReminder(made)
                let isGone = await eventually { (try? await client.reminders())?.contains { $0.id == made.id } == false }
                check("later live: deleted", isGone && alice.notice?.hasPrefix("Couldn't") != true)
            }
        }

        func waiting() -> ScheduledMessage? { alice.laterState.scheduled.first { $0.html.contains("\(mark) scheduled") } }
        alice.drafts[room] = .init(text: "\(mark) scheduled")
        try? await alice.schedule(in: room, at: roundedUp(.now + 86_400), silently: true)
        await wait("later live: scheduled, and the composer is empty") { waiting() != nil && alice.drafts[room] == nil }
        if let item = waiting() {
            let later = ServerTime.wire(roundedUp(.now + 2 * 86_400), in: alice.site.timeZone)
            try? await client.reschedule(item.id, at: later, silently: false)
            await alice.loadScheduled()
            check("later live: a new time", waiting()?.scheduledAt.hasPrefix(later) == true && waiting()?.isSilent == false)
            alice.sendNow(item)
            let arrived = await eventually { await theirs().contains { $0.html.contains("\(mark) scheduled") } }
            check("later live: Send Now reaches Bob", arrived)
            // The sent row stays on the site.
            try? await client.deleteScheduled(item.id)
        }

        alice.drafts[room] = .init(text: "\(mark) dropped")
        try? await alice.schedule(in: room, at: roundedUp(.now + 86_400))
        await alice.loadScheduled()
        if let item = alice.laterState.scheduled.first(where: { $0.html.contains("\(mark) dropped") }) {
            alice.deleteScheduled(item)
            let isGone = await eventually { (try? await client.scheduledMessages())?.contains { $0.id == item.id } == false }
            check("later live: a scheduled message is deleted", isGone && alice.notice?.hasPrefix("Couldn't") != true)
        } else {
            check("later live: a second one is scheduled", false)
        }

        await deleteTestMessages(of: alice, in: room)
        alice.stop()
        bob.stop()
    }

    /// `wait`, for a state that only the server knows.
    private static func eventually(_ isTrue: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if await isTrue() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    // MARK: Scenes

    static func laterSession() -> Session {
        let session = syntheticSession(client: FakeSite.client())
        func time(_ offset: TimeInterval) -> String { ServerTime.wire(roundedUp(.now + offset), in: .gmt) }
        func item(
            _ id: String, _ author: String, _ channel: String, _ offset: TimeInterval, _ preview: String, note: String = "",
            fired: Bool = false, read: Bool = false
        ) -> Reminder {
            Reminder(
                id: id, messageID: "m\(id)", channelID: channel, remindAt: time(offset), note: note, isFired: fired, isRead: read,
                authorID: author, preview: preview)
        }
        session.laterState.reminders = [
            item("1", "u1", "general", -900, "The release notes are ready. Please read them before Friday.", note: "Check the Hindi text", fired: true),
            item("2", "u4", "launch", 3600, "quarterly-planning-and-roadmap-final-version-2.pdf"),
            item("3", "u3", "dm2", 26 * 3600, "नमस्ते, can we move the review to next week?", note: "Answer after the offsite, and ask about the budget for both days too"),
            item("4", "u2", "design", -30 * 3600, "New icons are in the folder.", fired: true, read: true),
            item("5", "", "general", -80 * 3600, "", fired: true, read: true),
        ]
        session.laterState.remindersLoaded = true
        session.laterState.scheduled = [
            ScheduledMessage(
                id: "s1", channelID: "general", html: "<p>Good morning! Standup notes are in the wiki, please add yours before ten.</p>",
                scheduledAt: time(3600)),
            ScheduledMessage(
                id: "s2", channelID: "dm2", html: "<p>नमस्ते, the review moved.</p>", scheduledAt: time(-7200),
                failure: "The message you replied to was deleted."),
            ScheduledMessage(
                id: "s3", channelID: "launch", html: "", scheduledAt: time(50 * 3600), isSilent: true,
                fileNames: ["quarterly-planning-and-roadmap-final-version-2.pdf"]),
        ]
        session.laterState.scheduledLoaded = true
        return session
    }
}
#endif
