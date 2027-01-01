import AppKit
import Observation
import OSLog
import RavenKit

/// Everything that belongs to one login. Logging out drops the whole object, so late answers land nowhere.
@Observable
final class Session {
    struct Draft: Equatable {
        var text = ""
        var replyTo: Message?
        var files: [StagedFile] = []
        var mentions: [Mention] = []
        var isEmpty: Bool { text.allSatisfy(\.isWhitespace) && files.isEmpty }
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
    /// Settings can change my name and photo.
    var me: User
    var users: [String: User] {
        didSet { cachedMentionIndex = nil }
    }
    var channels: [String: Channel] = [:] {
        didSet {
            let names = channels.mapValues { title(of: $0) }
            if names != channelNames { channelNames = names }
            cachedMentionIndex = nil
            updateBadge()
        }
    }
    @ObservationIgnored var cachedMentionIndex: MentionIndex?
    private(set) var channelNames: [String: String] = [:]
    var unread: [String: Int] { didSet { updateBadge(); holdUnread() } }
    /// Unread mentions by channel or thread id.
    var mentions: [String: Set<String>] = [:] { didSet { updateBadge(); holdUnread() } }

    /// The conversation in column 3. Nil when column 3 is empty or shows a thread on its own.
    private(set) var selectedID: String? {
        didSet {
            if oldValue != selectedID {
                if pollFormChannelID == oldValue { pollFormChannelID = nil }
                releaseUnread()
                syncInactiveDraftText()
            }
        }
    }
    /// The places column 2 keeps for the open channel and for those stepped past.
    var unreadHolds: [String: SidebarHold] = [:]
    /// The row the open channel had when it was opened.
    var openPlace: SidebarPlace?
    /// A thread: beside `selectedID`, or in column 3 when that is nil.
    var thread: OpenThread? {
        didSet {
            if oldValue?.id != thread?.id {
                if pollFormChannelID == oldValue?.id { pollFormChannelID = nil }
                syncInactiveDraftText()
            }
        }
    }
    /// A click opened it, so its card may come in with motion.
    @ObservationIgnored var isThreadOpenedByMouse = false

    // State of the columns. Only the Session extensions write it.
    var area = Area.directMessages {
        didSet {
            rememberArea()
            if oldValue != area { releaseUnread() }
            // Its field is empty when the area comes back.
            if oldValue == .threads, area != .threads { threadSearch = "" }
        }
    }
    var workspaces: [Workspace] = []
    /// Public ones I am not in. Kept apart, so none of them can look joined.
    var joinableWorkspaces: [Workspace] = []
    var pinnedIDs: Set<String> = [] { didSet { if oldValue != pinnedIDs { keepPlace() } } }
    /// Who is in a channel, for the faces in its header.
    var memberIDs: [String: [String]] = [:]
    var threadSummaries: [String: ThreadSummary] = [:]
    /// The conversation the Create Poll form was opened in. It closes when that one leaves the screen.
    var pollFormChannelID: String?
    /// Poll state by message id, shared by transcript and thread head.
    var polls: [String: PollState] = [:]
    /// Last refusal reason from voting, retracting or closing, shown on the poll card.
    var pollNotices: [String: String] = [:]
    /// Poll message ids with a mutation in flight.
    var busyPollIDs: Set<String> = []
    @ObservationIgnored var pollRevisions: [String: Int] = [:]
    @ObservationIgnored var pollLoadQueue: [String] = []
    @ObservationIgnored var activePollLoads: Set<String> = []
    @ObservationIgnored var pendingPollRefreshes: Set<String> = []
    @ObservationIgnored var stalePollIDs: Set<String> = []
    @ObservationIgnored var pendingPollExpectations: [String: (Poll) -> Bool] = [:]
    var unreadThreads: [String: Int] = [:]
    var threadScope = ThreadScope.mine { didSet { if oldValue != threadScope { threadList.restart() } } }
    var threadSearch = "" { didSet { if oldValue != threadSearch { threadList.restart() } } }
    var threadUnreadOnly = false { didSet { if oldValue != threadUnreadOnly { threadList.restart() } } }
    var onlineIDs: Set<String> = []
    /// Stored link previews keyed by raw URL. Explicit `nil` means server answered "no preview" for this session.
    var linkPreviews: [String: LinkPreview?] = [:]
    @ObservationIgnored var previewByNormalized: [String: Set<String>] = [:]
    @ObservationIgnored var pendingPreviewURLs: Set<String> = []
    @ObservationIgnored var inFlightPreviewURLs: Set<String> = []
    /// In-flight URLs for which `link_previews_updated` arrived while the request was running.
    @ObservationIgnored var staleInFlightPreviewURLs: Set<String> = []
    @ObservationIgnored var failedPreviewURLs: Set<String> = []
    @ObservationIgnored var pendingPreviewHide: [String: Bool] = [:]
    /// A message to scroll to. A new count asks again.
    var reveal: (id: String, count: Int)?
    /// Per channel jump-to-latest trigger so overlapping latest pages still scroll all the way down.
    var jumpToLatestCounts: [String: Int] = [:]
    @ObservationIgnored var wantedReveal: String?
    @ObservationIgnored var revealCount = 0
    /// The row of Notifications, Saved or Search that column 3 was opened from.
    var openedRow: String?
    // State of the Search area.
    var areaBeforeSearch = Area.directMessages
    var searchText = ""
    var searchKind = SearchKind.messages
    var searchAuthorID: String?
    var searchChannelID: String?
    /// Incremented whenever ⌘F / ⇧⌘F / Edit > Find asks the search field to take focus.
    var searchFocusCount = 0
    @ObservationIgnored private(set) lazy var searchLoader = makeSearchLoader()
    @ObservationIgnored private(set) lazy var threadList = makeThreadList()
    @ObservationIgnored private(set) lazy var notificationList = makeNotificationList()
    @ObservationIgnored private(set) lazy var savedList = makeSavedList()
    /// The conversation last shown in each area that has its own.
    @ObservationIgnored var lastSelected: [Area: String] = [:]
    @ObservationIgnored var requestedSummaries: Set<String> = []
    /// By thread. Only the answer to the latest request counts.
    @ObservationIgnored var summaryRevisions: [String: Int] = [:]
    /// Ids of threads and messages with a request on its way, so a second click does nothing.
    @ObservationIgnored var busyIDs: Set<String> = []
    @ObservationIgnored var reportedActive = false
    @ObservationIgnored var lastReport: ContinuousClock.Instant?
    @ObservationIgnored var lastPresenceLoad: ContinuousClock.Instant?
    /// Presence events that came in while the whole list was loading.
    @ObservationIgnored var presenceDuringLoad: [String: Bool] = [:]
    /// The "New" divider by conversation. Stays in place while the conversation is open.
    private(set) var firstUnreadIDs: [String: String] = [:]
    private(set) var windows: [String: ChannelWindow] = [:]
    var outbox: [String: [PendingSend]] = [:]
    var drafts: [String: Draft] = [:] {
        didSet { syncDrafts() }
    }
    /// Active inline edit per conversation/thread.
    var edits: [String: EditTarget] = [:]
    /// Incremented whenever an edit opens, closes, or is replaced so `ChatTextView` clears undo even on identical text.
    var editTokens: [String: Int] = [:]
    /// By message id: saves the site has not answered, my edits whose live event has not come,
    /// and typed text of a refused save while another edit was open.
    @ObservationIgnored var editSaves: [String: EditSave] = [:]
    @ObservationIgnored var sentEditHTML: [String: [String]] = [:]
    @ObservationIgnored var unsavedEdits: [String: Draft] = [:]
    @ObservationIgnored var pendingDeletes: Set<String> = []
    /// Checks replace this so no alert ever opens on screen.
    @ObservationIgnored var confirmDelete: ((Message) -> Void)?
    /// Channels and threads with text or staged files, so sidebar rows only re-evaluate when emptiness flips.
    private(set) var draftIDs: Set<String> = []
    /// Draft previews for conversations not open in a composer, so typing or upload progress never rebuilds other DM rows.
    private(set) var inactiveDraftText: [String: String] = [:]

    /// Offline for long enough to tell the user.
    private(set) var isOffline = false
    /// Why the server refused the live connection.
    private(set) var rejection: String?
    /// "host:port" of a live server that is not there.
    private(set) var missingServer: String?
    /// A short message about something that failed, gone after a few seconds.
    private(set) var notice: String?
    /// Where the browser can do what the notice says this app cannot.
    private(set) var noticeURL: URL?
    var isSwitcherShown = false { didSet { if !isSwitcherShown { focusComposer(activeComposerID) } } }
    /// A change moves the keyboard focus to the composer of `id`.
    private(set) var composerFocus = (id: String?.none, count: 0)
    /// The composer that had the keyboard focus, or was asked to take it, last.
    @ObservationIgnored var lastComposerID: String?

    /// The main window is in front and has the user's attention.
    var isWindowActive = false {
        didSet {
            guard oldValue != isWindowActive else { return }
            notePresence()
            if isWindowActive {
                refreshStale()
                // The transcript can notice the change before this session does.
                for (id, message) in visibleWhileInactive where visibleIDs.contains(id) { didSee(message) }
                visibleWhileInactive = [:]
            } else {
                flushReads()
                dividerCanMove = Set(visibleIDs.filter { unreadCount(of: $0) == 0 })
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
    /// My settings on the site.
    let account: AccountStore
    /// The running loads of a conversation, for those who wait for them.
    @ObservationIgnored private var loadTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var olderTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var newerTasks: [String: Task<Void, Never>] = [:]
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
    @ObservationIgnored private(set) var unsentReads: [String: String] = [:]
    /// Mentions this app has shown that the server does not know are read.
    @ObservationIgnored private var unsentMentionReads: Set<String> = []
    @ObservationIgnored private var isSendingMentionReads = false
    @ObservationIgnored private var visibleWhileInactive: [String: Message] = [:]
    /// Goes up with every local change of `pinnedIDs`, so a refresh fetched before the change is thrown away.
    @ObservationIgnored var pinnedRevision = 0
    /// Goes up with every local workspace join, so a list fetched before the join is thrown away.
    @ObservationIgnored var workspaceRevision = 0
    /// Goes up with every local change of `unread`, so a count fetched before the change is thrown away.
    @ObservationIgnored private(set) var unreadRevision = 0
    @ObservationIgnored private var dividerCanMove: Set<String> = []
    @ObservationIgnored private var sendingIDs: Set<String> = []
    /// My own live messages that came in while a send was running. One of them may be that send.
    @ObservationIgnored private var heldEchoes: [String: [Message]] = [:]
    @ObservationIgnored var maxFileSize: Int64?
    @ObservationIgnored var uploadTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var scopedFiles: [UUID: URL] = [:]
    @ObservationIgnored var tempFiles: [UUID: URL] = [:]
    /// Sent files on disk. A check puts in one with its own folder.
    @ObservationIgnored lazy var attachments = AttachmentStore(client: client)
    @ObservationIgnored var pendingBatches: [String: PendingBatch] = [:]
    /// Server messages that already belong to a local send.
    @ObservationIgnored private var claimedIDs: Set<String> = []
    /// Ids that a refetch did not explain. Asking again for each event would flood the server.
    @ObservationIgnored private var unknownIDs: Set<String> = []

    private static let warmLimit = 10
    static let pageLimit = 4
    /// How long the transcript gets to show a new message at the bottom before it counts as unread.
    private static let timeToSee = Duration.seconds(1)
    static let lastChannelKey = "lastChannel"

    init(
        credentials: Credentials, site: SiteInfo, me: User, users: [User], channels: [Channel],
        unread: [String: Int], mentions: [String: [String: String]] = [:], notifier: Notifier, client: RavenClient? = nil,
        profile: Profile? = nil, pinnedIDs: Set<String> = [], workspaces: [Workspace] = [],
        joinableWorkspaces: [Workspace] = []
    ) {
        self.credentials = credentials
        self.site = site
        self.me = me
        self.users = Dictionary(users.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        self.unread = unread
        self.pinnedIDs = pinnedIDs
        self.workspaces = workspaces
        self.joinableWorkspaces = joinableWorkspaces
        self.notifier = notifier
        self.client = client ?? RavenClient(credentials: credentials)
        account = AccountStore(
            profile: profile ?? Profile(id: me.id, fullName: me.fullName, imagePath: me.imagePath), client: self.client)
        account.onChange = { [weak self] in self?.noteProfile($0) }
        setChannels(channels)
        addMentions(mentions)
    }

    static func open(_ credentials: Credentials, notifier: Notifier, client: RavenClient? = nil) async throws -> Session {
        let client = client ?? RavenClient(credentials: credentials)
        async let site = client.siteInfo()
        async let me = client.currentUserState()
        async let users = client.users()
        async let channels = client.channels()
        async let unread = client.unreadCounts()
        // Older Raven versions do not have it.
        async let mentions = try? client.unreadMentions()
        // A failure to load workspaces must not fail the login.
        async let workspaces = try? client.workspaces()
        // The site comes first: its error says more than the failed calls that follow from it.
        let (siteInfo, account, userList, channelList, unreadCounts, mentionMap, spaceList) = try await (
            site, me, users, channels, unread, mentions, workspaces
        )
        return Session(
            credentials: credentials, site: siteInfo, me: account.user, users: userList, channels: channelList,
            unread: unreadCounts, mentions: mentionMap ?? [:], notifier: notifier, client: client,
            profile: account.profile, pinnedIDs: account.pinnedIDs,
            workspaces: spaceList?.joined ?? [], joinableWorkspaces: spaceList?.joinable ?? []
        )
    }

    func start() {
        updateBadge()
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Receiving messages")
        connect()
        restoreSelection()
        refreshExtras(includeAccount: false)
        Task { await fetchMaxFileSize() }
    }

    /// Ends the login for good.
    func stop() {
        leavePresence()
        isStopped = true
        cleanUpFilesOnStop()
        eventsTask?.cancel()
        timers.values.forEach { $0.cancel() }
        timers = [:]
        searchLoader.cancel()
        loadTasks.values.forEach { $0.cancel() }
        olderTasks.values.forEach { $0.cancel() }
        newerTasks.values.forEach { $0.cancel() }
        clearPolls()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        tellConnection { await $0.stop() }
    }

    // MARK: Lists

    private func makeThreadList() -> PagedList<ThreadItem> {
        PagedList { [weak self] offset, limit in
            guard let self else { throw CancellationError() }
            // Only threads I am in can be unread.
            let unreadOnly = threadScope == .mine && threadUnreadOnly
            return try await client.threads(
                threadScope, search: threadSearch, unreadOnly: unreadOnly, offset: offset, limit: limit)
        }
    }

    private func makeNotificationList() -> PagedList<NotificationItem> {
        PagedList { [weak self] offset, limit in
            guard let self else { throw CancellationError() }
            return try await client.notifications(offset: offset, limit: limit)
        }
    }

    private func makeSavedList() -> PagedList<SavedItem> {
        PagedList { [weak self] offset, limit in
            guard let self else { throw CancellationError() }
            return try await client.savedMessages(offset: offset, limit: limit)
        }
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

    /// Tries again after the server refused the connection, or was not there.
    func retryConnection() {
        rejection = nil
        missingServer = nil
        noteDisconnected()
        tellConnection {
            // The first does nothing while it still tries, the second ends the wait between two tries.
            await $0.start()
            await $0.reconnectNow()
        }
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
            missingServer = nil
            for id in warmIDs where !visibleIDs.contains(id) { evict(id) }
            visibleIDs.forEach {
                if windows[$0]?.hasNewer == true { refreshSlice($0) } else { load($0) }
            }
            if case .connected(true) = event {
                failedPreviewURLs = []
                refreshExtras(includeAccount: true)
                refreshVisiblePolls()
            }
            // A report that did not get through while offline goes out now.
            if isWindowActive, lastReport == nil { notePresence() }
            // Channels first: a mention in a channel joined while away counts only when the channel is known.
            Task {
                await refreshChannels()
                refetchUnread(after: .zero)
            }
            flushReads()
        case .disconnected:
            noteDisconnected()
        case .unreachable(let address):
            missingServer = address
        case .rejected(let reason):
            missingServer = nil
            cancelTimer("offline")
            isOffline = false
            rejection = reason
        case .messageCreated(let message):
            receive(message)
        case .messageEdited(let edit):
            handleRemoteEdit(edit)
        case .reactionsChanged(let channelID, let messageID, _):
            windows[channelID]?.apply(event)
            // The server has no event for the reaction notification this may have made.
            if windows[channelID]?.items.contains(where: { $0.message.id == messageID && $0.message.authorID == me.id }) == true {
                refreshNotifications()
            }
        case .messageDeleted(let channelID, let messageID):
            handleRemoteDelete(channelID: channelID, messageID: messageID)
        case .mentionRemoved(let messageID):
            forgetMention(messageID)
        case .channelActivity(let activity):
            receive(activity)
        case .mentioned(let channelID, let messageID):
            refreshNotifications()
            Task { await receiveMention(messageID, in: channelID) }
        case .channelListChanged:
            unknownIDs = []
            refetchChannels(after: .milliseconds(500))
        case .threadReply(let threadID, _, let replyCount, let lastReplyAt):
            receiveReply(in: threadID, count: replyCount, at: lastReplyAt)
        case .unreadThread(let threadID, let senderID):
            receiveUnreadThread(threadID, from: senderID)
        case .presenceChanged(let userID, let isActive):
            setOnline(userID, isActive)
        case .pollUpdated(let channelID, let messageID, _):
            receivePollUpdate(channelID: channelID, messageID: messageID)
        case .linkPreviewsUpdated(let channelID, let previews):
            applyPreviewsUpdated(channelID: channelID, previews: previews)
        }
    }

    // MARK: Channels and unread counts

    func setChannels(_ list: [Channel]) {
        let next = Dictionary(list.map { fetched in
            var channel = fetched
            // Live activity can be newer than the answer.
            if let old = channels[channel.id], (old.lastMessageAt ?? "") > (channel.lastMessageAt ?? "") {
                channel.lastMessageAt = old.lastMessageAt
                channel.lastMessagePreview = old.lastMessagePreview
                channel.lastMessageSenderID = old.lastMessageSenderID
            }
            return (channel.id, channel)
        }, uniquingKeysWith: { $1 })
        let gone = Set(channels.keys).subtracting(next.keys)
        // Before the windows go: they are one way to know where the open thread hangs.
        let threadParent = thread.flatMap { parentID(ofThread: $0.id) }
        channels = next
        // A channel I lost takes its open thread and its rows with it.
        if let thread, let threadParent, gone.contains(threadParent) {
            self.thread = nil
            reveal = nil
            evict(thread.id)
        }
        if let selectedID, gone.contains(selectedID) {
            self.selectedID = nil
            thread = nil
        }
        gone.forEach(evict)
        if !gone.isEmpty { threadList.items.removeAll { gone.contains($0.root.channelID) } }
    }

    private func refetchChannels(after delay: Duration) {
        later("channels", after: delay) { Task { await self.refreshChannels() } }
    }

    func refreshChannels() async {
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

    func markMentionsRead(_ messageIDs: Set<String>) {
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

    /// I left: nothing there is unread, and an answer already on its way does not know that.
    func forgetUnread(_ id: String) {
        unreadRevision += 1
        unread[id] = nil
        unreadThreads[id] = nil
        mentions[id] = nil
        notifier.clear(channelID: id)
    }

    func setUnread(_ count: Int, for channelID: String) {
        guard count != unread[channelID] ?? 0 else { return }
        unreadRevision += 1
        unread[channelID] = count > 0 ? count : nil
    }

    /// In front of the user, who may still be scrolled up in the history.
    func isInFront(_ channelID: String) -> Bool { isWindowActive && visibleIDs.contains(channelID) }

    private func receive(_ activity: ChannelActivity) {
        let id = activity.channelID
        if activity.kind == .newMessage, let at = activity.at { catchUp(id, to: at) }
        guard !activity.isThread else { return }
        guard var channel = channels[id] else {
            // My own read on another device. For a thread the server does not say that it is one.
            if activity.kind == .other {
                refetchUnreadThreads()
                if unreadThreads[id] != nil || threadSummaries[id] != nil { return }
            }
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
            if isNewest, let preview = activity.preview {
                channel.lastMessagePreview = preview
                channel.lastMessageSenderID = activity.senderID
            }
        case .edited:
            if let preview = activity.preview { channel.lastMessagePreview = preview }
        case .deleted:
            channel.lastMessageAt = activity.at ?? channel.lastMessageAt
            channel.lastMessagePreview = activity.preview
            channel.lastMessageSenderID = nil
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

    func forgetMention(_ messageID: String) {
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

    /// From ⌘K, a notification or a mention: the conversation and the area it belongs to.
    /// An id that is no known channel is a thread.
    func open(_ id: String) {
        if channels[id] != nil { go(to: id) } else { openThread(id: id) }
    }

    func openMentionedChannel(_ id: String) {
        if channels[id] != nil { go(to: id) } else { show(notice: "You don't have access to this channel.") }
    }

    func focusComposer(_ id: String?) {
        if let id { lastComposerID = id }
        composerFocus = (id, composerFocus.count + 1)
    }

    /// Without `focus`, an earlier request is dropped too, so a composer that appears later leaves a list alone.
    private func ask(toFocus id: String, _ focus: Bool) {
        if focus { focusComposer(id) } else { composerFocus.id = nil }
    }

    /// Shows a channel or DM in column 3 and leaves the area as it is.
    /// `focus: false` when the list is being walked with the keyboard, which would lose the focus otherwise.
    func select(_ id: String, focus: Bool = true) {
        reveal = nil
        if let channel = channels[id] { lastSelected[areaOf(channel)] = id }
        guard id != selectedID else { return ask(toFocus: id, focus) }
        flushReads()
        thread = nil
        selectedID = id
        if !isTestRun { UserDefaults.standard.set(id, forKey: Self.lastChannelKey) }
        show(id, focus: focus)
    }

    /// A thread is about to take column 3 for itself. The channel is remembered for its area.
    func selectedConversationGivesWay() {
        guard selectedID != nil else { return }
        flushReads()
        selectedID = nil
        thread = nil
    }

    func keepSlice(_ id: String) { windows[id]?.keepSlice() }
    func restoreRow(_ message: Message, beside ids: Set<String>, in id: String) { windows[id]?.restore(message, beside: ids) }

    func markThread(_ messageID: String, in id: String) { windows[id]?.markThread(messageID) }
    /// Puts an event into the rows. An edit also reaches the head of an open thread and the link previews.
    func applyToWindow(_ event: RealtimeEvent, in id: String) {
        windows[id]?.apply(event)
        guard case .messageEdited(let edit) = event else { return }
        if let message = windows[id]?.items.last(where: { $0.message.id == edit.messageID })?.message {
            requestPreviews(for: [message])
        }
        if thread?.root?.id == edit.messageID {
            thread?.root?.html = edit.html
            thread?.root?.plainText = edit.plainText
            if let links = edit.links { thread?.root?.links = links }
            if let hide = edit.hideLinkPreview { thread?.root?.hideLinkPreview = hide }
            if let root = thread?.root { requestPreviews(for: [root]) }
        }
    }

    func setWindowLinkPreviewHidden(_ hidden: Bool, on messageID: String, in id: String) {
        windows[id]?.setLinkPreviewHidden(hidden, on: messageID)
    }

    /// Moves the read position without the transcript.
    func advanceReadPosition(_ id: String, to createdAt: String) {
        readUpTo[id] = createdAt
        firstUnreadIDs[id] = nil
        setUnread(0, for: id)
        unsentReads[id] = createdAt
        flushReads()
    }

    func openInBrowser(url: URL) { NSWorkspace.shared.open(url) }

    /// Empties column 3.
    func closeConversation() {
        reveal = nil
        flushReads()
        selectedID = nil
        thread = nil
    }

    func openThread(_ root: Message) { showThread(OpenThread(id: root.id, root: root, parentID: root.channelID)) }

    func closeThread() {
        guard thread != nil else { return }
        flushReads()
        reveal = nil
        thread = nil
        focusComposer(selectedID)
    }

    func showThread(_ thread: OpenThread, focus: Bool = true) {
        reveal = nil
        guard thread.id != self.thread?.id else { return ask(toFocus: thread.id, focus) }
        flushReads()
        isThreadOpenedByMouse = Motion.isClick(NSApp.currentEvent?.type)
        self.thread = thread
        // Says whether I am in it, so the composer or the Join bar shows.
        loadSummary(thread.id)
        if let root = rootMessage(of: thread) { requestPreviews(for: [root]) }
        show(thread.id, focus: focus)
    }

    /// Starts a conversation that has just come on screen.
    private func show(_ id: String, focus: Bool) {
        if unreadCount(of: id) == 0 { dividerCanMove.insert(id) } else { dividerCanMove.remove(id) }
        firstUnreadIDs[id] = nil
        visibleWhileInactive[id] = nil
        // Another device may have marked it as unread since.
        readUpTo[id] = unsentReads[id]
        ask(toFocus: id, focus)
        loadMembers(id)
        warmIDs.removeAll { $0 == id }
        warmIDs.insert(id, at: 0)
        for old in warmIDs.dropFirst(Self.warmLimit) where !visibleIDs.contains(old) { evict(old) }
        if let window = windows[id], window.error == nil {
            if window.hasNewer { load(id, isJump: true) }
            else if window.isLoaded { placeDivider(id) }
        } else {
            tellConnection { await $0.subscribe(to: id) }
            load(id)
        }
    }

    private func placeDivider(_ id: String) {
        guard visibleIDs.contains(id), let items = windows[id]?.items else { return }
        firstUnreadIDs[id] = ChatLogic.firstUnread(in: items, count: unreadCount(of: id), me: me.id)
    }

    private func unreadCount(of id: String) -> Int { unread[id] ?? unreadThreads[id] ?? 0 }

    // MARK: Message windows

    func items(in channelID: String) -> [TranscriptItem] {
        (windows[channelID]?.items ?? []) + (outbox[channelID] ?? []).map(\.item)
    }

    private func evict(_ id: String) {
        markChannelPollsStale(id)
        warmIDs.removeAll { $0 == id }
        windows[id] = nil
        tellConnection { await $0.unsubscribe(from: id) }
    }

    /// Fetches the latest messages, and older pages until they meet what is already there.
    @discardableResult func load(_ id: String, isJump: Bool = false) -> Task<Void, Never> {
        let isFirstLoad = windows[id]?.isLoaded != true || windows[id]?.hasNewer == true
        let loadID = windows[id, default: ChannelWindow()].beginLoad()
        // ponytail: with more than 90 unread the divider sits at the oldest loaded message.
        let limit = isFirstLoad ? min(max(30, unreadCount(of: id) + 10), 100) : 50
        let task = Task {
            // Subscribe first, or a message that comes in between is missed.
            await connectionWork?.value
            do {
                let page = try await latestPages(in: id, limit: limit) { messages in
                    guard let window = windows[id], window.loadID == loadID else { return true }
                    return window.overlaps(messages)
                }
                guard windows[id]?.loadID == loadID else { return }
                seedPreviews(page.previews)
                windows[id]?.finishLoad(page.messages, hasOlder: page.hasOlder)
                if isJump { jumpToLatestCounts[id, default: 0] += 1 }
                settleSends(in: id, with: page.messages)
                noteAuthors(page.messages)
                requestPreviews(for: page.messages)
                if isFirstLoad { placeDivider(id) }
            } catch {
                guard windows[id]?.loadID == loadID else { return }
                windows[id]?.failLoad(error.userText)
                if isJump {
                    show(notice: "Couldn't jump to latest. \(error.userText)")
                } else if !isFirstLoad {
                    later("load \(id)", after: .seconds(5)) { if self.visibleIDs.contains(id) { self.load(id) } }
                }
            }
        }
        loadTasks[id] = task
        return task
    }

    /// Refreshes edits, reactions and deletions inside a kept historical slice after reconnect.
    /// All of it or nothing: a part would cut the slice short under the reader.
    private func refreshSlice(_ id: String) {
        guard let window = windows[id], window.isLoaded, window.hasNewer,
              let oldest = window.items.first?.message.id,
              let newestPosition = window.items.last?.message.position
        else { return }
        let anchors = window.items.map(\.message.id)
        Task {
            do {
                // Nothing comes from a message the server no longer has: try the next one.
                var page = MessagePage(messages: [], hasOlder: false)
                for anchor in anchors {
                    page = try await client.messages(in: id, after: anchor, includeFrom: true, limit: 100)
                    if !page.messages.isEmpty || isStopped { break }
                }
                var messages = page.messages
                var previews = page.previews
                while page.hasNewer, let last = messages.last, last.position < newestPosition {
                    page = try await client.messages(in: id, after: last.id, limit: 100)
                    guard !page.messages.isEmpty else { return }
                    messages += page.messages
                    previews.merge(page.previews) { current, incoming in current ?? incoming }
                }
                guard !isStopped, windows[id]?.hasNewer == true else { return }
                seedPreviews(previews)
                windows[id]?.applyRefreshedSlice(
                    MessagePage(messages: messages, hasOlder: false), oldestID: oldest, newestPosition: newestPosition)
                noteAuthors(messages)
                requestPreviews(for: messages)
            } catch {
                // Keep the slice on screen; the next reconnect or scroll will retry.
            }
        }
    }

    /// Returns when the latest load of the conversation is done.
    func waitForLoad(_ id: String) async { await loadTasks[id]?.value }

    private func latestPages(in id: String, limit: Int, until isEnough: ([Message]) -> Bool) async throws -> MessagePage {
        var page = try await client.messages(in: id, limit: limit)
        var previews = page.previews
        for _ in 1..<Self.pageLimit {
            guard page.hasOlder, let oldest = page.messages.first, !isEnough(page.messages) else { break }
            let older = try await client.messages(in: id, before: oldest.id, limit: limit)
            guard !older.messages.isEmpty else { break }
            previews.merge(older.previews) { current, incoming in current ?? incoming }
            page = MessagePage(messages: older.messages + page.messages, hasOlder: older.hasOlder, previews: previews)
        }
        return page
    }

    /// Returns the running load, or nil when there is nothing older to fetch.
    @discardableResult func loadOlder(in id: String) -> Task<Void, Never>? {
        guard let window = windows[id], window.isLoaded, window.hasOlder else { return nil }
        if window.isLoadingOlder { return olderTasks[id] }
        guard var anchor = window.items.first?.message.id else { return nil }
        windows[id]?.isLoadingOlder = true
        let task = Task {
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
                seedPreviews(page.previews)
                windows[id]?.prepend(page, before: anchor)
                noteAuthors(page.messages)
                requestPreviews(for: page.messages)
            } catch {
                // Still near the top, the transcript would ask again at once.
                try? await Task.sleep(for: .seconds(3))
            }
            windows[id]?.isLoadingOlder = false
        }
        olderTasks[id] = task
        return task
    }

    /// Returns the running load, or nil when there is nothing newer to fetch.
    @discardableResult func loadNewer(in id: String) -> Task<Void, Never>? {
        guard let window = windows[id], window.isLoaded, window.hasNewer else { return nil }
        if window.isLoadingNewer { return newerTasks[id] }
        guard var anchor = window.items.last?.message.id else { return nil }
        windows[id]?.isLoadingNewer = true
        let task = Task {
            do {
                var page = try await client.messages(in: id, after: anchor, limit: 50)
                // Also empty when the anchor was deleted, or when the server's tie check reported has_new_messages on the last row.
                while page.messages.isEmpty, let previous = windows[id]?.items.dropLast().last?.message.id {
                    let check = try await client.messages(in: id, after: previous, limit: 50)
                    if check.messages.contains(where: { $0.id == anchor }) {
                        page = MessagePage(messages: [], hasOlder: false, hasNewer: false)
                        break
                    }
                    windows[id]?.apply(.messageDeleted(channelID: id, messageID: anchor))
                    anchor = previous
                    page = check
                }
                seedPreviews(page.previews)
                windows[id]?.append(page, after: anchor)
                noteAuthors(page.messages)
                requestPreviews(for: page.messages)
            } catch {
                // Still near the bottom, the transcript would ask again at once.
                try? await Task.sleep(for: .seconds(3))
            }
            windows[id]?.isLoadingNewer = false
        }
        newerTasks[id] = task
        return task
    }

    /// Leaves a historical slice and jumps back to the present.
    func jumpToLatest(in id: String) {
        reveal = nil
        wantedReveal = nil
        if windows[id]?.hasNewer == true {
            load(id, isJump: true)
        } else {
            jumpToLatestCounts[id, default: 0] += 1
        }
    }

    /// Replaces the channel window with a historical slice centered on an older message.
    func replaceWindow(_ page: MessagePage, in id: String) {
        if windows[id] == nil { windows[id] = ChannelWindow() }
        seedPreviews(page.previews)
        windows[id]?.replaceAround(page)
        noteAuthors(page.messages)
        requestPreviews(for: page.messages)
    }

    /// A subscription takes a moment to start and has no confirmation, so a live message can be missed.
    private func catchUp(_ id: String, to createdAt: String) {
        guard warmIDs.contains(id) else { return }
        later("catch up \(id)", after: .seconds(2)) {
            guard let window = self.windows[id], window.isLoaded, !window.hasNewer, window.newestAt < createdAt else { return }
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
        requestPreviews(for: [message])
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
        // A late report from a conversation that has left the screen, or one I only look into.
        guard visibleIDs.contains(id), !mustJoin(id) else { return }
        guard isWindowActive else {
            visibleWhileInactive[id] = message
            return
        }
        guard let window = windows[id], !window.hasNewer, message.createdAt > (readUpTo[id] ?? ""),
              window.items.contains(where: { $0.message.id == message.id }) else { return }
        readUpTo[id] = message.createdAt
        setUnread(min(unread[id] ?? 0, ChatLogic.unread(after: message.createdAt, in: window.items, me: me.id)), for: id)
        if message.createdAt >= window.newestAt {
            // Older ones that were never loaded here stay unread for the browser.
            if let seen = mentions.removeValue(forKey: id) {
                markMentionsRead(seen.intersection(window.items.map(\.message.id)))
                markListedRead(seen)
            }
            if channels[id] == nil, unreadThreads.removeValue(forKey: id) != nil { unreadRevision += 1 }
            notifier.clear(channelID: id)
        }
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

    /// What waits to be sent. While a message is edited, that is the draft from before the edit.
    private var unsentDrafts: [String: Draft] {
        edits.reduce(into: drafts) { $0[$1.key] = $1.value.originalDraft }
    }

    private func syncDrafts() {
        let nextIDs = Set(unsentDrafts.compactMap { id, draft in
            draft.isEmpty ? nil : id
        })
        if nextIDs != draftIDs { draftIDs = nextIDs }
        syncInactiveDraftText()
    }

    private func syncInactiveDraftText() {
        let nextText = unsentDrafts.reduce(into: [String: String]()) { result, entry in
            let (id, draft) = entry
            guard id != selectedID, id != thread?.id, !draft.isEmpty else { return }
            if !draft.text.allSatisfy(\.isWhitespace) {
                result[id] = draft.text
            } else if draft.files.count == 1 {
                result[id] = draft.files[0].name
            } else {
                result[id] = "\(draft.files.count) files"
            }
        }
        if nextText != inactiveDraftText { inactiveDraftText = nextText }
    }

    // MARK: Sending

    func canSend(in id: String) -> Bool {
        guard windows[id]?.isLoaded == true, !mustJoin(id), edits[id] == nil, let draft = drafts[id] else { return false }
        return !draft.isEmpty && !draft.files.contains(where: \.isFailed)
    }

    func send(in id: String) {
        guard canSend(in: id), let draft = drafts[id], let window = windows[id] else { return }
        if !draft.files.isEmpty {
            sendBatch(draft: draft, in: id, window: window)
            return
        }
        let (text, mentions) = Mention.trimming(draft.text, mentions: draft.mentions)
        let message = Message(
            id: "local \(UUID().uuidString)", channelID: id, authorID: me.id,
            html: MessageHTML.compose(text, mentions: mentions),
            plainText: text, createdAt: ServerTime.string(from: .now, in: site.timeZone),
            quote: draft.replyTo.map { .init(messageID: $0.id, authorID: $0.authorID, preview: $0.plainText) }
        )
        let item = TranscriptItem(message: message, state: .sending, id: message.id)
        // Far back, the newest message here is old, and the same words of mine from since then would pass for this send.
        // ponytail: a floor by this Mac's clock; more than 10 min fast, and a lost answer from there sends twice.
        let floor = window.hasNewer ? ServerTime.string(from: .now - 600, in: site.timeZone) : ""
        outbox[id, default: []].append(PendingSend(item: item, sentAfter: max(window.newestAt, floor)))
        drafts[id] = nil
        sendNext(in: id)
    }

    func retry(_ item: TranscriptItem) {
        let id = item.message.channelID
        if let batchID = outbox[id]?.first(where: { $0.item.id == item.id })?.batchID {
            retryBatch(batchID, in: id)
            return
        }
        setState(.sending, of: item.id, in: id)
        sendNext(in: id)
    }

    func discard(_ item: TranscriptItem) {
        let id = item.message.channelID
        if let batchID = outbox[id]?.first(where: { $0.item.id == item.id })?.batchID {
            discardBatch(batchID, in: id)
            return
        }
        outbox[id]?.removeAll { $0.item.id == item.id }
    }

    var unsentCount: Int { outbox.values.reduce(0) { $0 + $1.count } }

    private func setState(_ state: TranscriptItem.SendState, of itemID: String, in id: String) {
        guard let index = outbox[id]?.firstIndex(where: { $0.item.id == itemID }) else { return }
        outbox[id]?[index].item.state = state
    }

    /// Sends the waiting messages of a channel one at a time, so they arrive in the order they were typed.
    func sendNext(in id: String) {
        // Every send and retry of my own takes a reader who is far back to the present.
        if windows[id]?.hasNewer == true { load(id) }
        guard !sendingIDs.contains(id) else { return }
        sendingIDs.insert(id)
        Task {
            while !isStopped, let index = outbox[id]?.firstIndex(where: { $0.item.state == .sending }), let pending = outbox[id]?[index] {
                if let batchID = pending.batchID {
                    await attemptBatch(batchID, in: id)
                } else {
                    outbox[id]?[index].wasAttempted = true
                    await attempt(pending, in: id)
                }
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
    func confirm(_ itemID: String, as message: Message, in id: String) {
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
        for message in messages {
            if recordBatchEcho(message, in: id) { continue }
        }
        for pending in outbox[id] ?? [] where pending.batchID == nil {
            if let message = pending.match(in: messages, claimed: claimedIDs) {
                confirm(pending.item.id, as: message, in: id)
            }
        }
    }

    // MARK: Other actions

    func reply(to message: Message) {
        // The composer holds the edit. The reply belongs to the draft that comes back after it.
        if edits[message.channelID] != nil {
            edits[message.channelID]?.originalDraft.replyTo = message
            return show(notice: "Your reply is ready when you save or cancel the edit.")
        }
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

    /// The page of a message, or of the conversation in column 3.
    func webURL(for message: Message? = nil) -> URL? {
        // A thread has no page of its own here: show its first message in the parent channel.
        if let thread, thread.id == message?.channelID || (message == nil && selectedID == nil) {
            return parentID(ofThread: thread.id).flatMap { channels[$0] }.map { client.webURL(channel: $0, messageID: thread.id) }
        }
        return selectedChannel.map { client.webURL(channel: $0, messageID: message?.id) }
    }

    func openInBrowser(_ message: Message? = nil) {
        if let url = webURL(for: message) {
            NSWorkspace.shared.open(url)
        } else if message != nil {
            show(notice: "Couldn't open it. The thread's channel isn't known here.")
        }
    }

    func show(notice text: String, url: URL? = nil) {
        notice = text
        noticeURL = url
        later("notice", after: url == nil ? .seconds(5) : .seconds(12)) { self.notice = nil }
    }

    #if DEBUG
    func setForChecks(window: ChannelWindow, in id: String) { windows[id] = window }
    #endif

    // MARK: Timers

    /// Runs `work` after the delay. A second call with the same key starts the wait again.
    func later(_ key: String, after delay: Duration, _ work: @escaping () -> Void) {
        guard !isStopped else { return }
        timers[key]?.cancel()
        timers[key] = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, !isStopped else { return }
            timers[key] = nil
            work()
        }
    }

    func cancelTimer(_ key: String) { timers.removeValue(forKey: key)?.cancel() }
    func hasTimer(_ key: String) -> Bool { timers[key] != nil }

    #if DEBUG
    var timerKeysForChecks: Set<String> { Set(timers.keys) }
    #endif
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
