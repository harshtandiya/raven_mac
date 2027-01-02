import Foundation
import RavenKit

/// The loaded history of one channel. Pure value: no network, no clock.
struct ChannelWindow {
    /// Confirmed messages, oldest first. Local sends live in `Session.outbox`.
    private(set) var items: [TranscriptItem] = []
    private(set) var hasOlder = false
    private(set) var hasNewer = false
    private(set) var isLoaded = false
    var isLoadingOlder = false
    var isLoadingNewer = false
    var error: String?

    /// The running load of the latest page. A newer load takes over from an older one.
    private(set) var loadID: UUID?
    /// Events that came in during a load. The page may be older than them, so they are applied again on top.
    private var eventsDuringLoad: [RealtimeEvent] = []
    /// Message ids known before the gap. Live messages that arrive after a reconnect do not count:
    /// they would look like an overlap and hide the gap.
    private(set) var idsBeforeGap: Set<String> = []
    /// Row ids of messages that began as local sends, by message id.
    private var rowIDs: [String: String] = [:]
    /// Messages created while a final `loadNewer` is in flight, plus confirmed own sends while detached.
    private var heldWhileDetached: [Message] = []
    private var ownHeldIDs: Set<String> = []

    var newestAt: String { items.last?.message.createdAt ?? "" }

    mutating func beginLoad() -> UUID {
        let id = UUID()
        if loadID == nil, idsBeforeGap.isEmpty { idsBeforeGap = Set(items.map(\.message.id)) }
        // Events of a load that this one replaces are in `items` already, and older than the page to come.
        eventsDuringLoad = []
        loadID = id
        error = nil
        return id
    }

    /// True when a refresh has fetched far enough back, or when nothing it fetches is to be joined to what is here.
    func overlaps(_ fetched: [Message]) -> Bool {
        !isLoaded || hasNewer || fetched.contains { idsBeforeGap.contains($0.id) }
    }

    mutating func finishLoad(_ messages: [Message], hasOlder: Bool) {
        let fresh = messages.map(row)
        if isLoaded, !hasNewer, let oldest = messages.first, overlaps(messages) {
            items = items.filter { $0.message.position < oldest.position } + fresh
        } else {
            items = fresh
            self.hasOlder = hasOlder
        }
        hasNewer = false
        isLoadingNewer = false
        heldWhileDetached = []
        ownHeldIDs = []
        isLoaded = true
        loadID = nil
        idsBeforeGap = []
        for event in eventsDuringLoad { patch(event) }
        eventsDuringLoad = []
    }

    /// Replaces the window with a slice centered on an older message. Live messages pause until the window reaches the present.
    mutating func replaceAround(_ page: MessagePage) {
        items = page.messages.map(row)
        hasOlder = page.hasOlder && !page.messages.isEmpty
        hasNewer = page.hasNewer && !page.messages.isEmpty
        isLoaded = true
        isLoadingOlder = false
        isLoadingNewer = false
        heldWhileDetached = []
        ownHeldIDs = []
        loadID = nil
        idsBeforeGap = []
        eventsDuringLoad = []
        error = nil
    }

    /// The reader opened a message of this slice: drops the load that was about to take them to the present.
    mutating func keepSlice() {
        guard hasNewer else { return }
        loadID = nil
        idsBeforeGap = []
        eventsDuringLoad = []
    }

    /// Applies edits, reactions and deletions returned by a slice refresh after reconnect, keeping the slice bounds.
    mutating func applyRefreshedSlice(_ page: MessagePage, oldestID: String, newestPosition: (String, String)) {
        guard hasNewer, !page.messages.isEmpty, items.first?.message.id == oldestID else { return }
        let refreshed = page.messages.filter { $0.position <= newestPosition }
        guard !refreshed.isEmpty else { return }
        // A newer page that arrived while the refresh ran stays.
        items = refreshed.map(row) + items.filter { $0.message.position > newestPosition }
    }

    mutating func failLoad(_ text: String) {
        loadID = nil
        if !isLoaded { error = text }
    }

    /// Ignores the page when the window moved on while it was loading.
    mutating func prepend(_ page: MessagePage, before anchorID: String) {
        guard items.first?.message.id == anchorID else { return }
        let known = Set(items.map(\.message.id))
        items = page.messages.filter { !known.contains($0.id) }.map(row) + items
        hasOlder = page.hasOlder && !page.messages.isEmpty
    }

    /// Ignores the page when the window moved on while it was loading.
    mutating func append(_ page: MessagePage, after anchorID: String) {
        guard items.last?.message.id == anchorID else { return }
        let known = Set(items.map(\.message.id))
        let fresh = page.messages.filter { !known.contains($0.id) }
        items += fresh.map(row)
        hasNewer = page.hasNewer && !fresh.isEmpty
        if !hasNewer {
            // Drain live messages captured at the seam and any own sends confirmed while detached.
            let pending = heldWhileDetached
            heldWhileDetached = []
            ownHeldIDs = []
            for message in pending { insert(message) }
        } else {
            // Drop transient messages from this page; keep only confirmed own sends until reaching the present.
            heldWhileDetached = heldWhileDetached.filter { ownHeldIDs.contains($0.id) }
        }
    }

    /// Puts back a row whose delete the site refused. In a slice of the history a live insert would be dropped,
    /// and a window that has moved elsewhere must not get a stray row.
    mutating func restore(_ message: Message, beside ids: Set<String>) {
        guard items.isEmpty || items.contains(where: { ids.contains($0.message.id) }) else { return }
        insert(message)
    }

    /// A thread I made myself. The server's event for it can take a while.
    mutating func markThread(_ messageID: String) { update(messageID) { $0.isThread = true } }

    mutating func setLinkPreviewHidden(_ hidden: Bool, on messageID: String) {
        update(messageID) { $0.hideLinkPreview = hidden }
    }

    mutating func apply(_ event: RealtimeEvent) {
        if loadID != nil { eventsDuringLoad.append(event) }
        patch(event)
    }

    private mutating func patch(_ event: RealtimeEvent) {
        switch event {
        case .messageCreated(let message):
            if !hasNewer {
                insert(message)
            } else if isLoadingNewer || ownHeldIDs.contains(message.id) {
                if !heldWhileDetached.contains(where: { $0.id == message.id }) {
                    heldWhileDetached.append(message)
                }
            }
        case .messageEdited(let edit):
            update(edit.messageID) {
                $0.html = edit.html
                $0.plainText = edit.plainText
                $0.isEdited = edit.isEdited
                $0.isThread = edit.isThread
                $0.reactions = edit.reactions
                if let links = edit.links { $0.links = links }
                if let hide = edit.hideLinkPreview { $0.hideLinkPreview = hide }
            }
        case .messageDeleted(_, let messageID):
            items.removeAll { $0.message.id == messageID }
            heldWhileDetached.removeAll { $0.id == messageID }
        case .reactionsChanged(_, let messageID, let reactions):
            update(messageID) { $0.reactions = reactions }
        case .messageSaved(_, let messageID, let userIDs):
            update(messageID) { $0.savedBy = userIDs }
        default:
            break
        }
    }

    private mutating func update(_ messageID: String, _ change: (inout Message) -> Void) {
        for index in heldWhileDetached.indices where heldWhileDetached[index].id == messageID {
            change(&heldWhileDetached[index])
        }
        guard let index = items.lastIndex(where: { $0.message.id == messageID }) else { return }
        change(&items[index].message)
    }

    /// Adds the answer to a local send. The row keeps the id of that send.
    mutating func confirm(_ message: Message, rowID: String) {
        rowIDs[message.id] = rowID
        if let index = items.lastIndex(where: { $0.message.id == message.id }) { items[index].id = rowID }
        if hasNewer { ownHeldIDs.insert(message.id) }
        apply(.messageCreated(message))
    }

    private mutating func insert(_ message: Message) {
        guard !items.contains(where: { $0.message.id == message.id }) else { return }
        let index = items.lastIndex { $0.message.position < message.position }.map { $0 + 1 } ?? 0
        items.insert(row(message), at: index)
    }

    private func row(_ message: Message) -> TranscriptItem {
        TranscriptItem(message: message, id: rowIDs[message.id] ?? message.id)
    }
}

extension Message {
    /// The server's order. Two messages can share a timestamp.
    var position: (String, String) { (createdAt, id) }
}

/// A message on its way to the server.
struct PendingSend {
    var item: TranscriptItem
    /// Newest server timestamp in the channel when the user pressed Return.
    /// A server value, so a wrong clock on this Mac does not matter.
    var sentAfter: String
    var wasAttempted = false
    /// Without a notification to anyone. A retry keeps it.
    var isSilent = false
    /// Non-nil for attachment sends, which use `client_id` idempotency instead of matching by text.
    var batchID: String?

    /// Finds this send among server messages, for when the answer to it got lost.
    /// `claimed` are messages that already belong to other sends.
    func match(in messages: [Message], claimed: Set<String>) -> Message? {
        guard wasAttempted, batchID == nil else { return nil }
        let text = Self.text(of: item.message)
        return messages.first {
            $0.authorID == item.message.authorID && $0.createdAt > sentAfter && !claimed.contains($0.id) && Self.text(of: $0) == text
        }
    }

    /// Compares the HTML and not `plainText`, which the server derives in its own way:
    /// it swaps backticks for a lookalike and drops the fences of code.
    private static func text(of message: Message) -> String {
        let blocks = MessageHTML.parse(message.html)
        // A GIF's words are its title, which many share. Its address tells two apart.
        let images = blocks.compactMap { if case .image(let path, _, _, _) = $0 { path } else { nil } }
        return (MessageHTML.plainText(blocks) + images.joined()).filter { !$0.isWhitespace }
    }
}

/// Where the open channel is shown, or one that was stepped past: fixed, whatever arrives or is read there.
/// `outside` is its usual group, the others the Unread group.
enum SidebarHold: Comparable { case outside, unread, mentioned }

/// A row of column 2.
struct SidebarPlace: Equatable {
    var kind: SidebarSection.Kind
    var index: Int
}

/// What the Channels settings ask of a workspace's list.
struct ChannelListing {
    var onlyJoined = false
    /// A server date. A channel with no message since then is left out.
    var since: String?
    var byName = true
    /// The channel on screen. It is never left out.
    var open: String?
    /// Where the open channel was when I opened it. By activity it would move, and it stays there.
    var place: SidebarPlace?
}

/// A part of a workspace's channel list.
struct SidebarSection: Identifiable {
    enum Kind: Hashable { case unread, favourites, channels, notJoined }
    var kind: Kind
    var channels: [Channel]
    var id: Kind { kind }
    var title: String {
        switch kind {
        case .unread: "Unread"
        case .favourites: "Favourites"
        case .channels: "Channels"
        case .notJoined: "Not Joined"
        }
    }
}

enum ChatLogic {
    /// Row id for the "New" divider: the `count`-th message from the end that is not mine.
    static func firstUnread(in items: [TranscriptItem], count: Int, me: String) -> String? {
        var left = count
        var candidate: String?
        for item in items.reversed() where left > 0 && countsAsUnread(item.message, me: me) {
            candidate = item.id
            left -= 1
        }
        return candidate
    }

    static func unread(after createdAt: String, in items: [TranscriptItem], me: String) -> Int {
        items.count { $0.message.createdAt > createdAt && countsAsUnread($0.message, me: me) }
    }

    private static func countsAsUnread(_ message: Message, me: String) -> Bool {
        message.authorID != me && message.kind != .system
    }

    /// The server counts unread only for members, so an open channel starts to count after the first visit.
    static func addsUnread(_ activity: ChannelActivity, channel: Channel, me: String, readUpTo: String?) -> Bool {
        activity.kind == .newMessage && !activity.isThread && activity.senderID != me && channel.isMember
            && (activity.at ?? "~") > (readUpTo ?? "")
    }

    static func notifies(_ activity: ChannelActivity, channel: Channel, me: String, readUpTo: String?) -> Bool {
        channel.isDirectMessage && !channel.isMuted && addsUnread(activity, channel: channel, me: me, readUpTo: readUpTo)
    }

    /// Unread DMs plus unread mentions elsewhere. A mention inside a DM is already in the DM's count.
    static func badge(unread: [String: Int], mentions: [String: Set<String>], channels: [String: Channel]) -> Int {
        let direct = unread.filter { channels[$0.key].map { $0.isDirectMessage && !$0.isMuted } ?? false }
        let elsewhere = mentions.filter { channels[$0.key]?.isDirectMessage != true }
        return direct.values.reduce(0, +) + elsewhere.values.reduce(0) { $0 + $1.count }
    }

    /// What puts a channel in the Unread group. A muted one needs a mention of me.
    static func isUnread(_ channel: Channel, unread: [String: Int], mentions: [String: Set<String>]) -> Bool {
        mentions[channel.id]?.isEmpty == false || !channel.isMuted && unread[channel.id, default: 0] > 0
    }

    /// As in the web app, a workspace with fewer channels than this has nothing to tidy away.
    static let crowded = 15

    /// One workspace: unread channels, pinned ones, the others, and those the user has not joined. Empty parts
    /// left out, each channel in one part. In the order of `listing`, and in Unread the ones with a mention first.
    /// `held` are channels that stay where they are, in Unread or out of it, read or not.
    /// The filters of `listing` leave Unread, Favourites, Open channels and the open one alone.
    static func sections(
        _ channels: [Channel], workspace: String, pinned: Set<String>, unread: [String: Int] = [:],
        mentions: [String: Set<String>] = [:], held: [String: SidebarHold] = [:], listing: ChannelListing = .init(),
        name: (Channel) -> String
    ) -> [SidebarSection] {
        var rooms = channels
            .filter { !$0.isDirectMessage && ($0.workspace ?? "") == workspace }
            .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
        if !listing.byName {
            // The latest message first. Equal ones keep their order by name.
            rooms = rooms.enumerated().sorted { a, b in
                let (first, second) = (a.element.lastMessageAt ?? "", b.element.lastMessageAt ?? "")
                return first == second ? a.offset < b.offset : first > second
            }.map(\.element)
        }
        let isCrowded = rooms.count >= crowded
        func isShown(_ channel: Channel) -> Bool {
            guard isCrowded, channel.kind != .open, channel.id != listing.open, !pinned.contains(channel.id) else { return true }
            if listing.onlyJoined, !channel.isMember { return false }
            guard let since = listing.since, let last = channel.lastMessageAt else { return true }
            return last >= since
        }
        let joined = rooms.filter { $0.isMember || $0.kind == .open }
        func mentionsMe(_ channel: Channel) -> Bool { mentions[channel.id]?.isEmpty == false || held[channel.id] == .mentioned }
        let waiting = joined.filter { channel in
            held[channel.id].map { $0 != .outside } ?? isUnread(channel, unread: unread, mentions: mentions)
        }
        let waitingIDs = Set(waiting.map(\.id))
        let read = joined.filter { !waitingIDs.contains($0.id) }
        var sections = [
            SidebarSection(kind: .unread, channels: waiting.filter(mentionsMe) + waiting.filter { !mentionsMe($0) }),
            SidebarSection(kind: .favourites, channels: read.filter { pinned.contains($0.id) }),
            SidebarSection(kind: .channels, channels: read.filter { !pinned.contains($0.id) && isShown($0) }),
            SidebarSection(kind: .notJoined, channels: rooms.filter { !$0.isMember && $0.kind != .open && isShown($0) }),
        ]
        if !listing.byName, let place = listing.place,
           let part = sections.firstIndex(where: { $0.kind == place.kind }),
           let from = sections[part].channels.firstIndex(where: { $0.id == listing.open }) {
            let channel = sections[part].channels.remove(at: from)
            var index = min(place.index, sections[part].channels.count)
            // Mentions stay on top of Unread, also around the open channel.
            if place.kind == .unread {
                let above = sections[part].channels.count(where: mentionsMe)
                index = mentionsMe(channel) ? min(index, above) : max(index, above)
            }
            sections[part].channels.insert(channel, at: index)
        }
        return sections.filter { !$0.channels.isEmpty }
    }

    /// Newest first.
    static func directMessages(_ channels: [Channel]) -> [Channel] {
        channels.filter(\.isDirectMessage).sorted { ($0.lastMessageAt ?? "", $1.id) > ($1.lastMessageAt ?? "", $0.id) }
    }

    /// The order of "Go To": name starts with the query, then every typed word starts a word in the name,
    /// then plain substring. Ties go to unread, then to recent channels.
    static func rank(_ query: String, _ channels: [Channel], unread: [String: Int], name: (Channel) -> String) -> [Channel] {
        func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        func words(_ text: String) -> [Substring] { text.split { !$0.isLetter && !$0.isNumber } }

        let query = fold(query.trimmingCharacters(in: CharacterSet(charactersIn: "#@").union(.whitespacesAndNewlines)))
        let queryWords = words(query)
        let scored: [(channel: Channel, score: Int)] = channels.compactMap { channel in
            let name = fold(name(channel))
            if name.hasPrefix(query) { return (channel, 0) }
            let nameWords = words(name)
            let everyWordFits = queryWords.allSatisfy { part in nameWords.contains { $0.hasPrefix(part) } }
            if !queryWords.isEmpty, everyWordFits { return (channel, 1) }
            return name.contains(query) ? (channel, 2) : nil
        }
        return scored.sorted { a, b in
            if a.score != b.score { return a.score < b.score }
            let (aUnread, bUnread) = (unread[a.channel.id] != nil, unread[b.channel.id] != nil)
            if aUnread != bUnread { return aUnread }
            return (a.channel.lastMessageAt ?? "", a.channel.id) > (b.channel.lastMessageAt ?? "", b.channel.id)
        }.map(\.channel)
    }
}
