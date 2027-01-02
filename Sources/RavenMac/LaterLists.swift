import RavenKit
import SwiftUI

/// Later: saved messages, reminders and scheduled messages, with a switch between them.
struct LaterList: View {
    let session: Session
    let query: String

    var body: some View {
        @Bindable var state = session.laterState
        VStack(spacing: 0) {
            Picker("Part of Later", selection: $state.part) {
                Text("Saved").tag(LaterPart.saved)
                Text("Reminders").tag(LaterPart.reminders)
                Text("Scheduled").tag(LaterPart.scheduled)
            }
            // Three words: small enough for the narrowest column.
            .columnSwitch(.small)
            switch state.part {
            case .saved: SavedList(session: session, query: query)
            case .reminders: ReminderList(session: session, query: query)
            case .scheduled: ScheduledList(session: session, query: query)
            }
        }
    }
}

/// Loading, empty and failed, for a list that comes whole.
private struct WholeListStatus: View {
    let isEmpty: Bool
    let isLoaded: Bool
    let error: String?
    let query: String
    let title: String
    let icon: String
    let hint: String
    let retry: () -> Void

    var body: some View {
        if isEmpty {
            if !query.isEmpty && isLoaded {
                ContentUnavailableView.search(text: query)
            } else if let error, !isLoaded {
                ContentUnavailableView {
                    Label("Can't Load", systemImage: "exclamationmark.bubble")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again", action: retry)
                }
            } else if !isLoaded {
                ProgressView().controlSize(.small)
            } else {
                ContentUnavailableView(title, systemImage: icon, description: Text(hint))
            }
        }
    }
}

/// A row with its actions: on a right click, on a button under the pointer, and for VoiceOver.
private struct ActionRow<Row: View, Actions: View>: View {
    @ViewBuilder let row: Row
    @ViewBuilder let actions: Actions
    @ViewState private var isHovered = false

    var body: some View {
        row
            .overlay(alignment: .bottomTrailing) {
                if isHovered {
                    Menu {
                        actions
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 18, height: 14)
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .padding(.bottom, 4)
                    .help("More")
                    .accessibilityLabel("More")
                }
            }
            .onHover { isHovered = $0 }
            .contextMenu { actions }
            .accessibilityActions { actions }
    }
}

struct ReminderList: View {
    let session: Session
    let query: String

    var body: some View {
        let state = session.laterState
        let found = state.reminders.filter { reminder in
            query.isEmpty || [reminder.preview, reminder.note, session.name(of: reminder.authorID)]
                .contains { $0.localizedStandardContains(query) }
        }
        let sections = Session.reminderSections(found)
        // A search opens what it found.
        let isOpen = state.isCompletedOpen || !query.isEmpty
        List(selection: selection) {
            if !sections.open.isEmpty {
                Section {
                    ForEach(sections.open) { row($0) }
                } header: {
                    SectionTitle(title: "In Progress")
                }
            }
            if !sections.completed.isEmpty {
                Section {
                    if isOpen { ForEach(sections.completed) { row($0) } }
                } header: {
                    Button {
                        state.isCompletedOpen.toggle()
                    } label: {
                        SectionTitle(title: "Completed", isOpen: isOpen).frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(isOpen ? "expanded" : "collapsed")
                }
            }
        }
        .columnList()
        .overlay {
            WholeListStatus(
                isEmpty: sections.open.isEmpty && sections.completed.isEmpty, isLoaded: state.remindersLoaded,
                error: state.remindersError, query: query, title: "No Reminders", icon: "alarm",
                hint: "Choose Remind Me on a message, and it shows up here."
            ) {
                Task { await session.loadReminders() }
            }
        }
    }

    private func row(_ reminder: Reminder) -> some View {
        let isDue = reminder.isFired && !reminder.isRead
        let isGone = reminder.authorID.isEmpty
        return ActionRow {
            MessageSummaryRow(
                session: session, senderID: reminder.authorID, place: session.place(reminder.channelID),
                time: session.date(ofServerTime: reminder.remindAt).map { laterText($0) } ?? "",
                text: isGone ? "Message deleted" : reminder.preview.isEmpty ? "Attachment" : reminder.preview,
                isUnread: isDue, isSelected: reminder.id == session.openedRow,
                note: reminder.note.isEmpty ? nil : reminder.note, isDue: isDue)
        } actions: {
            if !reminder.isFired {
                Button("Edit…", systemImage: "pencil") {
                    session.laterState.timeForm = TimeForm(
                        .editReminder(reminder), current: session.date(ofServerTime: reminder.remindAt))
                }
            } else {
                Menu("Snooze", systemImage: "alarm") {
                    ForEach(ReminderPreset.offered(), id: \.self) { preset in
                        Button(preset.title) { session.snooze(reminder, preset) }
                    }
                }
                if isDue {
                    Button("Mark as Done", systemImage: "checkmark.circle") { session.completeReminders(on: reminder.messageID) }
                }
            }
            Button("Delete", systemImage: "trash", role: .destructive) { session.deleteReminder(reminder) }
        }
        .tag(reminder.id)
        .pill(reminder.id == session.openedRow)
    }

    private var selection: Binding<String?> {
        Binding { session.openedRow } set: { id in
            if let reminder = session.laterState.reminders.first(where: { $0.id == id }) {
                session.open(reminder, focus: isClick)
            }
        }
    }
}

struct ScheduledList: View {
    let session: Session
    let query: String

    var body: some View {
        let state = session.laterState
        let found = state.scheduled.filter { item in
            query.isEmpty || [item.preview, session.place(item.channelID, parent: item.parentChannelID).plain]
                .contains { $0.localizedStandardContains(query) }
        }
        List(selection: selection) {
            ForEach(found) { row($0) }
        }
        .columnList()
        .overlay {
            WholeListStatus(
                isEmpty: found.isEmpty, isLoaded: state.scheduledLoaded, error: state.scheduledError, query: query,
                title: "Nothing Scheduled", icon: "clock", hint: "Messages you choose Send Later for wait here."
            ) {
                Task { await session.loadScheduled() }
            }
        }
    }

    private func row(_ item: ScheduledMessage) -> some View {
        ActionRow {
            ScheduledRow(session: session, item: item)
        } actions: {
            Button("Send Now", systemImage: "paperplane") { session.sendNow(item) }
            Button("Change Time…", systemImage: "clock") {
                session.laterState.timeForm = TimeForm(.reschedule(item), current: session.date(ofServerTime: item.scheduledAt))
            }
            Button("Edit Text", systemImage: "pencil") { session.editText(item) }.disabled(!session.canEditText(item))
            Button("Delete…", systemImage: "trash", role: .destructive) { session.laterState.scheduledToDelete = item }
        }
        .tag(item.id)
        .pill(item.id == session.openedRow)
    }

    private var selection: Binding<String?> {
        Binding { session.openedRow } set: { id in
            if let item = session.laterState.scheduled.first(where: { $0.id == id }) { session.open(item, focus: isClick) }
        }
    }
}

/// Where it goes and when, what it says, and why it did not go.
private struct ScheduledRow: View {
    let session: Session
    let item: ScheduledMessage

    var body: some View {
        let place = session.place(item.channelID, parent: item.parentChannelID)
        let time = session.date(ofServerTime: item.scheduledAt).map { laterText($0) } ?? ""
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                place.text.fontWeight(.medium).lineLimit(1)
                Spacer(minLength: 0)
                if item.isSilent { Image(systemName: "bell.slash").font(.caption).help("Without notification") }
                Text(time).font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
            }
            Text(verbatim: item.preview).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            if let failure = item.failure {
                Label { Text(verbatim: failure).lineLimit(3) } icon: { Image(systemName: "exclamationmark.circle.fill") }
                    .font(.caption).foregroundStyle(.red).help(failure)
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(item.failure.map { "Failed: \($0). " } ?? "")\(place.spoken), \(time)\(item.isSilent ? ", without notification" : ""). \(item.preview)")
    }
}

/// Over the composer of a conversation with messages that wait.
struct ScheduledLine: View {
    let session: Session
    let channelID: String

    var body: some View {
        let items = session.scheduled(in: channelID)
        if !items.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "clock").accessibilityHidden(true)
                Text(text(items)).lineLimit(1)
                Button("Show") { session.showLater(.scheduled) }.buttonStyle(.link)
                Spacer(minLength: 0)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
        }
    }

    /// A failure comes first: it needs an answer.
    private func text(_ items: [ScheduledMessage]) -> String {
        let failed = items.count { $0.failure != nil }
        if failed > 0 { return failed == 1 ? "1 scheduled message failed to send" : "\(failed) scheduled messages failed to send" }
        // The list has the next one first.
        let next = session.date(ofServerTime: items[0].scheduledAt).map { laterText($0) } ?? ""
        return items.count == 1 ? "1 message scheduled for \(next)" : "\(items.count) messages scheduled, the next for \(next)"
    }
}
