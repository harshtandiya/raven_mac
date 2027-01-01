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
    /// True while a new query is running and `items` still holds the previous query's rows.
    private(set) var isStale = false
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

    func run(_ query: SearchQuery, force: Bool = false) {
        guard !query.isEmpty else {
            activeQuery = query
            generation += 1
            pending = nil
            activeTask?.cancel()
            items = []
            cursor = nil
            hasMore = false
            isLoaded = false
            isLoading = false
            isStale = false
            error = nil
            return
        }

        // Skip re-fetching an identical query that is already loaded or in flight (Return and Try Again pass force: true).
        if !force && query == activeQuery && (isLoaded || (isLoading && (activeTask != nil || pending != nil))) {
            return
        }

        activeQuery = query
        generation += 1
        let current = generation

        // Keep old rows visible until the new query answers, errors, or returns empty (no blink).
        isStale = !items.isEmpty
        cursor = nil
        hasMore = false
        isLoaded = false
        error = nil
        enqueue(Request(query: query, cursor: nil, append: false, generation: current))
    }

    func loadMore() {
        guard hasMore, !isLoading, !isStale, activeTask == nil, let cursor, !activeQuery.isEmpty else { return }
        enqueue(Request(query: activeQuery, cursor: cursor, append: true, generation: generation))
    }

    func retry() {
        guard !activeQuery.isEmpty else { return }
        error = nil
        if items.isEmpty || isStale {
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
        isStale = false
        // Allow the same query to run again immediately when returning to Search.
        activeQuery = SearchQuery()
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
        isStale = false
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
                    isStale = false
                    error = nil
                }
            } catch is CancellationError {
                // Overtaken by a newer query or stopped.
            } catch {
                if request.generation == generation, !Task.isCancelled {
                    if !request.append { items = [] }
                    isStale = false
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

    /// Opens the Search area. A `query` (e.g. from ⌘K) clears all filters; ⌘F from outside Search clears an earlier ⇧⌘F limit.
    func openSearch(in channelID: String? = nil, query: String? = nil) {
        let wasInSearch = area == .search
        if !wasInSearch { areaBeforeSearch = area }
        if let query {
            searchAuthorID = nil
            searchChannelID = nil
            searchKind = .messages
            searchText = query
        } else if let channelID {
            searchChannelID = channelID
        } else if !wasInSearch {
            searchChannelID = nil
        }
        area = .search
        searchFocusCount += 1
        if query != nil || channelID != nil {
            runSearchNow()
        } else if !searchLoader.isLoaded && !searchLoader.isLoading && !currentSearchQuery.isEmpty {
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

    /// Called on every keystroke in the search field. Restarts the debounce timer before querying the server.
    func scheduleSearch() {
        let query = currentSearchQuery
        if query.isEmpty {
            cancelTimer("search-debounce")
            searchLoader.run(query)
            return
        }
        later("search-debounce", after: .milliseconds(250)) { [weak self] in
            guard let self else { return }
            self.searchLoader.run(self.currentSearchQuery)
        }
    }

    /// Immediately runs the current search query (filters changed, ⌘K handoff, Return, etc.).
    func runSearchNow(force: Bool = false) {
        cancelTimer("search-debounce")
        searchLoader.run(currentSearchQuery, force: force)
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
