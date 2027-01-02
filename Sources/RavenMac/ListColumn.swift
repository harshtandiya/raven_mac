import RavenKit
import SwiftUI

/// Column 2: a title, a search field and the list of the selected area.
struct ListColumn: View {
    let session: Session
    @ViewState private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            header
            if session.area != .search {
                TextField(searchPrompt, text: $query, prompt: Text(searchPrompt))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .padding(.horizontal, 10)
            }
            list
        }
        .background(Theme.canvas, ignoresSafeAreaEdges: [])
        .onChange(of: session.area) { query = "" }
        .onChange(of: session.laterState.part) { query = "" }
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
        case .search: "Search"
        case .directMessages: "Direct Messages"
        case .threads: "Threads"
        case .notifications: "Notifications"
        case .saved: "Later"
        case .workspace: workspace?.name ?? "Channels"
        }
    }

    /// Says what it narrows: the field in the strip above is the one that searches.
    var searchPrompt: String {
        switch session.area {
        case .directMessages: "Filter people"
        case .threads: "Filter threads"
        case .notifications: "Filter notifications"
        case .saved:
            switch session.laterState.part {
            case .saved: "Filter saved messages"
            case .reminders: "Filter reminders"
            case .scheduled: "Filter scheduled messages"
            }
        case .workspace, .search: "Filter channels"
        }
    }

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

    private func filterMenu(_ help: String, isFiltering: Bool, @ViewBuilder content: () -> some View) -> some View {
        Menu(
            "Filter", systemImage: isFiltering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
            content: content
        )
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(help)
    }

    @ViewBuilder private var accessory: some View {
        @Bindable var session = session
        switch session.area {
        case .directMessages:
            Button("New Message", systemImage: "plus") { session.openForm = .newMessage }
                .help("New message (⌘N)")
                .popover(isPresented: session.isShowing(.newMessage)) {
                    PersonPicker(session: session) { session.openForm = nil }
                }
                .onDisappear { session.isShowing(.newMessage).wrappedValue = false }
        case .threads:
            // Filled while it hides something. "Other" has no unread threads to pick from.
            let isFiltering = session.threadUnreadOnly && session.threadScope == .mine
            filterMenu("Filter threads", isFiltering: isFiltering) {
                Toggle("Unread only", isOn: $session.threadUnreadOnly)
                    .disabled(session.threadScope == .other)
            }
        case .notifications:
            Button("Mark All as Read", systemImage: "checkmark.circle", action: session.markAllNotificationsRead)
                .help("Mark all as read")
                .disabled(session.unreadNotificationCount == 0)
            filterMenu("Filter notifications", isFiltering: session.notificationUnreadOnly) {
                Toggle("Unread only", isOn: $session.notificationUnreadOnly)
            }
        case .workspace(let id):
            NewChannelButton(session: session, workspace: id).id(id)
        case .saved, .search:
            EmptyView()
        }
    }

    @ViewBuilder private var list: some View {
        switch session.area {
        case .search: SearchList(session: session)
        case .directMessages: DirectMessageList(session: session, query: query)
        case .workspace(let id): ChannelList(session: session, workspace: id, query: query)
        case .threads: ThreadList(session: session)
        case .notifications: NotificationList(session: session, query: query)
        case .saved: LaterList(session: session, query: query)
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
            .listRowBackground(Group {
                if isSelected {
                    // No shadow: the list cuts it off at the edge of the row.
                    shape.fill(Theme.selected).overlay { shape.strokeBorder(Theme.border) }.padding(.horizontal, 8)
                } else {
                    RowHover(radius: 10)
                }
            })
            .listRowSeparator(.hidden)
    }
}

/// The header of a group of rows, the same in both columns.
struct SectionTitle: View {
    let title: String
    /// For a group that folds: whether it is open.
    var isOpen: Bool?

    var body: some View {
        HStack(spacing: 4) {
            // One symbol that turns, so that the turn can be animated.
            if let isOpen { Image(systemName: "chevron.right").rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 10) }
            Text(title)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
        .accessibilityAddTraits(.isHeader)
    }
}

/// The quiet fill of a row under the pointer. An AppKit view: SwiftUI's `onHover` does not notice that a
/// list scrolled under a pointer that rests.
struct RowHover: NSViewRepresentable {
    let radius: CGFloat

    func makeNSView(context: Context) -> RowHoverView { RowHoverView(radius: radius) }
    func updateNSView(_ view: RowHoverView, context: Context) {}
}

final class RowHoverView: NSView {
    private let radius: CGFloat
    private(set) var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
    /// Where the pointer is, in window coordinates. The self-test puts its own here.
    static var pointer: (NSWindow) -> NSPoint? = { NSApp.isActive ? $0.mouseLocationOutsideOfEventStream : nil }

    init(radius: CGFloat) {
        self.radius = radius
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("no nib") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func layout() { super.layout(); refresh() }
    override func updateTrackingAreas() { super.updateTrackingAreas(); refresh() }

    override func viewDidMoveToWindow() {
        NotificationCenter.default.removeObserver(self)
        isHovered = false
        guard window != nil, let clip = enclosingScrollView?.contentView else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSView.boundsDidChangeNotification, object: clip)
    }

    /// Asks where the pointer is, for when the row moved and the pointer did not.
    @objc func refresh() {
        isHovered = window.flatMap(Self.pointer).map { visibleRect.contains(convert($0, from: nil)) } ?? false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered else { return }
        NSColor.textColor.withAlphaComponent(0.05).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 0), xRadius: radius, yRadius: radius).fill()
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
    // Kept apart from the state below: a change to stored values does not carry its animation.
    @SceneStorage("showsNotJoined") private var keptShowsNotJoined = false
    @ViewState private var showsNotJoined = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let sections = sections
        List(selection: selectionBinding(session)) {
            // Headers as plain rows: a list's own header draws a line across the column.
            ForEach(sections) { section in
                if section.kind == .notJoined {
                    Button {
                        withAnimation(Self.foldMotion(isClick: isClick, reduceMotion: reduceMotion)) { showsNotJoined.toggle() }
                        keptShowsNotJoined = showsNotJoined
                    } label: {
                        header(section.title, isOpen: showsNotJoined)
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
        .onAppear { showsNotJoined = keptShowsNotJoined }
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

    /// For the mouse only, and not with Reduce Motion: rows that slide are movement.
    static func foldMotion(isClick: Bool, reduceMotion: Bool) -> Animation? {
        isClick && !reduceMotion ? .swift(0.18) : nil
    }

    private func header(_ title: String, isOpen: Bool? = nil, isFirst: Bool = false) -> some View {
        // Under the search field there is room already.
        SectionTitle(title: title, isOpen: isOpen).padding(.top, isFirst ? 0 : 8)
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
            if session.isRecording(channel.id) {
                Image(systemName: "mic.fill").foregroundStyle(.red)
            } else if mentions > 0 {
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
        if session.isRecording(channel.id) { parts.append("recording a voice note") }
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
        if session.hasDraft(channel.id) { return "Draft: \(session.draftPreview(channel.id))" }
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
                    if session.isRecording(channel.id) {
                        Image(systemName: "mic.fill").font(.caption).foregroundStyle(.red)
                    } else if unread > 0 {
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
            [session.title(of: channel), isOnline ? "online" : nil, unread > 0 ? "\(unread) unread" : nil,
             session.isRecording(channel.id) ? "recording a voice note" : nil, preview, time]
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
            .disabled(!session.canMarkAsRead(channel.id))
        if session.canBeFavourite(channel) {
            Button(session.pinnedIDs.contains(channel.id) ? "Remove from Favourites" : "Add to Favourites") {
                session.toggleFavourite(channel.id)
            }
        }
        if channel.isMember {
            Button(Session.muteTitle(channel)) { session.setMuted(channel.id, !channel.isMuted) }
        }
        if !channel.isDirectMessage {
            Button("Channel Details…") { session.showDetails(of: channel.id) }
        }
        Button("Pinned Messages…") { session.showPinned(in: channel.id) }
            .disabled(channel.pinnedMessageIDs.isEmpty)
        Button("Copy Link") { session.copyLink(to: channel) }
        Button("Open in Browser") { session.openInBrowser(channel: channel) }
        if session.canLeave(channel) {
            Divider()
            Button("Leave Channel…") { session.channelToLeave = channel }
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
