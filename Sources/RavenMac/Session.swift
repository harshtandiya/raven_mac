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
        /// Goes out with the next send, below the text.
        var gif: StagedGif?
        var isEmpty: Bool { text.allSatisfy(\.isWhitespace) && files.isEmpty && gif == nil }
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
            // Muted here or on another device: its banners go.
            for (id, channel) in channels where channel.isMuted && oldValue[id]?.isMuted == false {
                notifier.clear(channelID: id)
                #if DEBUG
                mutedClearsForChecks.append(id)
                #endif
            }
        }
    }
    @ObservationIgnored var cachedMentionIndex: MentionIndex?
    #if DEBUG
    @ObservationIgnored var mutedClearsForChecks: [String] = []
    #endif
    private(set) var channelNames: [String: String] = [:]
    var unread: [String: Int] { didSet { updateBadge(); holdUnread() } }
    /// Unread mentions by channel or thread id.
    var mentions: [String: Set<String>] = [:] { didSet { updateBadge(); holdUnread() } }

    /// The conversation in column 3. Nil when column 3 is empty or shows a thread on its own.
    var selectedID: String? {
        didSet {
            if oldValue != selectedID {
                if pollFormChannelID == oldValue { pollFormChannelID = nil }
                releaseUnread()
                syncInactiveDraftText()
                viewChanged()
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
                if let old = oldValue?.id { dropUnmade(old) }
                if pollFormChannelID == oldValue?.id { pollFormChannelID = nil }
                syncInactiveDraftText()
                viewChanged()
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
    /// Whether the server lets me make a workspace.
    var canCreateWorkspaces = false
    var pinnedIDs: Set<String> = [] { didSet { if oldValue != pinnedIDs { keepPlace() } } }
    /// Who is in a channel, for the faces in its header.
    var memberIDs: [String: [String]] = [:]
    var threadSummaries: [String: ThreadSummary] = [:]
    /// Threads the server does not have yet, by id, with their first message. See `Session+NewThread.swift`.
    var unmadeThreads: [String: Message] = [:]
    @ObservationIgnored var threadMakers: [String: Task<Void, Error>] = [:]
    /// The conversation the Create Poll form was opened in. It closes when that one leaves the screen.
    var pollFormChannelID: String?
    var openForm: PopoverForm?
    /// Leave Channel was chosen for it, and the window asks whether to.
    var channelToLeave: Channel?
    /// The message being forwarded, and its sheet. See `Session+Forward.swift`.
    var forwardForm: ForwardForm?
    /// The Channel Details sheet. See `Session+ChannelDetails.swift`.
    var channelDetails: ChannelDetailsForm?
    /// Pins and unpins on their way, by message id. See `Session+Pins.swift`.
    @ObservationIgnored var pendingPins: [String: PendingPin] = [:]
    /// Goes up with every confirmed pin or unpin, like `muteRevision`.
    @ObservationIgnored var pinRevision = 0
    var workspaceToLeave: Workspace?
    /// Reminders and scheduled messages. See `Session+Reminders.swift`.
    let laterState = LaterState()
    /// Poll state by message id, shared by transcript and thread head.
    var polls: [String: PollState] = [:]
    /// Last refusal reason from voting, retracting or closing, shown on the poll card.
    var pollNotices: [String: String] = [:]
    /// Poll message ids with a mutation in flight.
    var busyPollIDs: Set<String> = []
    let pollQueue = PollQueue()
    let gifs = GifState()
    let formatting = FormatState()
    let recorder = VoiceRecorder()
    var unreadThreads: [String: Int] = [:]
    var threadScope = ThreadScope.mine { didSet { if oldValue != threadScope { threadList.restart() } } }
    var threadSearch = "" { didSet { if oldValue != threadSearch { threadList.restart() } } }
    var threadUnreadOnly = false { didSet { if oldValue != threadUnreadOnly { threadList.restart() } } }
    var notificationFilter = NotificationFilter.all {
        didSet { if oldValue != notificationFilter { restartFilteredNotifications() } }
    }
    var notificationUnreadOnly = false {
        didSet { if oldValue != notificationUnreadOnly { restartFilteredNotifications() } }
    }
    var onlineIDs: Set<String> = []
    /// Who else is typing in the conversations on screen.
    var typerIDs: [String: [String]] = [:]
    /// Where the server thinks I am typing.
    @ObservationIgnored var typingIn: String?
    /// Stored link previews keyed by raw URL. Explicit `nil` means server answered "no preview" for this session.
    var linkPreviews: [String: LinkPreview?] = [:]
    let previewQueue = PreviewQueue()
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
    /// Incremented whenever ⇧⌘F, See All or the header button asks the Search area's field to take focus.
    var searchFocusCount = 0
    @ObservationIgnored private(set) lazy var searchLoader = makeSearchLoader()
    @ObservationIgnored private(set) lazy var quickSearch = QuickSearch(self)
    @ObservationIgnored private(set) lazy var threadList = makeThreadList()
    @ObservationIgnored private(set) lazy var notificationList = makeNotificationList()
    @ObservationIgnored private(set) lazy var savedList = makeSavedList()
    /// Apart from `notificationList`, which the badge counts and so stays unfiltered.
    @ObservationIgnored private(set) lazy var filteredNotificationList = makeFilteredNotificationList()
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
    var firstUnreadIDs: [String: String] = [:]
    var windows: [String: ChannelWindow] = [:]
    var outbox: [String: [PendingSend]] = [:]
    var drafts: [String: Draft] = [:] {
        didSet { syncDrafts() }
    }
    /// Active inline edit per conversation/thread.
    var edits: [String: EditTarget] = [:]
    /// Set once the stored drafts are back, and only then are drafts written. See `Session+Drafts.swift`.
    @ObservationIgnored var keepsDrafts = false
    /// Incremented whenever an edit opens, closes, or is replaced so `ChatTextView` clears undo even on identical text.
    var editTokens: [String: Int] = [:]
    let editSync = EditSync()
    /// Checks replace this so no alert ever opens on screen.
    @ObservationIgnored var confirmDelete: ((Message) -> Void)?
    /// Channels and threads with text or staged files, so sidebar rows only re-evaluate when emptiness flips.
    private(set) var draftIDs: Set<String> = []
    /// Draft previews for conversations not open in a composer, so typing or upload progress never rebuilds other DM rows.
    private(set) var inactiveDraftText: [String: String] = [:]

    /// Offline for long enough to tell the user.
    var isOffline = false
    /// The year of the recap the site offers, and its switch for that.
    var recapYear: Int?
    var siteShowsRecap = false
    /// Why the server refused the live connection.
    var rejection: String?
    /// "host:port" of a live server that is not there.
    var missingServer: String?
    /// A short message about something that failed, gone after a few seconds.
    private(set) var notice: String?
    /// Where the browser can do what the notice says this app cannot.
    private(set) var noticeURL: URL?
    /// A change moves the keyboard focus to the composer of `id`.
    private(set) var composerFocus = (id: String?.none, count: 0)
    /// The composer that had the keyboard focus, or was asked to take it, last.
    var lastComposerID: String?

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
    @ObservationIgnored var loadTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var olderTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var newerTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var connection: RealtimeConnection?
    @ObservationIgnored var connectionWork: Task<Void, Never>?
    @ObservationIgnored var eventsTask: Task<Void, Never>?
    @ObservationIgnored var timers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private(set) var isStopped = false
    /// Keeps App Nap from delaying messages while the window is closed.
    @ObservationIgnored private var activity: (any NSObjectProtocol)?

    /// Channels with live updates, most recently opened first.
    @ObservationIgnored var warmIDs: [String] = []
    @ObservationIgnored var lastCatchUp: [String: ContinuousClock.Instant] = [:]
    /// Furthest position the user has read, and the part of it the server does not know yet.
    @ObservationIgnored var readUpTo: [String: String] = [:]
    @ObservationIgnored var unsentReads: [String: String] = [:]
    /// Channels I marked as unread. Nothing in them is read by being on screen until I come back to them, choose
    /// Mark as Read or send something there.
    @ObservationIgnored var keptUnread: Set<String> = []
    /// Marks the server has not confirmed, by channel: the first message that is to be unread. Reading drops one.
    @ObservationIgnored var unsentMarks: [String: String] = [:]
    /// The last request about the read position in each channel.
    @ObservationIgnored var positionWork: [String: Task<Void, Never>] = [:]
    /// Mentions this app has shown that the server does not know are read.
    @ObservationIgnored var unsentMentionReads: Set<String> = []
    @ObservationIgnored var isSendingMentionReads = false
    @ObservationIgnored var visibleWhileInactive: [String: Message] = [:]
    /// Goes up with every local change of `pinnedIDs`, so a refresh fetched before the change is thrown away.
    @ObservationIgnored var pinnedRevision = 0
    /// Goes up with every confirmed mute or unmute, so a channel list fetched before it is thrown away.
    @ObservationIgnored var muteRevision = 0
    /// Goes up with every local workspace join, so a list fetched before the join is thrown away.
    @ObservationIgnored var workspaceRevision = 0
    /// Goes up with every local change of `unread`, so a count fetched before the change is thrown away.
    @ObservationIgnored var unreadRevision = 0
    @ObservationIgnored var dividerCanMove: Set<String> = []
    @ObservationIgnored var sendingIDs: Set<String> = []
    /// My own live messages that came in while a send was running. One of them may be that send.
    @ObservationIgnored var heldEchoes: [String: [Message]] = [:]
    let transfers = FileTransfers()
    /// Sent files on disk. A check puts in one with its own folder.
    @ObservationIgnored lazy var attachments = AttachmentStore(client: client)
    /// Server messages that already belong to a local send.
    @ObservationIgnored var claimedIDs: Set<String> = []
    /// Ids that a refetch did not explain. Asking again for each event would flood the server.
    @ObservationIgnored var unknownIDs: Set<String> = []

    static let warmLimit = 10
    static let pageLimit = 4
    /// How long the transcript gets to show a new message at the bottom before it counts as unread.
    static let timeToSee = Duration.seconds(1)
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
        recorder.willStart = { [weak self] in self?.pauseVoiceNotes() }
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
        restoreDrafts()
        restoreSelection()
        refreshExtras(includeAccount: false)
        Task { await fetchMaxFileSize() }
    }

    /// Ends the login for good.
    func stop() {
        leavePresence()
        stopTyping()
        saveDrafts()
        isStopped = true
        cleanUpFilesOnStop()
        eventsTask?.cancel()
        timers.values.forEach { $0.cancel() }
        timers = [:]
        searchLoader.cancel()
        quickSearch.loader.cancel()
        loadTasks.values.forEach { $0.cancel() }
        olderTasks.values.forEach { $0.cancel() }
        newerTasks.values.forEach { $0.cancel() }
        clearPolls()
        stopGifs()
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

    // MARK: Channels and unread counts

    private func updateBadge() {
        guard !isStopped else { return }
        notifier.setBadge(ChatLogic.badge(unread: unread, mentions: mentions, channels: channels))
    }

    // MARK: Navigation

    func focusComposer(_ id: String?) {
        if let id { lastComposerID = id }
        composerFocus = (id, composerFocus.count + 1)
    }

    /// Without `focus`, an earlier request is dropped too, so a composer that appears later leaves a list alone.
    func ask(toFocus id: String, _ focus: Bool) {
        if focus { focusComposer(id) } else { composerFocus.id = nil }
    }

    // MARK: Drafts

    /// What waits to be sent. While a message is edited, that is the draft from before the edit.
    var unsentDrafts: [String: Draft] {
        edits.reduce(into: drafts) { $0[$1.key] = $1.value.originalDraft }
    }

    private func syncDrafts() {
        let nextIDs = Set(unsentDrafts.compactMap { id, draft in
            draft.isEmpty ? nil : id
        })
        if nextIDs != draftIDs { draftIDs = nextIDs }
        syncInactiveDraftText()
        saveDraftsSoon()
    }

    private func syncInactiveDraftText() {
        let nextText = unsentDrafts.reduce(into: [String: String]()) { result, entry in
            let (id, draft) = entry
            guard id != selectedID, id != thread?.id, !draft.isEmpty else { return }
            if !draft.text.allSatisfy(\.isWhitespace) {
                result[id] = draft.text
            } else if draft.files.isEmpty {
                result[id] = "GIF"
            } else if draft.files.count == 1 {
                result[id] = draft.files[0].name
            } else {
                result[id] = "\(draft.files.count) files"
            }
        }
        if nextText != inactiveDraftText { inactiveDraftText = nextText }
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
