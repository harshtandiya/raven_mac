import Observation
import RavenKit

/// A list that loads page by page: Threads, Notifications, Saved.
@Observable
final class PagedList<Item: Identifiable> where Item.ID == String {
    var items: [Item] = []
    private(set) var hasMore = false
    private(set) var isLoading = false
    /// Loaded at least once, so an empty list is really empty.
    private(set) var isLoaded = false
    private(set) var error: String?
    /// Goes up with every reload. An answer that belongs to an earlier one is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let page: @MainActor (_ last: Item?, _ offset: Int, _ limit: Int) async throws -> [Item]
    private static var pageSize: Int { 30 }

    init(_ page: @escaping @MainActor (_ offset: Int, _ limit: Int) async throws -> [Item]) {
        self.page = { _, offset, limit in try await page(offset, limit) }
    }

    /// For a server that takes the last row shown as the place to go on from. `last` is nil for the first page.
    init(after page: @escaping @MainActor (_ last: Item?, _ offset: Int, _ limit: Int) async throws -> [Item]) { self.page = page }

    /// Fetches the start again, as far as the list reaches. What is shown stays until the answer is there.
    func reload() {
        generation += 1
        // ponytail: past 100 loaded rows the tail is dropped and loads again at the end of the list.
        load(from: 0, limit: min(max(items.count, Self.pageSize), 100))
    }

    /// For another filter: the old rows do not belong to it.
    func restart() {
        items = []
        isLoaded = false
        hasMore = false
        reload()
    }

    func loadMore() {
        guard hasMore, !isLoading else { return }
        load(from: items.count, limit: Self.pageSize)
    }

    /// Tries again where it failed.
    func retry() { if items.isEmpty { reload() } else { load(from: items.count, limit: Self.pageSize) } }

    #if DEBUG
    func setForChecks(rows: [Item], hasMore: Bool) { generation += 1; (items, isLoaded, isLoading, self.hasMore, error) = (rows, true, false, hasMore, nil) }
    #endif

    private func load(from offset: Int, limit: Int) {
        let started = generation
        isLoading = true
        error = nil
        Task {
            do {
                let found = try await page(offset == 0 ? nil : items.last, offset, limit)
                guard started == generation else { return }
                // Something new at the top shifts the rows, so a later page can repeat one.
                var seen = Set(offset == 0 ? [] : items.map(\.id))
                items = (offset == 0 ? [] : items) + found.filter { seen.insert($0.id).inserted }
                hasMore = found.count >= limit
                isLoaded = true
            } catch {
                guard started == generation else { return }
                self.error = error.userText
            }
            isLoading = false
        }
    }
}
