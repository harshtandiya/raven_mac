import Foundation
import Observation
import RavenKit

/// The field in the toolbar strip: what it offers, what is highlighted and what a pick does.
@Observable
final class QuickSearch {
    enum Row: Identifiable {
        case conversation(Channel), recent(String), message(SearchResult), all(String)

        var id: String {
            switch self {
            case .conversation(let channel): "c:\(channel.id)"
            case .recent(let query): "r:\(query)"
            case .message(let result): "m:\(result.id)"
            case .all: "all"
            }
        }
    }

    struct Section: Identifiable {
        var title: String?
        var rows: [Row]
        var id: String { title ?? "" }
    }

    static let shown = 5
    static let recentsKey = "recentSearches"

    var text = "" {
        didSet {
            guard text != oldValue else { return }
            picked = nil
            search(after: .milliseconds(250))
        }
    }
    /// ⌘K or ⌘F asked for the keyboard. The field clears it when it has taken it.
    var wantsFocus = false
    /// Set by the field.
    var isFocused = false
    /// Gives up the keyboard, set by the field.
    @ObservationIgnored var leaveField: () -> Void = {}
    /// Chosen with the arrows. Nil is the best match.
    private var picked: String?
    private(set) var recents: [String]
    /// Conversations opened in this run, newest first. Never stored.
    @ObservationIgnored private var visited: [String] = []
    @ObservationIgnored private unowned let session: Session
    /// Its own: what is typed here does not touch the Search area.
    @ObservationIgnored private(set) lazy var loader = makeLoader()

    init(_ session: Session) {
        self.session = session
        recents = Self.stored[session.accountKey] ?? []
    }

    private func makeLoader() -> SearchLoader {
        SearchLoader { [weak self] query, cursor, _ in
            guard let self else { throw CancellationError() }
            return try await session.client.search(query, after: cursor, limit: Self.shown)
        }
    }

    var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var sections: [Section] {
        let query = query
        let sections = query.isEmpty
            ? [
                Section(title: "Recent Conversations", rows: recentConversations.map(Row.conversation)),
                Section(title: "Recent Searches", rows: recents.map(Row.recent)),
            ]
            : [
                Section(title: "Go To", rows: ChatLogic.rank(query, Array(session.channels.values), unread: session.unread, name: session.title(of:))
                    .prefix(Self.shown).map(Row.conversation)),
                Section(title: "Messages", rows: loader.items.prefix(Self.shown).map(Row.message)),
                Section(title: nil, rows: [.all(query)]),
            ]
        return sections.filter { !$0.rows.isEmpty }
    }

    var rows: [Row] { sections.flatMap(\.rows) }

    /// Without a choice it is the best channel or person. Messages that come in later never take it.
    var highlightedID: String? {
        let rows = rows
        if let picked, rows.contains(where: { $0.id == picked }) { return picked }
        guard !query.isEmpty, case .conversation = rows.first else { return nil }
        return rows.first?.id
    }

    var highlighted: Row? { highlightedID.flatMap { id in rows.first { $0.id == id } } }

    /// Opened this run, then by the latest message, so that it is not empty right after the start.
    private var recentConversations: [Channel] {
        let latest = session.channels.values.filter { $0.isMember && $0.lastMessageAt != nil }
            .sorted { ($0.lastMessageAt ?? "", $0.id) > ($1.lastMessageAt ?? "", $1.id) }
        var seen = Set(session.visibleIDs)
        return Array((visited.compactMap { session.channels[$0] } + latest).filter { seen.insert($0.id).inserted }.prefix(Self.shown))
    }

    func visit(_ id: String) {
        visited.removeAll { $0 == id }
        visited.insert(id, at: 0)
    }

    func move(_ step: Int) {
        let ids = rows.map(\.id)
        guard !ids.isEmpty else { return }
        if let index = highlightedID.flatMap(ids.firstIndex(of:)) {
            picked = ids[min(max(index + step, 0), ids.count - 1)]
        } else {
            picked = step > 0 ? ids.first : ids.last
        }
    }

    /// Return.
    func openHighlighted() {
        if let highlighted { open(highlighted) } else { seeAll() }
    }

    func open(_ row: Row) {
        switch row {
        case .conversation(let channel):
            close()
            session.open(channel.id)
        case .message(let result):
            record()
            close()
            session.open(result)
        case .recent(let query):
            text = query
            search(after: nil)
        case .all:
            seeAll()
        }
    }

    /// ⌘Return, or Return with nothing to go to. The Search area takes the keyboard itself.
    func seeAll() {
        let query = query
        guard !query.isEmpty else { return }
        record()
        close()
        session.openSearch(query: query)
    }

    /// Esc: empty, and back to writing.
    func escape() {
        close()
        session.focusComposer(session.activeComposerID)
    }

    private func close() {
        text = ""
        picked = nil
        leaveField()
    }

    private func search(after delay: Duration?) {
        session.cancelTimer("quick-search")
        let query = SearchQuery(text: text)
        guard !query.isEmpty, let delay else { return loader.run(query) }
        session.later("quick-search", after: delay) { [weak self] in
            guard let self else { return }
            loader.run(SearchQuery(text: text))
        }
    }

    // MARK: Recent searches

    /// By account, on this Mac only. Logging out removes all of it.
    private static var stored: [String: [String]] {
        LocalSettings.store.dictionary(forKey: recentsKey) as? [String: [String]] ?? [:]
    }

    /// Only a search that was used, never one that was merely typed.
    private func record() {
        let query = query
        guard !query.isEmpty, !session.isStopped else { return }
        recents = Array(([query] + recents.filter { $0.caseInsensitiveCompare(query) != .orderedSame }).prefix(Self.shown))
        var all = Self.stored
        all[session.accountKey] = recents
        LocalSettings.store.set(all, forKey: Self.recentsKey)
    }
}

extension Session {
    /// What this Mac keeps by site and user: recent searches and drafts.
    var accountKey: String { "\(credentials.siteURL.absoluteString) \(me.id)" }

    /// ⌘K and ⌘F.
    func focusSearchField() { quickSearch.wantsFocus = true }
}
