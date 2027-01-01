import AppKit
import Observation
import RavenKit

/// Cursor-based search loader. At most one request runs at a time, and any overtaken query is dropped.
@Observable
final class SearchLoader {
    var items: [SearchResult] = []
    private(set) var hasMore = false
    private(set) var isLoading = false
    private(set) var isLoaded = false
    private(set) var error: String?
    private(set) var activeQuery = SearchQuery()

    @ObservationIgnored private var cursor: SearchCursor?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private let fetch: @MainActor (SearchQuery, SearchCursor?, Int) async throws -> SearchPage

    static let pageSize = 30

    private struct Request {
        var query: SearchQuery
        var cursor: SearchCursor?
        var append: Bool
        var generation: Int
    }

    init(_ fetch: @escaping @MainActor (SearchQuery, SearchCursor?, Int) async throws -> SearchPage) {
        self.fetch = fetch
    }

    func run(_ query: SearchQuery) {
        activeQuery = query
        generation += 1
        let current = generation

        guard !query.isEmpty else {
            pending = nil
            activeTask?.cancel()
            items = []
            cursor = nil
            hasMore = false
            isLoaded = false
            isLoading = false
            error = nil
            return
        }

        // Clear stale rows when starting a brand new search query.
        items = []
        cursor = nil
        hasMore = false
        isLoaded = false
        error = nil
        enqueue(Request(query: query, cursor: nil, append: false, generation: current))
    }

    func loadMore() {
        guard hasMore, !isLoading, activeTask == nil, let cursor, !activeQuery.isEmpty else { return }
        enqueue(Request(query: activeQuery, cursor: cursor, append: true, generation: generation))
    }

    func retry() {
        guard !activeQuery.isEmpty else { return }
        error = nil
        if items.isEmpty {
            generation += 1
            enqueue(Request(query: activeQuery, cursor: nil, append: false, generation: generation))
        } else if let cursor {
            enqueue(Request(query: activeQuery, cursor: cursor, append: true, generation: generation))
        }
    }

    func cancel() {
        generation += 1
        pending = nil
        activeTask?.cancel()
        isLoading = false
    }

    #if DEBUG
    func setForChecks(query: SearchQuery = SearchQuery(text: "test"), rows: [SearchResult], hasMore: Bool = false, error: String? = nil) {
        generation += 1
        pending = nil
        activeTask?.cancel()
        activeQuery = query
        items = rows
        self.hasMore = hasMore
        isLoaded = true
        isLoading = false
        self.error = error
    }
    var hasActiveTaskForChecks: Bool { activeTask != nil }
    #endif

    private func enqueue(_ request: Request) {
        pending = request
        isLoading = true
        // Wait for any in-flight request to finish/cancel before starting the next one, so at most one runs.
        if let activeTask {
            if !request.append { activeTask.cancel() }
            return
        }
        drain()
    }

    private func drain() {
        guard let request = pending else {
            activeTask = nil
            isLoading = false
            return
        }
        pending = nil
        isLoading = true
        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let page = try await fetch(request.query, request.cursor, Self.pageSize)
                if request.generation == generation, !Task.isCancelled {
                    if request.append {
                        var seen = Set(items.map(\.id))
                        items += page.results.filter { seen.insert($0.id).inserted }
                    } else {
                        var seen = Set<String>()
                        items = page.results.filter { seen.insert($0.id).inserted }
                    }
                    cursor = page.nextCursor
                    hasMore = page.hasMore && !page.results.isEmpty && page.nextCursor != nil
                    isLoaded = true
                    error = nil
                }
            } catch is CancellationError {
                // Overtaken by a newer query or stopped.
            } catch {
                if request.generation == generation, !Task.isCancelled {
                    self.error = RavenClient.searchErrorMessage(for: error)
                }
            }
            activeTask = nil
            if pending != nil {
                drain()
            } else {
                isLoading = false
            }
        }
    }
}

extension Session {
    func makeSearchLoader() -> SearchLoader {
        SearchLoader { [weak self] query, cursor, limit in
            guard let self else { throw CancellationError() }
            return try await client.search(query, after: cursor, limit: limit)
        }
    }

    /// Current effective search query built from the search bar and filters.
    var currentSearchQuery: SearchQuery {
        SearchQuery(
            text: searchText,
            kind: searchKind,
            authorID: searchAuthorID,
            channelID: searchChannelID
        )
    }

    /// Opens the Search area, optionally replacing the query and/or scoping to a conversation.
    func openSearch(in channelID: String? = nil, query: String? = nil, keepFilters: Bool = true) {
        if area != .search { areaBeforeSearch = area }
        if !keepFilters {
            searchAuthorID = nil
            searchKind = .messages
        }
        if let channelID { searchChannelID = channelID }
        if let query { searchText = query }
        area = .search
        searchFocusCount += 1
        if query != nil || channelID != nil {
            runSearchNow()
        }
    }

    /// ⇧⌘F or the conversation header's Search button.
    func searchInCurrentConversation() {
        let target: String? =
            if let selectedID, let thread, activeComposerID == thread.id {
                thread.id
            } else if let selectedID {
                selectedID
            } else if let thread {
                thread.id
            } else {
                nil
            }
        if area != .search { areaBeforeSearch = area }
        searchChannelID = target
        area = .search
        searchFocusCount += 1
        runSearchNow()
    }

    /// Esc when the search field is empty: leaves Search back to the previous area.
    func leaveSearch() {
        guard area == .search else { return }
        searchLoader.cancel()
        cancelTimer("search-debounce")
        let destination = areaBeforeSearch == .search ? (workspaceList.first.map { Area.workspace($0.id) } ?? .directMessages) : areaBeforeSearch
        show(destination, focus: true)
    }

    /// Called on every keystroke in the search field. Waits briefly before hitting the server.
    func scheduleSearch() {
        let query = currentSearchQuery
        if query.isEmpty {
            cancelTimer("search-debounce")
            searchLoader.run(query)
            return
        }
        // Cancel any previous pending fetch immediately so stale results never land while typing.
        later("search-debounce", after: .milliseconds(250)) { [weak self] in
            guard let self else { return }
            self.searchLoader.run(self.currentSearchQuery)
        }
    }

    /// Immediately runs the current search query (filters changed, ⌘K handoff, Return, etc.).
    func runSearchNow() {
        cancelTimer("search-debounce")
        searchLoader.run(currentSearchQuery)
    }

    func clearSearchFilters() {
        searchAuthorID = nil
        searchChannelID = nil
        searchKind = .messages
        runSearchNow()
    }

    func open(_ result: SearchResult, focus: Bool = true) {
        let parent = result.isThreadMessage ? result.parentChannelID : nil
        openConversation(result.channelID, parent: parent, at: result.messageID, focus: focus)
        openedRow = result.id
    }

    /// Display text for the conversation a search result belongs to.
    func searchPlace(_ result: SearchResult) -> Place {
        let raw = place(result.channelID, parent: result.parentChannelID)
        // If `result` says it's in a thread, preserve that even if parent channel wasn't resolved.
        if result.isThreadMessage, !raw.isThread {
            return Place(isThread: true, kind: raw.kind, name: raw.name)
        }
        return raw
    }

    /// A thread or channel name suitable for a filter token.
    func searchChannelLabel(_ channelID: String) -> String {
        if let channel = channels[channelID] {
            return channel.isDirectMessage ? title(of: channel) : "#\(title(of: channel))"
        }
        if let parent = parentID(ofThread: channelID), let channel = channels[parent] {
            return "Thread in \(channel.isDirectMessage ? title(of: channel) : "#\(title(of: channel))")"
        }
        return "Thread"
    }
}
