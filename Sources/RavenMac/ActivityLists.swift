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
private struct MoreRow<Item: Identifiable>: View where Item.ID == String {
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

extension Session {
    /// The conversation a row comes from, such as "#general". A thread is named after its parent.
    func placeName(_ channelID: String, parent: String? = nil) -> String {
        if let channel = channels[channelID] { return (channel.isDirectMessage ? "" : "#") + title(of: channel) }
        if let parent = parent ?? parentID(ofThread: channelID), let channel = channels[parent] {
            return "a thread in " + (channel.isDirectMessage ? "" : "#") + title(of: channel)
        }
        return "a thread"
    }

    /// The time of today, else the day.
    func shortTime(_ raw: String?) -> String {
        guard let raw, let date = ServerDate.parse(raw, in: site.timeZone) else { return "" }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if calendar.isDate(date, equalTo: .now, toGranularity: .year) {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    func face(_ userID: String) -> (user: User?, name: String) { (users[userID], name(of: userID)) }
}

/// What a message says, on one line or two.
func previewText(_ message: Message) -> String {
    let text = message.plainText.split(whereSeparator: \.isNewline).joined(separator: " ")
    return text.isEmpty ? "Attachment" : text
}

struct ThreadList: View {
    let session: Session

    var body: some View {
        @Bindable var session = session
        let list = session.threadList
        VStack(spacing: 0) {
            Picker("Threads to show", selection: $session.threadScope) {
                Text("Mine").tag(ThreadScope.mine)
                Text("Other").tag(ThreadScope.other)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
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
        let time = session.shortTime(item.lastReplyAt ?? item.root.createdAt)
        let count = replies == 1 ? "1 reply" : "\(replies) replies"
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: channel.map { $0.isDirectMessage ? "person" : ChannelIcon.symbol($0.kind) } ?? "number")
                Text(place).lineLimit(1)
                if isUnread { Circle().fill(Theme.unreadDot).frame(width: 7, height: 7) }
                Spacer(minLength: 0)
                Text(time).monospacedDigit().fixedSize()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(previewText(item.root)).fontWeight(isUnread ? .semibold : .regular).lineLimit(2)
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
            "\(isUnread ? "Unread. " : "")\(place), \(session.name(of: item.root.authorID)): \(previewText(item.root)). \(count), \(time)")
    }
}

/// A row of Notifications or Saved: who, where, when, and what.
struct MessageSummaryRow: View {
    let session: Session
    let senderID: String
    let title: String
    let place: String
    let time: String
    let text: String
    var isUnread = false
    var isSelected = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AvatarView(
                user: session.users[senderID], name: session.name(of: senderID), size: 30,
                ring: isSelected ? Theme.selected : Theme.canvas, load: session.client.data(at:))
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    // Wraps, so that what happened is never cut off behind a long name.
                    Text(title).fontWeight(isUnread ? .semibold : .medium).lineLimit(3)
                    if isUnread { Circle().fill(Theme.unreadDot).frame(width: 7, height: 7) }
                }
                Text("\(place) · \(time)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !text.isEmpty { Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(isUnread ? "Unread. " : "")\(title), \(place), \(time). \(text)")
    }
}

struct NotificationList: View {
    let session: Session
    let query: String

    var body: some View {
        let list = session.notificationList
        // ponytail: searches the pages loaded so far; the server has no search for this list.
        let items = list.items.filter { item in
            query.isEmpty || [item.preview, session.name(of: item.senderID), session.placeName(item.channelID, parent: item.parentChannelID)]
                .contains { $0.localizedStandardContains(query) }
        }
        List(selection: selection) {
            ForEach(items) { item in
                MessageSummaryRow(
                    session: session, senderID: item.senderID, title: title(item),
                    place: session.placeName(item.channelID, parent: item.parentChannelID),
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
                ListStatus(list: list, title: "No Notifications", icon: "bell", hint: "Mentions and reactions show up here.")
            }
        }
    }

    private func title(_ item: NotificationItem) -> String {
        let name = session.name(of: item.senderID)
        return switch item.kind {
        case .mention: "\(name) mentioned you"
        // A custom emoji has no character to show.
        case .reaction(""): "\(name) reacted to your message"
        case .reaction(let emoji): "\(name) reacted \(emoji)"
        }
    }

    private var selection: Binding<String?> {
        Binding { session.openedRow } set: { id in
            if let item = session.notificationList.items.first(where: { $0.id == id }) { session.open(item, focus: isClick) }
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
                    session: session, senderID: item.message.authorID, title: session.name(of: item.message.authorID),
                    place: session.placeName(item.message.channelID, parent: item.parentChannelID),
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
