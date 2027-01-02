import AppKit
import RavenKit

/// What column 1 selects.
enum Area: Hashable {
    case search, directMessages, threads, notifications, saved
    case workspace(String)

    /// For the launch after the next one.
    var key: String {
        switch self {
        case .search: "search"
        case .directMessages: "dms"
        case .threads: "threads"
        case .notifications: "notifications"
        case .saved: "saved"
        case .workspace(let id): "workspace:\(id)"
        }
    }

    init?(key: String) {
        switch key {
        case "search": self = .search
        case "dms": self = .directMessages
        case "threads": self = .threads
        case "notifications": self = .notifications
        case "saved": self = .saved
        default:
            guard key.hasPrefix("workspace:") else { return nil }
            self = .workspace(String(key.dropFirst("workspace:".count)))
        }
    }
}

extension Session {
    static let lastAreaKey = "lastArea"

    // MARK: Areas

    /// The user's workspaces, and any other that one of their channels names.
    var workspaceList: [Workspace] {
        let named = Set(channels.values.filter { !$0.isDirectMessage && ($0.isMember || $0.kind == .open) }.map { $0.workspace ?? "" })
        let missing = named.subtracting((workspaces + joinableWorkspaces).map(\.id)).sorted()
        return workspaces + missing.map { Workspace(id: $0, name: $0.isEmpty ? "Channels" : $0) }
    }

    func areaOf(_ channel: Channel) -> Area {
        channel.isDirectMessage ? .directMessages : .workspace(channel.workspace ?? "")
    }

    /// As column 2 shows them.
    func sections(of workspace: String) -> [SidebarSection] {
        sections(of: workspace, held: unreadHolds.filter { $0.key == selectedID })
    }

    private func sections(of workspace: String, held: [String: SidebarHold]) -> [SidebarSection] {
        let profile = account.profile
        let monthAgo = profile.onlyRecentChannels
            ? String(ServerTime.string(from: .now - 30 * 24 * 3600, in: site.timeZone).prefix(10)) : nil
        let listing = ChannelListing(
            onlyJoined: profile.onlyJoinedChannels, since: monthAgo,
            byName: profile.sortsByName, open: selectedID,
            // Not while stepping has held others: its row was counted without them.
            place: held.keys.allSatisfy { $0 == selectedID } ? openPlace : nil)
        return ChatLogic.sections(
            Array(channels.values), workspace: workspace, pinned: pinnedIDs, unread: unread, mentions: mentions, held: held,
            listing: listing
        ) { channelNames[$0.id] ?? $0.name }
    }

    /// Notes the row of the open channel, for a list sorted by activity.
    func keepPlace() {
        openPlace = nil
        guard let id = selectedID, let channel = channels[id], !channel.isDirectMessage else { return }
        for section in sections(of: channel.workspace ?? "") {
            if let index = section.channels.firstIndex(where: { $0.id == id }) {
                openPlace = SidebarPlace(kind: section.kind, index: index)
            }
        }
    }

    /// The open channel stays where it was when I opened it, in Unread or out of it.
    func holdUnread() {
        guard let id = selectedID, let channel = channels[id] else { return }
        let now: SidebarHold = mentions[id]?.isEmpty == false ? .mentioned
            : ChatLogic.isUnread(channel, unread: unread, mentions: mentions) ? .unread : .outside
        // Inside Unread a first mention still moves it up.
        let next = unreadHolds[id].map { $0 == .outside ? $0 : max($0, now) } ?? now
        if unreadHolds[id] != next { unreadHolds[id] = next }
    }

    /// I went to another conversation or area: what was held goes where it belongs.
    func releaseUnread() {
        unreadHolds = [:]
        holdUnread()
        keepPlace()
    }

    var directMessages: [Channel] { ChatLogic.directMessages(Array(channels.values)) }

    /// The rows of column 2 that ⌃Tab and ⌃⇧Tab step through.
    private var steppableIDs: [String] {
        switch area {
        case .directMessages: directMessages.map(\.id)
        // What I stepped past counts as still in Unread here, or ⌃Tab would come to it again further down.
        // ponytail: it keeps that place until a click or another area, also through a long pause.
        case .workspace(let id):
            sections(of: id, held: unreadHolds).filter { $0.kind != .notJoined }.flatMap(\.channels).map(\.id)
        case .threads: threadList.items.map(\.id)
        case .notifications: shownNotificationList.items.map(\.id)
        case .saved: laterRowIDs
        case .search: searchLoader.items.map(\.id)
        }
    }

    func selectNeighbor(_ step: Int) {
        let ids = steppableIDs
        guard !ids.isEmpty else { return }
        let id = currentRowID.flatMap(ids.firstIndex).map { ids[min(max($0 + step, 0), ids.count - 1)] } ?? ids[0]
        goToRow(id)
    }

    /// The next conversation with something unread in column 2's list, round the end. Nil when no other one is, and in
    /// the areas whose rows are not conversations.
    /// ponytail: of the threads only the loaded pages.
    func unreadNeighbor(_ step: Int) -> String? {
        let isUnread: (String) -> Bool
        switch area {
        case .directMessages, .workspace:
            isUnread = { id in
                self.channels[id].map { ChatLogic.isUnread($0, unread: self.unread, mentions: self.mentions) } == true
            }
        case .threads: isUnread = { self.unreadThreads[$0] != nil }
        case .notifications, .saved, .search: return nil
        }
        let ids = steppableIDs, current = currentRowID
        guard !ids.isEmpty else { return nil }
        // With nothing of the list open, from before its top or after its end.
        let start = current.flatMap(ids.firstIndex) ?? (step > 0 ? -1 : ids.count)
        return (1...ids.count).lazy
            .map { ids[((start + step * $0) % ids.count + ids.count) % ids.count] }
            .first { $0 != current && isUnread($0) }
    }

    func selectUnreadNeighbor(_ step: Int) {
        if let id = unreadNeighbor(step) { goToRow(id) }
    }

    private var currentRowID: String? {
        switch area {
        case .directMessages, .workspace: selectedID
        case .threads: thread?.id
        case .notifications, .saved, .search: openedRow
        }
    }

    private func goToRow(_ id: String) {
        switch area {
        case .directMessages, .workspace:
            let passed = unreadHolds.filter { $0.value != .outside }
            select(id)
            unreadHolds.merge(passed) { max($0, $1) }
        case .threads: threadList.items.first { $0.id == id }.map { openFromList($0) }
        case .notifications: shownNotificationList.items.first { $0.id == id }.map { open($0) }
        case .saved: openLaterRow(id)
        case .search: searchLoader.items.first { $0.id == id }.map { open($0) }
        }
    }

    /// A click in column 1.
    func show(_ area: Area, focus: Bool = true) {
        guard area != self.area else { return }
        if area == .search { areaBeforeSearch = self.area }
        self.area = area
        openedRow = nil
        switch area {
        case .directMessages, .workspace: restoreConversation(focus: focus)
        case .threads:
            closeConversation()
            threadList.reload()
        // Column 3 stays until a row is picked.
        case .notifications: reloadNotifications()
        case .saved:
            savedList.reload()
            loadLater()
        case .search:
            if focus { searchFocusCount += 1 }
            if !searchLoader.isLoaded && !searchLoader.isLoading && !currentSearchQuery.isEmpty {
                runSearchNow()
            }
        }
    }

    /// Selects the conversation in the area it belongs to.
    func go(to id: String) {
        guard let channel = channels[id] else { return show(notice: "You don't have access to this channel.") }
        area = areaOf(channel)
        openedRow = nil
        select(id)
    }

    /// Settings decides whether coming to an area, or starting, opens a conversation there.
    private func opensByItself(_ area: Area) -> Bool {
        area == .directMessages ? account.profile.opensDirectMessage : account.profile.opensChannel
    }

    /// The top of the list. In a workspace the first channel with nothing waiting: coming there must not read one.
    private var firstToOpen: String? {
        let ids = steppableIDs
        guard case .workspace = area else { return ids.first }
        return ids.first { unread[$0, default: 0] == 0 && mentions[$0]?.isEmpty != false } ?? ids.first
    }

    /// The conversation last open here, or the top of the list. With that off, only the one that is still open.
    private func restoreConversation(focus: Bool = true) {
        let known = { (id: String?) in id.flatMap { id in self.channels[id].map { self.areaOf($0) == self.area } == true ? id : nil } }
        let opens = opensByItself(area)
        if let id = (opens ? known(lastSelected[area]) : nil) ?? known(selectedID) ?? (opens ? firstToOpen : nil) {
            closeThread()
            select(id, focus: focus)
        } else {
            closeConversation()
        }
    }

    /// At the start: the area and conversation of the last launch.
    func restoreSelection() {
        let defaults = isTestRun ? nil : UserDefaults.standard
        let last = defaults?.string(forKey: Self.lastChannelKey).flatMap { channels[$0] }
        let stored = defaults?.string(forKey: Self.lastAreaKey).flatMap(Area.init(key:))
        if let last { lastSelected[areaOf(last)] = last.id }
        let first = workspaceList.first.map { Area.workspace($0.id) } ?? .directMessages
        switch stored ?? last.map(areaOf) ?? first {
        case .threads: area = .threads
        case .notifications, .saved, .search:
            area = stored ?? first
            if let last, opensByItself(areaOf(last)) { select(last.id) }
        case .workspace(let id) where !workspaceList.contains { $0.id == id }:
            area = first
            restoreConversation()
        case let found:
            area = found
            restoreConversation()
        }
    }

    func rememberArea() {
        if !isTestRun { UserDefaults.standard.set(area.key, forKey: Self.lastAreaKey) }
    }

    func loadWorkspaces() async {
        let revision = workspaceRevision
        guard let found = try? await client.workspaces(), !isStopped, revision == workspaceRevision else { return }
        if workspaces != found.joined { workspaces = found.joined }
        if joinableWorkspaces != found.joinable { joinableWorkspaces = found.joinable }
    }

    /// Only some roles may make a workspace, so the server is asked. Anything but a yes hides the button.
    func loadWorkspaceRight() async {
        let may = (try? await client.canCreateWorkspace()) ?? false
        if !isStopped { canCreateWorkspaces = may }
    }

    /// A workspace I have just joined or made. Said here too, so that it can be shown even if the reload fails.
    func add(_ workspace: Workspace) async {
        workspaceRevision += 1
        joinableWorkspaces.removeAll { $0.id == workspace.id }
        if !workspaces.contains(where: { $0.id == workspace.id }) { workspaces.append(workspace) }
        await loadWorkspaces()
        await refreshChannels()
    }

    func refreshPinned() async {
        let revision = pinnedRevision
        guard let found = try? await client.pinnedChannelIDs(), !isStopped, revision == pinnedRevision else { return }
        if pinnedIDs != found { pinnedIDs = found }
    }

    /// Joins a public workspace and shows it.
    func join(_ workspace: Workspace) {
        guard busyIDs.insert(workspace.id).inserted else { return }
        Task {
            defer { busyIDs.remove(workspace.id) }
            do {
                try await client.joinWorkspace(workspace.id)
            } catch {
                guard !isStopped else { return }
                show(notice: "Couldn't join \(workspace.name). \(error.userText)")
                // It may be that the list was out of date.
                return await loadWorkspaces()
            }
            guard !isStopped else { return }
            await add(workspace)
            guard !isStopped else { return }
            show(.workspace(workspace.id))
        }
    }

    /// What the columns show besides channels and messages. Also after a reconnect.
    /// `Session.open` already fetches workspaces and favourites, so initial startup skips repeating them.
    func refreshExtras(includeAccount: Bool = true) {
        if includeAccount {
            Task { await loadWorkspaces() }
            Task { await refreshPinned() }
        }
        Task { await loadWorkspaceRight() }
        Task { await loadRecap() }
        refetchUnreadThreads(after: .zero)
        refreshPresence()
        loadLater()
        reloadNotifications()
        if threadList.isLoaded || area == .threads { threadList.reload() }
        if savedList.isLoaded || area == .saved { savedList.reload() }
        // Read again when a row or a header asks.
        memberIDs = [:]
        if let selectedID { loadMembers(selectedID) }
        requestedSummaries = []
        for id in visibleIDs {
            for message in windows[id]?.items.map(\.message) ?? [] where message.isThread { loadSummary(message.id) }
        }
        if let thread { loadSummary(thread.id) }
    }

    /// Typed but not sent, in a conversation that is not on screen.
    func hasDraft(_ id: String) -> Bool {
        id != selectedID && draftIDs.contains(id)
    }

    /// Preview text of a saved draft that is not open in a composer.
    func draftPreview(_ id: String) -> String {
        inactiveDraftText[id] ?? ""
    }

    // MARK: Counts

    var directMessageCount: Int {
        unread.reduce(0) { sum, entry in
            channels[entry.key].map { $0.isDirectMessage && !$0.isMuted } == true ? sum + entry.value : sum
        }
    }

    var unreadThreadCount: Int { unreadThreads.count }

    /// ponytail: of the newest page only. The server has no count of its own.
    var unreadNotificationCount: Int { notificationList.items.count { !$0.isRead } }

    func mentionCount(in workspace: String) -> Int {
        mentions.reduce(0) { sum, entry in
            let channel = channels[entry.key]
            return channel?.isDirectMessage == false && (channel?.workspace ?? "") == workspace ? sum + entry.value.count : sum
        }
    }

    // MARK: Members

    func loadMembers(_ id: String) {
        guard channels[id]?.isDirectMessage == false, memberIDs[id] == nil else { return }
        memberIDs[id] = []
        Task {
            let found = try? await client.memberIDs(of: id)
            guard !isStopped else { return }
            memberIDs[id] = found
        }
    }

    /// True when the composer gives way to a Join button.
    func mustJoin(_ id: String) -> Bool {
        func isForeign(_ channel: Channel) -> Bool { !channel.isMember && !channel.isDirectMessage && channel.kind != .open }
        if let channel = channels[id] { return isForeign(channel) }
        // A thread. Its own members say it best; until they are known, the parent does.
        if let summary = threadSummaries[id] { return !summary.memberIDs.contains(me.id) }
        return parentID(ofThread: id).flatMap { channels[$0] }.map(isForeign) ?? false
    }

    func join(_ id: String) {
        change(id, "Couldn't join.") { try await self.client.join(id) } then: {
            if self.channels[id] != nil {
                self.channels[id]?.isMember = true
                await self.refreshChannels()
                self.memberIDs[id] = nil
                self.loadMembers(id)
            } else {
                if self.threadSummaries[id]?.memberIDs.contains(self.me.id) == false {
                    self.threadSummaries[id]?.memberIDs.append(self.me.id)
                }
                self.loadSummary(id)
                if self.threadList.isLoaded { self.threadList.reload() }
            }
            self.focusComposer(id)
        }
    }

    func leave(_ id: String) {
        change(id, "Couldn't leave.") { try await self.client.leave(id) } then: {
            self.forgetUnread(id)
            if let channel = self.channels[id] {
                self.pinnedRevision += 1
                self.pinnedIDs.remove(id)
                self.memberIDs[id] = nil
                // A private channel is gone with the membership. It is not one to join again.
                if channel.kind == .private {
                    self.setChannels(self.channels.values.filter { $0.id != id })
                } else {
                    self.channels[id]?.isMember = false
                }
                await self.refreshChannels()
            } else {
                // An answer on its way still counts me in.
                self.summaryRevisions[id, default: 0] += 1
                self.threadSummaries[id]?.memberIDs.removeAll { $0 == self.me.id }
                if self.thread?.id == id { self.closeThread() }
                if self.threadScope == .mine { self.threadList.items.removeAll { $0.id == id } }
            }
        }
    }

    /// Not optimistic, as on the web: the row changes once the server has it.
    func setMuted(_ id: String, _ muted: Bool) {
        change(id, muted ? "Couldn't mute." : "Couldn't unmute.") {
            try await self.client.setMuted(muted, channelID: id)
        } then: {
            self.muteRevision += 1
            self.channels[id]?.isMuted = muted
        }
    }

    /// One change on the server at a time for each id, with a notice when it fails.
    /// Adds the channel to Favourites or takes it out. Shown at once, and put back when the server says no.
    func toggleFavourite(_ id: String) {
        guard busyIDs.insert(id).inserted else { return }
        let was = pinnedIDs.contains(id)
        pinnedRevision += 1
        if was { pinnedIDs.remove(id) } else { pinnedIDs.insert(id) }
        Task {
            defer { busyIDs.remove(id) }
            do {
                let pinned = try await client.togglePinnedChannel(id)
                if !isStopped {
                    pinnedRevision += 1
                    if pinnedIDs != pinned { pinnedIDs = pinned }
                }
            } catch {
                pinnedRevision += 1
                if was { pinnedIDs.insert(id) } else { pinnedIDs.remove(id) }
                show(notice: "Couldn't change Favourites. \(error.userText)")
            }
        }
    }

    private func change(
        _ id: String, _ failure: String, _ request: @escaping () async throws -> Void, then: @escaping () async -> Void
    ) {
        guard busyIDs.insert(id).inserted else { return }
        Task {
            defer { busyIDs.remove(id) }
            do {
                try await request()
                if !isStopped { await then() }
            } catch {
                show(notice: "\(failure) \(error.userText)")
            }
        }
    }

    func startDirectMessage(with userID: String) {
        Task {
            do {
                let id = try await client.openDirectMessage(with: userID)
                if channels[id] == nil { await refreshChannels() }
                if !isStopped { go(to: id) }
            } catch {
                show(notice: "Couldn't start the conversation. \(error.userText)")
            }
        }
    }

    /// Up to the newest message, without opening the conversation.
    func markAsRead(_ id: String) {
        let newest = max(windows[id]?.newestAt ?? "", channels[id]?.lastMessageAt ?? "")
        guard !newest.isEmpty else { return }
        advanceReadPosition(id, to: newest)
        if let seen = mentions.removeValue(forKey: id) {
            markMentionsRead(seen)
            markListedRead(seen)
        }
        notifier.clear(channelID: id)
    }

    func copyLink(to channel: Channel) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(client.webURL(channel: channel).absoluteString, forType: .string)
    }

    func openInBrowser(channel: Channel) { NSWorkspace.shared.open(client.webURL(channel: channel)) }
}
