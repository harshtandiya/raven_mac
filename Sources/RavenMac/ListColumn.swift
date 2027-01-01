import RavenKit
import SwiftUI

/// Column 2: a title, a search field and the list of the selected area.
struct ListColumn: View {
    let session: Session
    /// Column 1 is there, so the window buttons are not over this column and the title lines up with the card's.
    let isUnderTitleBar: Bool
    @ViewState private var query = ""
    @ViewState private var isPickingPerson = false

    var body: some View {
        VStack(spacing: 0) {
            header
            TextField("Search", text: $query, prompt: Text(searchPrompt))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .padding(.horizontal, 10)
            list
        }
        .padding(.top, Theme.gap)
        .background(Theme.canvas)
        .ignoresSafeArea(.container, edges: isUnderTitleBar ? .top : [])
        .onChange(of: session.area) { query = "" }
        // The server searches threads, so it waits for a pause in the typing.
        .task(id: query) {
            guard session.area == .threads else { return }
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            if !Task.isCancelled { session.threadSearch = query }
        }
    }

    /// The workspace whose channels are listed.
    private var workspace: Workspace? {
        guard case .workspace(let id) = session.area else { return nil }
        return session.workspaceList.first { $0.id == id }
    }

    var title: String {
        switch session.area {
        case .directMessages: "Direct Messages"
        case .threads: "Threads"
        case .notifications: "Notifications"
        case .saved: "Saved"
        case .workspace: workspace?.name ?? "Channels"
        }
    }

    private var searchPrompt: String { session.area == .threads ? "Search threads" : "Search" }

    private var header: some View {
        HStack(spacing: 8) {
            if let workspace { WorkspaceTile(workspace: workspace, size: 24, load: session.client.data(at:)) }
            Text(title).font(.title3.weight(.semibold)).lineLimit(1).help(title).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            accessory.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
    }

    @ViewBuilder private var accessory: some View {
        @Bindable var session = session
        switch session.area {
        case .directMessages:
            Button("New Message", systemImage: "plus") { isPickingPerson = true }
                .help("New message")
                .popover(isPresented: $isPickingPerson) { PersonPicker(session: session) { isPickingPerson = false } }
        case .threads:
            Menu("Filter", systemImage: "line.3.horizontal.decrease") {
                Toggle("Unread only", isOn: $session.threadUnreadOnly)
                    .disabled(session.threadScope == .other)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Filter threads")
        case .notifications:
            Button("Mark All as Read", systemImage: "checkmark.circle", action: session.markAllNotificationsRead)
                .help("Mark all as read")
                .disabled(session.unreadNotificationCount == 0)
        case .saved, .workspace:
            EmptyView()
        }
    }

    @ViewBuilder private var list: some View {
        switch session.area {
        case .directMessages: DirectMessageList(session: session, query: query)
        case .workspace(let id): ChannelList(session: session, workspace: id, query: query)
        case .threads: ThreadList(session: session)
        case .notifications: NotificationList(session: session, query: query)
        case .saved: SavedList(session: session, query: query)
        }
    }
}

extension View {
    /// The look of column 2's lists.
    func columnList() -> some View {
        listStyle(.inset).scrollContentBackground(.hidden)
    }

    /// The selected row is a raised pill and keeps its text color.
    func pill(_ isSelected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        // A focused list turns `.primary` white, which the pill cannot carry. AppKit's text color stays.
        return foregroundStyle(Color(nsColor: .textColor))
            .listRowBackground(
                isSelected
                    // No shadow: the list cuts it off at the edge of the row.
                    ? shape.fill(Theme.selected).overlay { shape.strokeBorder(Theme.border) }.padding(.horizontal, 8)
                    : nil
            )
            .listRowSeparator(.hidden)
    }
}

/// The red number of messages that wait for me.
struct CountBadge: View {
    let count: Int

    var body: some View {
        Text(count > 99 ? "99+" : String(count))
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Theme.badge, in: .capsule)
    }
}

/// A row picked with the mouse moves on to the composer. One picked with the keys, or by VoiceOver, stays in its list.
var isClick: Bool {
    switch NSApp.currentEvent?.type {
    case .leftMouseDown, .leftMouseUp, .leftMouseDragged: true
    default: false
    }
}

private func selectionBinding(_ session: Session) -> Binding<String?> {
    Binding { session.selectedID } set: { if let id = $0 { session.select(id, focus: isClick) } }
}

struct ChannelList: View {
    let session: Session
    let workspace: String
    let query: String
    @SceneStorage("showsNotJoined") private var showsNotJoined = false

    var body: some View {
        let sections = sections
        List(selection: selectionBinding(session)) {
            // Headers as plain rows: a list's own header draws a line across the column.
            ForEach(sections) { section in
                if section.kind == .notJoined {
                    Button {
                        showsNotJoined.toggle()
                    } label: {
                        header(section.title, icon: showsNotJoined ? "chevron.down" : "chevron.right")
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(showsNotJoined ? "shown" : "folded")
                    .selectionDisabled()
                    .listRowSeparator(.hidden)
                    if showsNotJoined || !query.isEmpty { rows(section) }
                } else {
                    header(section.title, isFirst: section.id == sections.first?.id)
                        .selectionDisabled().listRowSeparator(.hidden)
                    rows(section)
                }
            }
        }
        .columnList()
        .overlay {
            if sections.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No Channels", systemImage: "number", description: Text("Channels you join show up here."))
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }

    private var sections: [SidebarSection] {
        session.sections(of: workspace).compactMap { section in
            var section = section
            if !query.isEmpty {
                section.channels = section.channels.filter { session.title(of: $0).localizedStandardContains(query) }
            }
            return section.channels.isEmpty ? nil : section
        }
    }

    private func header(_ title: String, icon: String? = nil, isFirst: Bool = false) -> some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon) }
            Text(title)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        // Under the search field there is room already.
        .padding(.top, isFirst ? 0 : 8)
        .accessibilityAddTraits(.isHeader)
    }

    private func rows(_ section: SidebarSection) -> some View {
        ForEach(section.channels) { channel in
            ChannelRow(session: session, channel: channel)
                .tag(channel.id)
                .pill(channel.id == session.selectedID)
                .contextMenu { ChannelActions(session: session, channel: channel) }
        }
    }
}

struct ChannelRow: View {
    let session: Session
    let channel: Channel

    private var unread: Int { session.unread[channel.id] ?? 0 }
    private var isLoud: Bool { unread > 0 && !channel.isMuted }
    private var mentions: Int { session.mentions[channel.id]?.count ?? 0 }
    private var hasDraft: Bool { session.hasDraft(channel.id) }

    var body: some View {
        HStack(spacing: 8) {
            ChannelIcon(session: session, channel: channel, size: 18)
            Text(session.title(of: channel)).fontWeight(isLoud ? .semibold : .regular).lineLimit(1)
            Spacer(minLength: 0)
            if mentions > 0 {
                CountBadge(count: mentions)
            } else if hasDraft {
                Image(systemName: "pencil").foregroundStyle(.secondary)
            } else if channel.isMuted {
                Image(systemName: "bell.slash.fill").foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .opacity(channel.isMuted ? 0.55 : 1)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [session.title(of: channel)]
        if isLoud { parts.append("\(unread) unread") }
        if mentions > 0 { parts.append(mentions == 1 ? "1 mention" : "\(mentions) mentions") }
        if hasDraft { parts.append("draft") }
        if channel.isMuted { parts.append("muted") }
        return parts.joined(separator: ", ")
    }
}

struct DirectMessageList: View {
    let session: Session
    let query: String

    var body: some View {
        let channels = session.directMessages.filter { query.isEmpty || session.title(of: $0).localizedStandardContains(query) }
        List(channels, selection: selectionBinding(session)) { channel in
            DirectMessageRow(session: session, channel: channel)
                .tag(channel.id)
                .pill(channel.id == session.selectedID)
                .contextMenu { ChannelActions(session: session, channel: channel) }
        }
        .columnList()
        .overlay {
            if channels.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No Messages", systemImage: "bubble.left.and.bubble.right", description: Text("Press + to write to someone."))
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }
}

struct DirectMessageRow: View {
    let session: Session
    let channel: Channel

    private var unread: Int { channel.isMuted ? 0 : session.unread[channel.id] ?? 0 }
    private var isOnline: Bool { session.isOnline(channel.peerID) }

    private var preview: String {
        if session.hasDraft(channel.id) { return "Draft: \(session.drafts[channel.id]?.text ?? "")" }
        let text = channel.lastMessagePreview ?? ""
        return channel.lastMessageSenderID == session.me.id && !text.isEmpty ? "You: \(text)" : text
    }

    var body: some View {
        let peer = channel.peerID.flatMap { session.users[$0] }
        let time = session.shortTime(channel.lastMessageAt)
        HStack(spacing: 10) {
            AvatarView(
                user: peer, name: peer?.fullName ?? channel.name, size: 34, isOnline: isOnline,
                ring: channel.id == session.selectedID ? Theme.selected : Theme.canvas, load: session.client.data(at:))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(session.title(of: channel)).fontWeight(unread > 0 ? .semibold : .medium).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(time).font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                }
                HStack(spacing: 6) {
                    Text(preview.isEmpty ? " " : preview).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    if unread > 0 {
                        CountBadge(count: unread)
                    } else if channel.isMuted {
                        Image(systemName: "bell.slash.fill").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(.vertical, 5)
        .opacity(channel.isMuted ? 0.55 : 1)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [session.title(of: channel), isOnline ? "online" : nil, unread > 0 ? "\(unread) unread" : nil, preview, time]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

/// The avatar of a DM, or the sign for the kind of channel.
struct ChannelIcon: View {
    let session: Session
    let channel: Channel
    var size: CGFloat = 20

    var body: some View {
        if channel.isDirectMessage {
            let peer = channel.peerID.flatMap { session.users[$0] }
            AvatarView(user: peer, name: peer?.fullName ?? channel.name, size: size, load: session.client.data(at:))
        } else {
            Image(systemName: Self.symbol(channel.kind))
                .font(.system(size: size * 0.65, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }

    static func symbol(_ kind: Channel.Kind) -> String {
        switch kind {
        case .private: "lock.fill"
        case .open: "globe"
        case .public: "number"
        }
    }
}

/// What can be done with a conversation, in its header and on its row. Only what works.
struct ChannelActions: View {
    let session: Session
    let channel: Channel

    var body: some View {
        Button("Mark as Read") { session.markAsRead(channel.id) }
            .disabled(session.unread[channel.id] == nil && session.mentions[channel.id] == nil)
        // Favourites are a part of a workspace's channel list.
        if !channel.isDirectMessage, channel.isMember || channel.kind == .open {
            Button(session.pinnedIDs.contains(channel.id) ? "Remove from Favourites" : "Add to Favourites") {
                session.toggleFavourite(channel.id)
            }
        }
        Button("Copy Link") { session.copyLink(to: channel) }
        Button("Open in Browser") { session.openInBrowser(channel: channel) }
        if channel.isMember, !channel.isDirectMessage, channel.kind != .open {
            Divider()
            Button("Leave Channel") { session.leave(channel.id) }
        }
    }
}

/// Starts a direct message with any enabled user.
struct PersonPicker: View {
    let session: Session
    let close: () -> Void
    @ViewState private var query = ""
    @FocusState private var isFieldFocused: Bool

    private var people: [User] {
        session.users.values
            .filter { $0.isEnabled && (query.isEmpty || $0.fullName.localizedStandardContains(query)) }
            .sorted { ($0.fullName.localizedLowercase, $0.id) < ($1.fullName.localizedLowercase, $1.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search people", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit { if let first = people.first { start(first) } }
                .padding(10)
            List(people) { user in
                Button {
                    start(user)
                } label: {
                    HStack(spacing: 8) {
                        AvatarView(
                            user: user, name: user.fullName, size: 22, isOnline: session.isOnline(user.id),
                            load: session.client.data(at:))
                        Text(user.id == session.me.id ? "\(user.fullName) (you)" : user.fullName).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(session.isOnline(user.id) ? "online" : "")
            }
            .overlay { if people.isEmpty { ContentUnavailableView.search(text: query) } }
        }
        .frame(width: 260, height: 320)
        .onAppear { isFieldFocused = true }
    }

    private func start(_ user: User) {
        close()
        session.startDirectMessage(with: user.id)
    }
}
