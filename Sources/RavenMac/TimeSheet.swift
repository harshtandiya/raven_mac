import Observation
import RavenKit
import SwiftUI

/// What the sheet that asks for a time is for, and what is in it.
@Observable
final class TimeForm: Identifiable {
    enum Purpose {
        case remind(Message)
        case editReminder(Reminder)
        case schedule(channelID: String)
        case reschedule(ScheduledMessage)
    }

    let purpose: Purpose
    var date: Date
    var note = ""
    var isSilent = false
    private(set) var isSending = false
    /// What the server said when it refused.
    var failure: String?

    /// `current`: the time it has now, kept while that is still to come.
    init(_ purpose: Purpose, current: Date? = nil, now: Date = .now) {
        self.purpose = purpose
        date = current.flatMap { $0 > now ? $0 : nil } ?? roundedUp(now + 3600)
        switch purpose {
        case .editReminder(let reminder): note = reminder.note
        case .reschedule(let item): isSilent = item.isSilent
        default: break
        }
    }

    var title: String {
        switch purpose {
        case .remind: "Remind Me"
        case .editReminder: "Edit Reminder"
        case .schedule: "Send Later"
        case .reschedule: "Change Time"
        }
    }

    var confirmTitle: String {
        switch purpose {
        case .remind: "Set Reminder"
        case .editReminder: "Save"
        case .schedule: "Schedule"
        case .reschedule: "Save"
        }
    }

    var hasNote: Bool {
        switch purpose {
        case .remind, .editReminder: true
        case .schedule, .reschedule: false
        }
    }

    /// The picker takes any minute. What is sent is on the 5-minute grid.
    var time: Date { roundedUp(date) }

    var canConfirm: Bool { !isSending && time > .now }

    func confirm(in session: Session) async {
        guard canConfirm else {
            if !isSending { failure = "Choose a time that is still to come." }
            return
        }
        isSending = true
        failure = nil
        let at = ServerTime.wire(time, in: session.site.timeZone)
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            switch purpose {
            case .remind(let message):
                try await session.client.createReminder(on: message.id, at: at, note: note)
                session.show(notice: "Reminder set for \(laterText(time)).")
                await session.loadReminders()
            case .editReminder(let reminder):
                try await session.client.updateReminder(reminder.id, at: at, note: note)
                await session.loadReminders()
            case .schedule(let channelID):
                try await session.schedule(in: channelID, at: time, silently: isSilent)
            case .reschedule(let item):
                try await session.client.reschedule(item.id, at: at, silently: isSilent)
                await session.loadScheduled()
            }
            if !session.isStopped, session.laterState.timeForm === self { session.laterState.timeForm = nil }
        } catch {
            isSending = false
            failure = error.userText
            // The window closed the sheet meanwhile.
            if !session.isStopped, session.laterState.timeForm !== self { session.show(notice: "\(title) failed. \(error.userText)") }
        }
    }
}

struct TimeSheet: View {
    let session: Session
    let form: TimeForm

    var body: some View {
        @Bindable var form = form
        VStack(alignment: .leading, spacing: 12) {
            Text(form.title).font(.headline).accessibilityAddTraits(.isHeader)
            Form {
                DatePicker("Date and time:", selection: $form.date, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.stepperField)
                if form.hasNote {
                    TextField("Note:", text: $form.note, prompt: Text("Optional"), axis: .vertical)
                        .lineLimit(2...4)
                } else {
                    Toggle("Send without notification", isOn: $form.isSilent)
                }
            }
            .disabled(form.isSending)
            // What the 5-minute steps make of it.
            Text("\(form.hasNote ? "Reminds you" : "Sends") \(laterText(form.time))")
                .font(.callout)
                .foregroundStyle(.secondary)
            FormFoot(
                failure: form.failure, isCreating: form.isSending, canCreate: form.canConfirm,
                cancel: { session.laterState.timeForm = nil }, title: form.confirmTitle, working: "Saving", canCancel: !form.isSending
            ) {
                Task { await form.confirm(in: session) }
            }
        }
        .padding(20)
        .frame(width: 380)
        .interactiveDismissDisabled(form.isSending)
    }
}

/// The slots of Send Later and the sheet: the button beside Send and the menu bar list the same.
struct SendLaterItems: View {
    let session: Session
    let channelID: String

    var body: some View {
        ForEach(ScheduleSection.list(nextWorkingDay: session.laterState.nextWorkingDay), id: \.title) { section in
            Section(section.title) {
                ForEach(section.slots, id: \.date) { slot in
                    Button(slot.title) { session.schedule(in: channelID, slot: slot.date) }
                }
            }
        }
        Divider()
        Button("Choose Date and Time…") { session.laterState.timeForm = TimeForm(.schedule(channelID: channelID)) }
    }
}
