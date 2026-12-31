import AppKit
import Observation
import OSLog
import RavenKit

/// Everything that belongs to one login. Logging out drops the whole object, so late answers land nowhere.
@Observable
final class Session {
    struct Draft {
        var text = ""
        var replyTo: Message?
    }

    /// A thread shown beside the selected channel. Its id is a channel id and also the id of its first message.
    struct OpenThread {
        var id: String
        var root: Message?
        /// Nil when the thread was opened from a notification, which does not name the parent.
        var parentID: String?
    }

    let credentials: Credentials
    let site: SiteInfo
    let me: User
    private(set) var users: [String: User]
    private(set) var channels: [String: Channel] = [:] {
        didSet {
            channelNames = channels.mapValues { title(of: $0) }
            sections = ChatLogic.sections(Array(channels.values)) { channelNames[$0.id] ?? $0.name }
            updateBadge()
        }
    }
    private(set) var channelNames: [String: String] = [:]
    private(set) var sections: [SidebarSection] = []
    private(set) var unread: [String: Int] { didSet { updateBadge() } }
    /// Unread mentions by channel or thread id.
    private(set) var mentions: [String: Set<String>] = [:] { didSet { updateBadge() } }

    private(set) var selectedID: String?
    private(set) var thread: OpenThread?
    /// The "New" divider by conversation. Stays in place while the conversation is open.
    private(set) var firstUnreadIDs: [String: String] = [:]
    private(set) var windows: [String: ChannelWindow] = [:]
    private(set) var outbox: [String: [PendingSend]] = [:]
    var drafts: [String: Draft] = [:]

    /// Offline for long enough to tell the user.
    private(set) var isOffline = false
    /// Why the server refused the live connection.
    private(set) var rejection: String?
    /// A short message about something that failed, gone after a few seconds.
    private(set) var notice: String?
    var isSwitcherShown = false { didSet { if !isSwitcherShown { focusComposer(activeComposerID) } } }
    /// A change moves the keyboard focus to the composer of `id`.
    private(set) var composerFocus = (id: String?.none, count: 0)
    /// The composer that had the keyboard focus, or was asked to take it, last.
    @ObservationIgnored var lastComposerID: String?

    /// The main window is in front and has the user's attention.
    var isWindowActive = false {
        didSet {
            guard oldValue != isWindowActive else { return }
            if isWindowActive {
                // The transcript can notice the change before this session does.
                for (id, message) in visibleWhileInactive where visibleIDs.contains(id) { didSee(message) }
                visibleWhileInactive = [:]
            } else {
                flushReads()
                dividerCanMove = Set(visibleIDs.filter { unread[$0] == nil })
            }
        }
    }

    /// The conversations on screen: the channel, and the thread beside it.
    var visibleIDs: [String] { [selectedID, thread?.id].compactMap { $0 } }
    /// The last focused composer, as long as it is still on screen.
    var activeComposerID: String? { lastComposerID.flatMap { visibleIDs.contains($0) ? $0 : nil } ?? visibleIDs.first }
    var selectedChannel: Channel? { selectedID.flatMap { channels[$0] } }

    @ObservationIgnored let client: RavenClient
    @ObservationIgnored let notifier: Notifier
    @ObservationIgnored private var connection: RealtimeConnection?
    @ObservationIgnored private var connectionWork: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var timers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private(set) var isStopped = false
    /// Keeps App Nap from delaying messages while the window is closed.
    @ObservationIgnored private var activity: (any NSObjectProtocol)?

    /// Channels with live updates, most recently opened first.
    @ObservationIgnored private var warmIDs: [String] = []
    @ObservationIgnored private var lastCatchUp: [String: ContinuousClock.Instant] = [:]
    /// Furthest position the user has read, and the part of it the server does not know yet.
    @ObservationIgnored private var readUpTo: [String: String] = [:]
    @ObservationIgnored private var unsentReads: [String: String] = [:]
    /// Mentions this app has shown that the server does not know are read.
    @ObservationIgnored private var unsentMentionReads: Set<String> = []
    @ObservationIgnored private var isSendingMentionReads = false
    @ObservationIgnored private var visibleWhileInactive: [String: Message] = [:]
    /// Goes up with every local change of `unread`, so a count fetched before the change is thrown away.
    @ObservationIgnored private var unreadRevision = 0
    @ObservationIgnored private var dividerCanMove: Set<String> = []
    @ObservationIgnored private var sendingIDs: Set<String> = []
    /// My own live messages that came in while a send was running. One of them may be that send.
    @ObservationIgnored private var heldEchoes: [String: [Message]] = [:]
    /// Server messages that already belong to a local send.
    @ObservationIgnored private var claimedIDs: Set<String> = []
    /// Ids that a refetch did not explain. Asking again for each event would flood the server.
    @ObservationIgnored private var unknownIDs: Set<String> = []

    private static let warmLimit = 10
    private static let pageLimit = 4
    /// How long the transcript gets to show a new message at the bottom before it counts as unread.
    private static let timeToSee = Duration.seconds(1)
    static let lastChannelKey = "lastChannel"

    init(
        credentials: Credentials, site: SiteInfo, me: User, users: [User], channels: [Channel],
        unread: [String: Int], mentions: [String: [String: String]] = [:], notifier: Notifier
    ) {
        self.credentials = credentials
        self.site = site
        self.me = me
        self.users = Dictionary(users.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        self.unread = unread
        self.notifier = notifier
        client = RavenClient(credentials: credentials)
        setChannels(channels)
        addMentions(mentions)
    }

    static func open(_ credentials: Credentials, notifier: Notifier) async throws -> Session {
        let client = RavenClient(credentials: credentials)
        async let site = RavenClient.siteInfo(for: credentials.siteURL)
        async let me = client.currentUser()
        async let users = client.users()
        async let channels = client.channels()
        async let unread = client.unreadCounts()
        // Older Raven versions do not have it.
        async let mentions = try? client.unreadMentions()
        // The site comes first: its error says more than the failed calls that follow from it.
        return try await Session(
            credentials: credentials, site: site, me: me, users: users, channels: channels,
            unread: unread, mentions: mentions ?? [:], notifier: notifier
        )
    }

    func start() {
        updateBadge()
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Receiving messages")
        connect()
        let last = TestMode.isOn ? nil : UserDefaults.standard.string(forKey: Self.lastChannelKey)
        if let id = last.flatMap({ channels[$0]?.id }) ?? sections.first?.channels.first?.id { select(id) }
    }

    /// Ends the login for good.
    func stop() {
        isStopped = true
        eventsTask?.cancel()
        timers.values.forEach { $0.cancel() }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        tellConnection { await $0.stop() }
    }

    // MARK: Names

    func name(of userID: String) -> String { users[userID]?.fullName ?? "Someone" }

    func title(of channel: Channel) -> String {
        guard channel.isDirectMessage else { return channel.name }
        guard let peerID = channel.peerID, let peer = users[peerID] else { return channel.name }
        return peerID == me.id ? "\(peer.fullName) (you)" : peer.fullName
    }

    // MARK: Connection

    func reconnectNow() { tellConnection { await $0.reconnectNow() } }

    /// Tries again after the server refused the connection.
    func retryConnection() {
        rejection = nil
        noteDisconnected()
        tellConnection { await $0.start() }
    }

    private func connect() {
        let connection = RealtimeConnection(credentials: credentials, siteName: site.siteName)
        self.connection = connection
        eventsTask = Task { [weak self] in
            for await event in connection.events { self?.handle(event) }
        }
        noteDisconnected()
        tellConnection { await $0.start() }
    }

    /// Runs one after another: a subscribe must not overtake an unsubscribe.
    private func tellConnection(_ work: @escaping (RealtimeConnection) async -> Void) {
        guard let connection else { return }
        connectionWork = Task { [connectionWork] in
            await connectionWork?.value
            await work(connection)
        }
    }

    private func noteDisconnected() {
        guard timers["offline"] == nil else { return }
        later("offline", after: .seconds(2)) { self.isOffline = true }
    }

    func handle(_ event: RealtimeEvent) {
        guard !isStopped else { return }
        switch event {
        case .connected:
            // Also after the first connect: events between the first fetch and now went nowhere.
            cancelTimer("offline")
            isOffline = false
            for id in warmIDs where !visibleIDs.contains(id) { evict(id) }
            visibleIDs.forEach(load)
            // Channels first: a mention in a channel joined while away counts only when the channel is known.
            Task {
                await refreshChannels()
                refetchUnread(after: .zero)
            }
            flushReads()
        case .disconnected:
            noteDisconnected()
        case .rejected(let reason):
            cancelTimer("offline")
            isOffline = false
            rejection = reason
        case .messageCreated(let message):
            receive(message)
        case .messageEdited(let edit):
            windows[edit.channelID]?.apply(event)
        case .reactionsChanged(let channelID, _, _):
            windows[channelID]?.apply(event)
        case .messageDeleted(let channelID, let messageID):
            windows[channelID]?.apply(event)
            forgetMention(messageID)
        case .mentionRemoved(let messageID):
            forgetMention(messageID)
        case .channelActivity(let activity):
            receive(activity)
        case .mentioned(let channelID, let messageID):
            Task { await receiveMention(messageID, in: channelID) }
        case .channelListChanged:
            unknownIDs = []
            refetchChannels(after: .milliseconds(500))
        }
    }

    // MARK: Channels and unread counts

    private func setChannels(_ list: [Channel]) {
        channels = Dictionary(list.map { fetched in
            var channel = fetched
            // Live activity can be newer than the answer.
            if let old = channels[channel.id], (old.lastMessageAt ?? "") > (channel.lastMessageAt ?? "") {
                channel.lastMessageAt = old.lastMessageAt
                channel.lastMessagePreview = old.lastMessagePreview
            }
            return (channel.id, channel)
        }, uniquingKeysWith: { $1 })
        if let selectedID, channels[selectedID] == nil {
            evict(selectedID)
            self.selectedID = nil
            if thread?.parentID == selectedID { thread = nil }
        }
    }

    private func refetchChannels(after delay: Duration) {
        later("channels", after: delay) { Task { await self.refreshChannels() } }
    }

    private func refreshChannels() async {
        guard let list = try? await client.channels(), !isStopped else { return }
        setChannels(list)
    }

    private func refetchUnread(after delay: Duration = .milliseconds(500)) {
        later("unread", after: delay) { Task { await self.refreshUnread() } }
    }

    private func refreshUnread() async {
        let revision = unreadRevision
        let known = mentions
        async let missed = try? client.unreadMentions()
        guard let counts = try? await client.unreadCounts(), !isStopped else { return }
        let mentioned = await missed
        guard !isStopped else { return }
        guard revision == unreadRevision else { return refetchUnread() }
        // The server is behind for channels whose read position is still on its way.
        var merged = counts.filter { unsentReads[$0.key] == nil && $0.value > 0 }
        for id in unsentReads.keys { merged[id] = unread[id] }
        for id in unread.keys where merged[id] == nil {
            mentions[id] = nil
            notifier.clear(channelID: id)
        }
        unread = merged
        guard let mentioned else { return }
        // Deleted or read elsewhere while we could not hear it. A full list (100) may have left some out.
        if mentioned.values.reduce(0, { $0 + $1.count }) < 100 {
            for (id, messageIDs) in known { messageIDs.filter { mentioned[id]?[$0] == nil }.forEach(forgetMention) }
        }
        addMentions(mentioned)
    }

    /// Mentions from before the connection. The server often leaves them unread after their channel was read,
    /// so only those past the user's read position count. Threads have no unread count and are left out.
    private func addMentions(_ found: [String: [String: String]]) {
        for (id, candidates) in found where unread[id] != nil && unsentReads[id] == nil && channels[id]?.isDirectMessage == false {
            let new = candidates.filter { mentions[id]?.contains($0.key) != true && !unsentMentionReads.contains($0.key) }
            guard !new.isEmpty else { continue }
            Task {
                guard let page = try? await client.messages(in: id, limit: 1),
                      // Not read while we asked.
                      !isStopped, unread[id] != nil, unsentReads[id] == nil else { return }
                let read = max(page.lastVisit ?? "", readUpTo[id] ?? "")
                let unreadIDs = new.filter { $0.value > read }.keys
                if !unreadIDs.isEmpty { mentions[id, default: []].formUnion(unreadIDs) }
            }
        }
    }

    private func markMentionsRead(_ messageIDs: Set<String>) {
        unsentMentionReads.formUnion(messageIDs)
        sendMentionReads()
    }

    /// One request at a time: two at once collide in the server's mention table.
    private func sendMentionReads() {
        guard !isSendingMentionReads, !unsentMentionReads.isEmpty else { return }
        isSendingMentionReads = true
        Task {
            defer { isSendingMentionReads = false }
            while !unsentMentionReads.isEmpty {
                let messageIDs = unsentMentionReads
                // After an error they stay and go out with the next flush.
                guard (try? await client.markMentionsRead(messageIDs)) != nil else { return }
                unsentMentionReads.subtract(messageIDs)
            }
        }
    }

    private func setUnread(_ count: Int, for channelID: String) {
        guard count != unread[channelID] ?? 0 else { return }
        unreadRevision += 1
        unread[channelID] = count > 0 ? count : nil
    }

    /// In front of the user, who may still be scrolled up in the history.
    private func isInFront(_ channelID: String) -> Bool { isWindowActive && visibleIDs.contains(channelID) }

    private func receive(_ activity: ChannelActivity) {
        let id = activity.channelID
        if activity.kind == .newMessage, let at = activity.at { catchUp(id, to: at) }
        guard !activity.isThread else { return }
        guard var channel = channels[id] else {
            // This event also comes for private channels of other people, so ask only once per channel.
            // DMs go to their two people only. A new one must not lose its first message.
            guard unknownIDs.insert(id).inserted || activity.isDirectMessage else { return }
            Task {
                await refreshChannels()
                if channels[id] != nil { receive(activity) }
                refetchUnread()
            }
            return
        }
        switch activity.kind {
        case .newMessage:
            let isNewest = (activity.at ?? "~") > (channel.lastMessageAt ?? "")
            if isNewest { channel.lastMessageAt = activity.at ?? channel.lastMessageAt }
            if isNewest, let preview = activity.preview { channel.lastMessagePreview = preview }
        case .edited:
            if let preview = activity.preview { channel.lastMessagePreview = preview }
        case .deleted:
            channel.lastMessageAt = activity.at ?? channel.lastMessageAt
            channel.lastMessagePreview = activity.preview
        case .other:
            break
        }
        if channels[id] != channel { channels[id] = channel }

        if activity.kind != .newMessage { return refetchUnread() }
        if isInFront(id) {
            later("see \(id) \(activity.at ?? "")", after: Self.timeToSee) { self.countUnseen(activity, wasInFront: true) }
        } else {
            countUnseen(activity, wasInFront: false)
        }
    }

    private func countUnseen(_ activity: ChannelActivity, wasInFront: Bool) {
        let id = activity.channelID
        guard let channel = channels[id],
              ChatLogic.addsUnread(activity, channel: channel, me: me.id, readUpTo: readUpTo[id]) else { return }
        let count = unread[id] ?? 0
        if wasInFront {
            // A count from the server may include the message by now, so do not simply add one.
            let below = readUpTo[id].map { ChatLogic.unread(after: $0, in: windows[id]?.items ?? [], me: me.id) } ?? 0
            setUnread(max(count, below, 1), for: id)
        } else {
            setUnread(count + 1, for: id)
        }
        if ChatLogic.notifies(activity, channel: channel, me: me.id, readUpTo: readUpTo[id]) {
            notifier.post(
                id: "\(id) \(activity.at ?? UUID().uuidString)", channelID: id,
                title: title(of: channel), body: activity.preview ?? "New message"
            )
        }
    }

    private func receiveMention(_ messageID: String, in channelID: String) async {
        if channels[channelID] == nil { await refreshChannels() }
        // A DM already notifies and counts by itself.
        guard !isStopped, channels[channelID]?.isDirectMessage != true else { return }
        // Missing from a conversation in front: deleted, or still on its way.
        var isMissing = false
        if isInFront(channelID) {
            try? await Task.sleep(for: Self.timeToSee)
            guard !isStopped else { return }
            let item = windows[channelID]?.items.last(where: { $0.message.id == messageID })
            if let item, item.message.createdAt <= (readUpTo[channelID] ?? "") { return markMentionsRead([messageID]) }
            isMissing = item == nil
        }
        mentions[channelID, default: []].insert(messageID)

        let page = try? await client.messages(in: channelID)
        let message = page?.messages.first { $0.id == messageID }
        // Read in the meantime.
        guard !isStopped, mentions[channelID]?.contains(messageID) == true, message?.authorID != me.id else { return }
        if isMissing, page != nil, message == nil { return forgetMention(messageID) }
        let place = channelNames[channelID].map { "#\($0)" } ?? "a thread"
        notifier.post(
            id: messageID, channelID: channelID,
            title: message.map { "\(name(of: $0.authorID)) in \(place)" } ?? "Mention in \(place)",
            body: message.map(\.plainText).flatMap { $0.isEmpty ? nil : $0 } ?? "You were mentioned."
        )
    }

    private func forgetMention(_ messageID: String) {
        for id in mentions.keys where mentions[id]?.remove(messageID) != nil {
            if mentions[id]?.isEmpty == true { mentions[id] = nil }
        }
        notifier.remove(id: messageID)
    }

    private func updateBadge() {
        guard !isStopped else { return }
        notifier.setBadge(ChatLogic.badge(unread: unread, mentions: mentions, channels: channels))
    }

    // MARK: Navigation

    /// Opens a channel, or a thread when the id is not a known channel.
    func open(_ id: String) {
        if channels[id] != nil { select(id) } else { showThread(OpenThread(id: id)) }
    }

    func openMentionedChannel(_ id: String) {
        if channels[id] != nil { select(id) } else { show(notice: "You don't have access to this channel.") }
    }

    func focusComposer(_ id: String?) {
        if let id { lastComposerID = id }
        composerFocus = (id, composerFocus.count + 1)
    }

    func select(_ id: String) {
        guard id != selectedID else { return focusComposer(id) }
        flushReads()
        thread = nil
        selectedID = id
        if !TestMode.isOn { UserDefaults.standard.set(id, forKey: Self.lastChannelKey) }
        show(id)
    }

    func openThread(_ root: Message) { showThread(OpenThread(id: root.id, root: root, parentID: root.channelID)) }

    func closeThread() {
        guard thread != nil else { return }
        flushReads()
        thread = nil
        focusComposer(selectedID)
    }

    /// Steps through the sidebar from top to bottom.
    func selectNeighbor(_ step: Int) {
        let ids = sections.filter { $0.kind != .notJoined }.flatMap(\.channels).map(\.id)
        guard !ids.isEmpty else { return }
        guard let index = selectedID.flatMap(ids.firstIndex) else { return select(ids[0]) }
        select(ids[min(max(index + step, 0), ids.count - 1)])
    }

    private func showThread(_ thread: OpenThread) {
        guard thread.id != self.thread?.id else { return focusComposer(thread.id) }
        flushReads()
        self.thread = thread
        show(thread.id)
    }

    /// Starts a conversation that has just come on screen.
    private func show(_ id: String) {
        if unread[id] == nil { dividerCanMove.insert(id) } else { dividerCanMove.remove(id) }
        firstUnreadIDs[id] = nil
        visibleWhileInactive[id] = nil
        // Another device may have marked it as unread since.
        readUpTo[id] = unsentReads[id]
        focusComposer(id)
        warmIDs.removeAll { $0 == id }
        warmIDs.insert(id, at: 0)
        for old in warmIDs.dropFirst(Self.warmLimit) where !visibleIDs.contains(old) { evict(old) }
        if let window = windows[id], window.error == nil {
            if window.isLoaded { placeDivider(id) }
        } else {
            tellConnection { await $0.subscribe(to: id) }
            load(id)
        }
    }

    private func placeDivider(_ id: String) {
        guard visibleIDs.contains(id), let items = windows[id]?.items else { return }
        firstUnreadIDs[id] = ChatLogic.firstUnread(in: items, count: unread[id] ?? 0, me: me.id)
    }

    // MARK: Message windows

    func items(in channelID: String) -> [TranscriptItem] {
        (windows[channelID]?.items ?? []) + (outbox[channelID] ?? []).map(\.item)
    }

    private func evict(_ id: String) {
        warmIDs.removeAll { $0 == id }
        windows[id] = nil
        tellConnection { await $0.unsubscribe(from: id) }
    }

    /// Fetches the latest messages, and older pages until they meet what is already there.
    func load(_ id: String) {
        let isFirstLoad = windows[id]?.isLoaded != true
        let loadID = windows[id, default: ChannelWindow()].beginLoad()
        // ponytail: with more than 90 unread the divider sits at the oldest loaded message.
        let limit = isFirstLoad ? min(max(30, (unread[id] ?? 0) + 10), 100) : 50
        Task {
            // Subscribe first, or a message that comes in between is missed.
            await connectionWork?.value
            do {
                let page = try await latestPages(in: id, limit: limit) { messages in
                    guard let window = windows[id], window.loadID == loadID else { return true }
                    return window.overlaps(messages)
                }
                guard windows[id]?.loadID == loadID else { return }
                windows[id]?.finishLoad(page.messages, hasOlder: page.hasOlder)
                settleSends(in: id, with: page.messages)
                noteAuthors(page.messages)
                if isFirstLoad { placeDivider(id) }
            } catch {
                guard windows[id]?.loadID == loadID else { return }
                windows[id]?.failLoad(error.userText)
                if !isFirstLoad {
                    later("load \(id)", after: .seconds(5)) { if self.visibleIDs.contains(id) { self.load(id) } }
                }
            }
        }
    }

    private func latestPages(in id: String, limit: Int, until isEnough: ([Message]) -> Bool) async throws -> MessagePage {
        var page = try await client.messages(in: id, limit: limit)
        for _ in 1..<Self.pageLimit {
            guard page.hasOlder, let oldest = page.messages.first, !isEnough(page.messages) else { break }
            let older = try await client.messages(in: id, before: oldest.id, limit: limit)
            guard !older.messages.isEmpty else { break }
            page = MessagePage(messages: older.messages + page.messages, hasOlder: older.hasOlder)
        }
        return page
    }

    func loadOlder(in id: String) {
        guard let window = windows[id], window.isLoaded, window.hasOlder, !window.isLoadingOlder,
              var anchor = window.items.first?.message.id else { return }
        windows[id]?.isLoadingOlder = true
        Task {
            do {
                var page = try await client.messages(in: id, before: anchor, limit: 50)
                // Also empty when the anchor was deleted while we were offline. Then its neighbour does not find it either.
                while page.messages.isEmpty, let next = windows[id]?.items.dropFirst().first?.message.id {
                    page = try await client.messages(in: id, before: next, limit: 50)
                    if page.messages.contains(where: { $0.id == anchor }) {
                        page = MessagePage(messages: [], hasOlder: false)
                        break
                    }
                    windows[id]?.apply(.messageDeleted(channelID: id, messageID: anchor))
                    anchor = next
                }
                windows[id]?.prepend(page, before: anchor)
                noteAuthors(page.messages)
            } catch {
                // Still near the top, the transcript would ask again at once.
                try? await Task.sleep(for: .seconds(3))
            }
            windows[id]?.isLoadingOlder = false
        }
    }

    /// A subscription takes a moment to start and has no confirmation, so a live message can be missed.
    private func catchUp(_ id: String, to createdAt: String) {
        guard warmIDs.contains(id) else { return }
        later("catch up \(id)", after: .seconds(2)) {
            guard let window = self.windows[id], window.isLoaded, window.newestAt < createdAt else { return }
            let now = ContinuousClock.now
            if let last = self.lastCatchUp[id], now - last < .seconds(10) { return }
            self.lastCatchUp[id] = now
            self.tellConnection {
                await $0.unsubscribe(from: id)
                await $0.subscribe(to: id)
            }
            self.load(id)
        }
    }

    private func receive(_ message: Message) {
        let id = message.channelID
        noteAuthors([message])
        if message.authorID == me.id, sendingIDs.contains(id) {
            heldEchoes[id, default: []].append(message)
            return
        }
        guard windows[id] != nil else { return }
        windows[id]?.apply(.messageCreated(message))
        if message.authorID == me.id {
            settleSends(in: id, with: [message])
        } else if visibleIDs.contains(id), !isWindowActive, dividerCanMove.remove(id) != nil {
            firstUnreadIDs[id] = message.id
        }
    }

    /// A colleague who joined after the start.
    private func noteAuthors(_ messages: [Message]) {
        let missing = Set(messages.map(\.authorID)).filter { users[$0] == nil }.subtracting(unknownIDs)
        guard !missing.isEmpty else { return }
        unknownIDs.formUnion(missing)
        Task {
            guard let list = try? await client.users(), !isStopped else { return }
            users = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            // Refreshes the names of DMs.
            setChannels(Array(channels.values))
        }
    }

    // MARK: Reading

    /// The only way a message gets read. The transcript calls it for the newest message on screen.
    func didSee(_ message: Message) {
        let id = message.channelID
        guard isWindowActive else {
            visibleWhileInactive[id] = message
            return
        }
        guard let window = windows[id], message.createdAt > (readUpTo[id] ?? ""),
              window.items.contains(where: { $0.message.id == message.id }) else { return }
        readUpTo[id] = message.createdAt
        setUnread(min(unread[id] ?? 0, ChatLogic.unread(after: message.createdAt, in: window.items, me: me.id)), for: id)
        if message.createdAt >= window.newestAt {
            // Older ones that were never loaded here stay unread for the browser.
            if let seen = mentions.removeValue(forKey: id) { markMentionsRead(seen.intersection(window.items.map(\.message.id))) }
            notifier.clear(channelID: id)
        }
        // The server ignores this for a channel that the user has not joined, except for an open one: that makes them a member.
        if let channel = channels[id], !channel.isMember, channel.kind != .open { return }
        unsentReads[id] = message.createdAt
        if timers["reads"] == nil { later("reads", after: .seconds(1)) { self.flushReads() } }
    }

    func flushReads() {
        cancelTimer("reads")
        sendMentionReads()
        for (id, createdAt) in unsentReads {
            Task {
                // After an error it stays in `unsentReads` and goes out with the next flush.
                guard (try? await client.markRead(id, upTo: createdAt)) != nil else { return }
                if unsentReads[id] == createdAt { unsentReads[id] = nil }
                unreadRevision += 1
            }
        }
    }

    // MARK: Sending

    /// Nil when the user can write here. Otherwise the channel they would have to join first.
    func channelToJoin(for id: String) -> Channel? {
        let channel = id == thread?.id ? thread?.parentID.flatMap { channels[$0] } : channels[id]
        guard let channel, !channel.isMember, !channel.isDirectMessage, channel.kind != .open else { return nil }
        return channel
    }

    func canSend(in id: String) -> Bool {
        guard windows[id]?.isLoaded == true, channelToJoin(for: id) == nil else { return false }
        return !(drafts[id]?.text ?? "").allSatisfy(\.isWhitespace)
    }

    func send(in id: String) {
        guard canSend(in: id), let draft = drafts[id], let window = windows[id] else { return }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = Message(
            id: "local \(UUID().uuidString)", channelID: id, authorID: me.id, html: MessageHTML.escape(text),
            plainText: text, createdAt: ServerTime.string(from: .now, in: site.timeZone),
            quote: draft.replyTo.map { .init(messageID: $0.id, authorID: $0.authorID, preview: $0.plainText) }
        )
        let item = TranscriptItem(message: message, state: .sending, id: message.id)
        outbox[id, default: []].append(PendingSend(item: item, sentAfter: window.newestAt))
        drafts[id] = nil
        sendNext(in: id)
    }

    func retry(_ item: TranscriptItem) {
        let id = item.message.channelID
        setState(.sending, of: item.id, in: id)
        sendNext(in: id)
    }

    func discard(_ item: TranscriptItem) { outbox[item.message.channelID]?.removeAll { $0.item.id == item.id } }

    var unsentCount: Int { outbox.values.reduce(0) { $0 + $1.count } }

    private func setState(_ state: TranscriptItem.SendState, of itemID: String, in id: String) {
        guard let index = outbox[id]?.firstIndex(where: { $0.item.id == itemID }) else { return }
        outbox[id]?[index].item.state = state
    }

    /// Sends the waiting messages of a channel one at a time, so they arrive in the order they were typed.
    private func sendNext(in id: String) {
        guard !sendingIDs.contains(id) else { return }
        sendingIDs.insert(id)
        Task {
            while !isStopped, let index = outbox[id]?.firstIndex(where: { $0.item.state == .sending }), let pending = outbox[id]?[index] {
                outbox[id]?[index].wasAttempted = true
                await attempt(pending, in: id)
                for echo in heldEchoes.removeValue(forKey: id) ?? [] {
                    windows[id]?.apply(.messageCreated(echo))
                    settleSends(in: id, with: [echo])
                }
            }
            sendingIDs.remove(id)
        }
    }

    private func attempt(_ pending: PendingSend, in id: String) async {
        let message = pending.item.message
        do {
            if pending.wasAttempted {
                // The first try may have reached the server although its answer did not reach us.
                let page = try await latestPages(in: id, limit: 50) { ($0.first?.createdAt ?? "") <= pending.sentAfter }
                settleSends(in: id, with: page.messages)
                guard outbox[id]?.contains(where: { $0.item.id == pending.item.id }) == true else { return }
            }
            let sent = try await client.send(html: message.html, to: id, replyingTo: message.quote?.messageID)
            confirm(pending.item.id, as: sent, in: id)
        } catch {
            setState(.failed(error.userText), of: pending.item.id, in: id)
        }
    }

    /// Turns a local send into its server message. The row keeps its id, so it does not flicker.
    private func confirm(_ itemID: String, as message: Message, in id: String) {
        claimedIDs.insert(message.id)
        let isPending = outbox[id]?.contains { $0.item.id == itemID } == true
        outbox[id]?.removeAll { $0.item.id == itemID }
        if isPending {
            windows[id]?.confirm(message, rowID: itemID)
        } else {
            windows[id]?.apply(.messageCreated(message))
        }
    }

    private func settleSends(in id: String, with messages: [Message]) {
        for pending in outbox[id] ?? [] {
            if let message = pending.match(in: messages, claimed: claimedIDs) {
                confirm(pending.item.id, as: message, in: id)
            }
        }
    }

    // MARK: Other actions

    func reply(to message: Message) {
        drafts[message.channelID, default: Draft()].replyTo = message
        focusComposer(message.channelID)
    }

    func react(to message: Message, with emoji: String) {
        Task {
            do {
                // A custom emoji also needs its name, which only the reaction on the message knows.
                if let reaction = message.reactions.first(where: { $0.key == emoji || $0.value == emoji }) {
                    try await client.toggleReaction(reaction, on: message.id)
                } else {
                    try await client.toggleReaction(emoji, on: message.id)
                }
            } catch {
                show(notice: "Couldn't react. \(error.userText)")
            }
        }
    }

    func webURL(for message: Message? = nil) -> URL? {
        // A thread has no page of its own here: show its first message in the parent channel.
        guard let thread, thread.id == message?.channelID else {
            return selectedChannel.map { client.webURL(channel: $0, messageID: message?.id) }
        }
        // A notification does not name the parent. A loaded channel with the first message does.
        let parentID = thread.parentID ?? windows.first { $0.value.items.contains { $0.message.id == thread.id } }?.key
        return parentID.flatMap { channels[$0] }.map { client.webURL(channel: $0, messageID: thread.id) }
    }

    func openInBrowser(_ message: Message? = nil) {
        if let url = webURL(for: message) {
            NSWorkspace.shared.open(url)
        } else if message != nil {
            show(notice: "Couldn't open it. The thread's channel isn't known here.")
        }
    }

    func show(notice text: String) {
        notice = text
        later("notice", after: .seconds(5)) { self.notice = nil }
    }

    #if DEBUG
    /// Loaded history without a server, for the offline checks.
    func seed(_ messages: [Message], in id: String) {
        var window = ChannelWindow()
        _ = window.beginLoad()
        window.finishLoad(messages, hasOlder: false)
        windows[id] = window
    }
    #endif

    // MARK: Timers

    /// Runs `work` after the delay. A second call with the same key starts the wait again.
    private func later(_ key: String, after delay: Duration, _ work: @escaping () -> Void) {
        timers[key]?.cancel()
        timers[key] = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, !isStopped else { return }
            timers[key] = nil
            work()
        }
    }

    private func cancelTimer(_ key: String) { timers.removeValue(forKey: key)?.cancel() }
}

/// Frappe's timestamp format, for local sends until the server gives them a real one.
enum ServerTime {
    static func string(from date: Date, in timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSS"
        return formatter.string(from: date)
    }
}

extension Error {
    var userText: String {
        switch self as? RavenError {
        case .notAuthorized: "The site didn't accept your key."
        case .ravenUnavailable: "This site doesn't have Raven, or your user doesn't have the Raven User role."
        case .offline: "Can't reach the site. Check the address and your connection."
        case .server(let status, let message): message.isEmpty ? "The site reported an error (\(status))." : message
        case .badResponse: "The site sent an answer this app doesn't understand."
        case nil: localizedDescription
        }
    }
}
