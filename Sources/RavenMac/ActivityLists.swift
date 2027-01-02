import RavenKit
import SwiftUI

/// Loading, empty and failed, for a list that comes page by page.
struct ListStatus<Item: Identifiable>: View where Item.ID == String {
    let list: PagedList<Item>
    let title: String
    let icon: String
    let hint: String

    var body: some View {
        if list.items.isEmpty {
            if let error = list.error {
                ContentUnavailableView {
                    Label("Can't Load", systemImage: "exclamationmark.bubble")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again", action: list.retry)
                }
            } else if !list.isLoaded {
                ProgressView().controlSize(.small)
            } else {
                ContentUnavailableView(title, systemImage: icon, description: Text(hint))
            }
        }
    }
}

/// The last row: asks for the next page when it comes on screen.
struct MoreRow<Item: Identifiable>: View where Item.ID == String {
    let list: PagedList<Item>

    var body: some View {
        if list.items.isEmpty {
            // `ListStatus` speaks for an empty list.
        } else if list.error != nil {
            Button("Try Again", action: list.retry).frame(maxWidth: .infinity).listRowSeparator(.hidden)
        } else if list.hasMore {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
                // A new identity for every length, so a page that did not fill the column asks again.
                .id(list.items.count)
                .onAppear { list.loadMore() }
        }
    }
}

/// Where a message is: "#general", a lock and "design", or a thread in one of them.
struct Place {
    var isThread = false
    /// Nil for a direct message, and for a thread whose conversation is not known.
    var kind: Channel.Kind?
    var name = ""

    var isDirectMessage: Bool { kind == nil && !name.isEmpty }
    private var lead: String { !isThread ? "" : name.isEmpty ? "a thread" : "a thread in " }

    /// For the search field, which knows every channel with a "#".
    var plain: String { lead + (kind == nil ? "" : "#") + name }

    var text: Text {
        switch kind {
        case nil, .public: Text(plain)
        case let kind?: Text("\(lead)\(Image(systemName: ChannelIcon.symbol(kind)))\u{2009}\(name)")
        }
    }

    /// For VoiceOver, which cannot see the lock.
    var spoken: String {
        switch kind {
        case .private: lead + "private channel " + name
        case .open: lead + "open channel " + name
        case .public, nil: plain
        }
    }
}

/// The date of a row in a list: the time of today, "Yesterday", the weekday for the rest of the last six days,
/// then day and month, with the year only when it is another one.
func listDate(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
    switch days {
    case 0: return Clock.shared.time(date)
    case 1: return "Yesterday"
    case 2...6: return date.formatted(.dateTime.weekday(.wide))
    default:
        let day = Date.FormatStyle.dateTime.day().month(.abbreviated)
        return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? day : day.year())
    }
}

extension Session {
    /// The conversation a row comes from. A thread is named after its parent.
    func place(_ channelID: String, parent: String? = nil) -> Place {
        var channel = channels[channelID]
        let isThread = channel == nil
        if isThread { channel = (parent ?? parentID(ofThread: channelID)).flatMap { channels[$0] } }
        guard let channel else { return Place(isThread: isThread) }
        return Place(isThread: isThread, kind: channel.isDirectMessage ? nil : channel.kind, name: title(of: channel))
    }

    func shortTime(_ raw: String?) -> String {
        raw.flatMap { ServerDate.parse($0, in: site.timeZone) }.map { listDate($0) } ?? ""
    }

    func face(_ userID: String) -> (user: User?, name: String) { (users[userID], name(of: userID)) }
}

/// What a message says, on one line or two.
func previewText(_ message: Message) -> String {
    if message.kind == .poll { return Poll.preview(from: message.plainText) }
    let text = message.plainText.split(whereSeparator: \.isNewline).joined(separator: " ")
    return text.isEmpty ? "Attachment" : text
}

extension View {
    /// The switch between the parts of a list, as tall and as wide as the filter field above it.
    func columnSwitch(_ size: ControlSize = .large) -> some View {
        glassSwitch().labelsHidden().controlSize(size).buttonSizing(.flexible)
            .padding(.horizontal, 10).padding(.vertical, 8)
    }

    /// The system's switch with a glass thumb that slides, and its motion and keys. Before macOS 27 there is only
    /// the segmented one, gray where AppKit would use the accent.
    @ViewBuilder func glassSwitch() -> some View {
        if #available(macOS 27, *) { pickerStyle(.tabs) } else { pickerStyle(.segmented).tint(Theme.button) }
    }
}

struct ThreadList: View {
    let session: Session

    var body: some View {
        @Bindable var session = session
        let list = session.threadList
        VStack(spacing: 0) {
            // The names of the web app.
            Picker("Threads to show", selection: $session.threadScope) {
                Text("Participating").tag(ThreadScope.mine)
                Text("Other").tag(ThreadScope.other)
            }
            .columnSwitch()
            List(selection: selection) {
                ForEach(list.items) { item in
                    ThreadRow(session: session, item: item)
                        .tag(item.id)
                        .pill(item.id == session.thread?.id)
                        .onAppear { session.threadAppeared(item.id) }
                }
                MoreRow(list: list)
            }
            .columnList()
            .overlay {
                ListStatus(
                    list: list, title: "No Threads", icon: "text.bubble",
                    hint: !session.threadSearch.isEmpty ? "Nothing matches your search."
                        : session.threadUnreadOnly && session.threadScope == .mine ? "Nothing is unread."
                        : session.threadScope == .mine ? "Threads you are in show up here." : "Threads you can join show up here.")
            }
        }
    }

    private var selection: Binding<String?> {
        Binding { session.thread?.id } set: { id in
            if let item = session.threadList.items.first(where: { $0.id == id }) { session.openFromList(item, focus: isClick) }
        }
    }
}

struct ThreadRow: View {
    let session: Session
    let item: ThreadItem

    private var isUnread: Bool { session.unreadThreads[item.id] != nil }
    /// The summary counts a message with several files once, the list once for each.
    private var replies: Int { session.threadSummaries[item.id]?.replyCount ?? item.replyCount }

    var body: some View {
        let channel = session.channels[item.root.channelID]
        let place = channel.map(session.title(of:)) ?? "Thread"
        let spokenPlace = channel.map { $0.isDirectMessage ? place : session.place($0.id).spoken } ?? place
        let time = session.shortTime(item.lastReplyAt ?? item.root.createdAt)
        let count = replies == 1 ? "1 reply" : "\(replies) replies"
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: channel.map { $0.isDirectMessage ? "person" : ChannelIcon.symbol($0.kind) } ?? "number")
                Text(place).lineLimit(1)
                Spacer(minLength: 0)
                Text(time).monospacedDigit().fixedSize()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 6) {
                Text(previewText(item.root)).fontWeight(isUnread ? .semibold : .regular).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isUnread { UnreadDot() }
            }
            HStack(spacing: 6) {
                if let members = session.threadSummaries[item.id]?.memberIDs, !members.isEmpty {
                    AvatarStack(
                        users: members.map(session.face), size: 18,
                        ring: session.thread?.id == item.id ? Theme.selected : Theme.canvas, load: session.client.data(at:))
                }
                Text(count).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(isUnread ? "Unread. " : "")\(spokenPlace), \(session.name(of: item.root.authorID)): \(previewText(item.root)). \(count), \(time)")
    }
}

/// The dot of an unread row. It sits at the right edge, under the time.
private struct UnreadDot: View {
    var body: some View {
        // The height of a line, so that the dot is level with the first line beside it.
        Circle().fill(Theme.unreadDot).frame(width: 7, height: 7).frame(height: 16)
    }
}

/// A row of Notifications or Saved: who and when, what and where, and the message.
struct MessageSummaryRow: View {
    let session: Session
    let senderID: String
    /// What the sender did. Nil for a saved message, which has only its place.
    var action: String?
    let place: Place
    let time: String
    let text: String
    var isUnread = false
    var isSelected = false
    /// A reminder's note, and why a scheduled message failed.
    var note: String?
    var failure: String?
    /// A reminder that has fired: its time stands out.
    var isDue = false

    /// "mentioned you in #general". A direct message is not named after itself.
    private var detail: Text {
        guard let action else { return place.text }
        if place.isDirectMessage, !place.isThread { return Text("\(action) in a direct message") }
        return Text("\(action) in \(place.text)")
    }

    private var spoken: String {
        let name = session.name(of: senderID)
        let place = self.place.isDirectMessage && !self.place.isThread && action != nil ? "a direct message" : self.place.spoken
        let what = action.map { "\(name) \($0) in \(place)" } ?? "\(name), \(place)"
        let more = [note.map { " Note: \($0)" }, failure.map { " Failed: \($0)" }].compactMap { $0 }.joined()
        return "\(isUnread ? "Unread. " : "")\(isDue ? "Due. " : "")\(what), \(time). \(text)\(more)"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AvatarView(
                user: session.users[senderID], name: session.name(of: senderID), size: 30,
                ring: isSelected ? Theme.selected : Theme.canvas, load: session.client.data(at:))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(session.name(of: senderID)).fontWeight(isUnread ? .semibold : .medium).lineLimit(1)
                        .help(session.name(of: senderID))
                    Spacer(minLength: 0)
                    Text(time).font(.caption).foregroundStyle(isDue ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .monospacedDigit().fixedSize()
                }
                HStack(alignment: .top, spacing: 6) {
                    detail.font(action == nil ? .caption : .callout)
                        .foregroundStyle(action == nil ? .secondary : .primary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isUnread { UnreadDot() }
                }
                if !text.isEmpty { Text(verbatim: text).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                if let note { Label { Text(verbatim: note).lineLimit(2) } icon: { Image(systemName: "note.text") }.font(.callout) }
                if let failure {
                    Label { Text(verbatim: failure).lineLimit(3) } icon: { Image(systemName: "exclamationmark.circle.fill") }
                        .font(.caption).foregroundStyle(.red).help(failure)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }
}

struct NotificationList: View {
    let session: Session
    let query: String

    var body: some View {
        @Bindable var session = session
        let list = session.shownNotificationList
        // ponytail: searches the pages loaded so far; the server has no search for this list.
        let items = list.items.filter { item in
            query.isEmpty || [item.preview, session.name(of: item.senderID), session.place(item.channelID, parent: item.parentChannelID).plain]
                .contains { $0.localizedStandardContains(query) }
        }
        VStack(spacing: 0) {
            Picker("Notifications to show", selection: $session.notificationFilter) {
                Text("All").tag(NotificationFilter.all)
                Text("Mentions").tag(NotificationFilter.mention)
                Text("Reactions").tag(NotificationFilter.reaction)
            }
            .columnSwitch()
            rows(list, items)
        }
    }

    private func rows(_ list: PagedList<NotificationItem>, _ items: [NotificationItem]) -> some View {
        List(selection: selection) {
            ForEach(items) { item in
                MessageSummaryRow(
                    session: session, senderID: item.senderID, action: action(item),
                    place: session.place(item.channelID, parent: item.parentChannelID),
                    time: session.shortTime(item.createdAt), text: item.preview, isUnread: !item.isRead,
                    isSelected: item.id == session.openedRow
                )
                .tag(item.id)
                .pill(item.id == session.openedRow)
            }
            // A search covers what is loaded. Its short result would otherwise load page after page.
            if query.isEmpty { MoreRow(list: list) }
        }
        .columnList()
        .overlay {
            if !list.items.isEmpty && items.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ListStatus(list: list, title: emptyText.title, icon: "bell", hint: emptyText.hint)
            }
        }
    }

    private var emptyText: (title: String, hint: String) {
        let isUnreadOnly = session.notificationUnreadOnly
        return switch session.notificationFilter {
        case .all: ("No Notifications", isUnreadOnly ? "Nothing is unread." : "Mentions and reactions show up here.")
        case .mention: ("No Mentions", isUnreadOnly ? "No mention is unread." : "Mentions of you show up here.")
        case .reaction: ("No Reactions", isUnreadOnly ? "No reaction is unread." : "Reactions to your messages show up here.")
        }
    }

    private func action(_ item: NotificationItem) -> String {
        switch item.kind {
        case .mention: "mentioned you"
        // A custom emoji has no character to show.
        case .reaction(""): "reacted to your message"
        case .reaction(let emoji): "reacted \(emoji)"
        }
    }

    private var selection: Binding<String?> {
        Binding { session.openedRow } set: { id in
            if let item = session.shownNotificationList.items.first(where: { $0.id == id }) { session.open(item, focus: isClick) }
        }
    }
}

struct SavedList: View {
    let session: Session
    let query: String

    var body: some View {
        let list = session.savedList
        // ponytail: searches the pages loaded so far; the server has no search for this list.
        let items = list.items.filter { item in
            query.isEmpty || [item.message.plainText, session.name(of: item.message.authorID)]
                .contains { $0.localizedStandardContains(query) }
        }
        List(selection: selection) {
            ForEach(items) { item in
                MessageSummaryRow(
                    session: session, senderID: item.message.authorID,
                    place: session.place(item.message.channelID, parent: item.parentChannelID),
                    time: session.shortTime(item.message.createdAt), text: previewText(item.message),
                    isSelected: item.id == session.openedRow
                )
                .tag(item.id)
                .pill(item.id == session.openedRow)
            }
            // A search covers what is loaded. Its short result would otherwise load page after page.
            if query.isEmpty { MoreRow(list: list) }
        }
        .columnList()
        .overlay {
            if !list.items.isEmpty && items.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ListStatus(list: list, title: "Nothing Saved", icon: "bookmark", hint: "Messages you save in Raven show up here.")
            }
        }
    }

    private var selection: Binding<String?> {
        Binding { session.openedRow } set: { id in
            if let item = session.savedList.items.first(where: { $0.id == id }) { session.open(item, focus: isClick) }
        }
    }
}
