#if DEBUG
import AppKit
import os
@testable import RavenKit
import SwiftUI

/// Controlled HTTP stub that records peak concurrent search requests and lets checks hold/release calls.
nonisolated final class SearchFakeSite: URLProtocol, @unchecked Sendable {
    struct Entry {
        var status = 200
        var body = #"{"message": []}"#
    }

    private struct State: @unchecked Sendable {
        var handler: (@Sendable (URLRequest) -> Entry?)?
        var held: Bool = false
        var waiting: [SearchFakeSite] = []
        var calls: [URLRequest] = []
        var inFlight = 0
        var maxInFlight = 0
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func client(held: Bool = false, _ handler: @escaping @Sendable (URLRequest) -> Entry?) -> RavenClient {
        state.withLock {
            $0 = State(handler: handler, held: held)
        }
        return RavenClient(
            credentials: Credentials(siteURL: URL(string: "http://127.0.0.1:9")!, apiKey: "", apiSecret: ""),
            session: SiteHTTP.makeSession(protocolClasses: [SearchFakeSite.self]))
    }

    static func setHeld(_ held: Bool) { state.withLock { $0.held = held } }
    static func calls() -> [URLRequest] { state.withLock { $0.calls } }
    static func waitingCount() -> Int { state.withLock { $0.waiting.count } }
    static func maxInFlight() -> Int { state.withLock { $0.maxInFlight } }

    static func waitingQueries() -> [String] {
        state.withLock { state in
            state.waiting.map {
                URLComponents(url: $0.request.url!, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "query" }?.value ?? ""
            }
        }
    }

    static func release(query: String, status: Int = 200, body: String) {
        let item: SearchFakeSite? = state.withLock { state in
            guard let idx = state.waiting.firstIndex(where: {
                URLComponents(url: $0.request.url!, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "query" }?.value == query
            }) else { return nil }
            return state.waiting.remove(at: idx)
        }
        item?.finish(status: status, body: body)
    }

    static func release(at index: Int = 0, status: Int = 200, body: String) {
        let item: SearchFakeSite? = state.withLock { state in
            guard state.waiting.count > index else { return nil }
            return state.waiting.remove(at: index)
        }
        item?.finish(status: status, body: body)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func stopLoading() {
        Self.state.withLock { state in
            if let idx = state.waiting.firstIndex(where: { $0 === self }) {
                state.waiting.remove(at: idx)
            }
            if state.inFlight > 0 { state.inFlight -= 1 }
        }
    }

    override func startLoading() {
        let (isHeld, entry) = Self.state.withLock { state -> (Bool, Entry?) in
            state.calls.append(request)
            state.inFlight += 1
            state.maxInFlight = max(state.maxInFlight, state.inFlight)
            if state.held {
                state.waiting.append(self)
                return (true, nil)
            }
            return (false, state.handler?(request))
        }
        if !isHeld {
            if let entry {
                finish(status: entry.status, body: entry.body)
            } else {
                Self.state.withLock { if $0.inFlight > 0 { $0.inFlight -= 1 } }
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            }
        }
    }

    private func finish(status: Int, body: String) {
        Self.state.withLock { if $0.inFlight > 0 { $0.inFlight -= 1 } }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension SelfTest {
    static func checkSearch() async {
        await checkSearchConcurrencyAndDrops()
        await checkSearchPaging120()
        await checkSearchFiltersAndErrors()
        await checkDeepRevealAndPaging()
        await checkSearchKeyboardAndSwitcher()
    }

    private nonisolated static func jsonRow(id: String, content: String, creation: String, channel: String = "general", parent: String? = nil, isThreadMessage: Bool = false) -> String {
        let parentVal = parent ?? channel
        return """
        {"id":"Raven Message:\(id)","name":"\(id)","content":"\(content)","channel_id":"\(channel)","parent_channel_id":"\(parentVal)","is_thread_message":\(isThreadMessage ? 1 : 0),"is_thread":0,"is_direct_message":0,"author":"u1","creation":"\(creation)","message_type":"Text"}
        """
    }

    private static func checkSearchConcurrencyAndDrops() async {
        let client = SearchFakeSite.client(held: true) { _ in nil }
        let session = syntheticSession(client: client)
        let loader = session.searchLoader

        // Fast typing: fire several rapid queries while the first is in flight.
        loader.run(SearchQuery(text: "first"))
        await wait("search: first request started") { SearchFakeSite.calls().count == 1 }
        loader.run(SearchQuery(text: "second"))
        loader.run(SearchQuery(text: "third"))
        loader.run(SearchQuery(text: "final"))
        await pause(120)
        check("search: at most one request runs at a time", SearchFakeSite.maxInFlight() <= 1)

        // Release whatever is currently waiting (if URLSession didn't cancel "first" yet), then verify "final" wins.
        if SearchFakeSite.waitingQueries().contains("first") {
            SearchFakeSite.release(query: "first", body: #"{"message": [\#(jsonRow(id: "stale", content: "old", creation: "2026-12-31 09:00:00"))]}"#)
        }
        await wait("search: final request runs") { SearchFakeSite.waitingQueries() == ["final"] }
        check("search: still at most one request in flight during fast typing", SearchFakeSite.maxInFlight() <= 1)
        SearchFakeSite.release(query: "final", body: #"{"message": [\#(jsonRow(id: "winner", content: "<mark>final</mark> hit", creation: "2026-12-31 10:00:00"))]}"#)
        await wait("search: only last query results show") { loader.items.map(\.messageID) == ["winner"] }
        session.stop()
    }

    private static func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    private static func checkSearchPaging120() async {
        // 120 rows newest first; some share identical timestamps to verify cursor_id tie breaking.
        let allRows: [(id: String, creation: String)] = (0..<120).reversed().map { i in
            let second = i / 2
            let id = String(format: "msg-%03d", i)
            let creation = String(format: "2026-12-31 10:%02d:%02d.000000", second / 60, second % 60)
            return (id, creation)
        }
        let client = SearchFakeSite.client { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let limit = Int(items.first { $0.name == "limit" }?.value ?? "30") ?? 30
            let cursorCreation = items.first { $0.name == "cursor_creation" }?.value
            let cursorID = items.first { $0.name == "cursor_id" }?.value
            let filtered = allRows.filter { row in
                guard let cursorCreation, let cursorID else { return true }
                let docID = "Raven Message:\(row.id)"
                return row.creation < cursorCreation || (row.creation == cursorCreation && docID < cursorID)
            }
            let page = Array(filtered.prefix(limit))
            let json = page.map { jsonRow(id: $0.id, content: "hit", creation: $0.creation) }.joined(separator: ",")
            return .init(body: #"{"message": [\#(json)]}"#)
        }
        let session = syntheticSession(client: client)
        let loader = session.searchLoader
        loader.run(SearchQuery(text: "hit"))
        await wait("search paging: page 1 loaded") { loader.items.count == 30 && loader.hasMore }
        for expected in [60, 90, 120] {
            loader.loadMore()
            await wait("search paging: \(expected) loaded") { loader.items.count == expected }
        }
        check("search paging: 120 hits each once in order with tied timestamps",
              loader.items.map(\.messageID) == allRows.map(\.id) && Set(loader.items.map(\.id)).count == 120)
        loader.loadMore()
        await wait("search paging: ends cleanly") { !loader.hasMore }
        session.stop()
    }

    private static func checkSearchFiltersAndErrors() async {
        // Offline
        var client = SearchFakeSite.client { _ in nil }
        var session = syntheticSession(client: client)
        session.searchText = "offline"
        session.runSearchNow()
        await wait("search offline: shows plain error and keeps query") {
            session.searchLoader.error?.contains("connection") == true && session.searchText == "offline"
        }
        session.stop()

        // 404 & 417 missing method & 417 index missing
        client = SearchFakeSite.client { request in
            if request.url!.absoluteString.contains("missing404") {
                return .init(status: 404, body: #"{"message": "Not Found"}"#)
            }
            if request.url!.absoluteString.contains("index417") {
                return .init(status: 417, body: #"{"exception": "SQLiteSearchIndexMissingError: Search index does not exist. Please build the index first."}"#)
            }
            if request.url!.absoluteString.contains("method417") {
                return .init(status: 417, body: #"{"exception": "AttributeError: module 'raven.api.search' has no attribute 'sqlite_search'"}"#)
            }
            return .init(status: 200, body: #"{"message": [\#(jsonRow(id: "f1", content: "filtered", creation: "2026-12-31 10:00:00"))]}"#)
        }
        session = syntheticSession(client: client)
        session.searchText = "missing404"
        session.runSearchNow()
        await wait("search 404: clear message") { session.searchLoader.error == "Search isn't available on this site." }

        session.searchText = "index417"
        session.runSearchNow()
        await wait("search 417 index missing: clear message") { session.searchLoader.error?.contains("still being set up") == true }

        session.searchText = "method417"
        session.runSearchNow()
        await wait("search 417 missing method: clear message") { session.searchLoader.error == "Search isn't available on this site." }

        // Filters alone, with query, removed again
        session.searchText = "   "
        session.searchAuthorID = "u1"
        session.runSearchNow()
        await wait("search filter alone: loads results") { session.searchLoader.items.map(\.messageID) == ["f1"] }
        session.searchText = "ok"
        session.searchChannelID = "design"
        session.runSearchNow()
        await wait("search filter + query: loads results") { session.searchLoader.items.map(\.messageID) == ["f1"] }
        session.clearSearchFilters()
        session.runSearchNow()
        await wait("search clear filters: keeps query results") {
            session.searchAuthorID == nil && session.searchChannelID == nil && session.searchKind == .messages && session.searchLoader.items.count == 1
        }
        session.searchText = "   "
        session.runSearchNow()
        check("search empty spaces without filters clears list", session.searchLoader.items.isEmpty && session.currentSearchQuery.isEmpty)
        session.stop()
    }

    private nonisolated static func msgJSON(_ n: Int) -> String {
        String(format: #"{"name":"m%03d","owner":"u1","creation":"2026-12-31 10:%02d:%02d.000000","text":"<p>M%03d</p>","content":"M%03d","channel_id":"general"}"#,
               n, n / 60, n % 60, n, n)
    }

    private static func checkDeepRevealAndPaging() async {
        let client = SearchFakeSite.client { request in
            let url = request.url!.absoluteString
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let base = items.first { $0.name == "base_message" }?.value
            let from = items.first { $0.name == "from_message" }?.value
            if url.contains("get_messages"), base == "deleted-id" {
                let latest = [308, 307, 306].map(msgJSON).joined(separator: ",")
                return .init(body: #"{"message": {"messages": [\#(latest)], "has_old_messages": true, "has_new_messages": false}}"#)
            }
            if url.contains("get_messages"), base == "m010" {
                // Newest first in server response: m012, m011, m010, m009, m008
                let slice = [12, 11, 10, 9, 8].map(msgJSON).joined(separator: ",")
                return .init(body: #"{"message": {"messages": [\#(slice)], "has_old_messages": true, "has_new_messages": true}}"#)
            }
            if url.contains("get_older_messages"), from == "m008" {
                let slice = [7, 6, 5].map(msgJSON).joined(separator: ",")
                return .init(body: #"{"message": {"messages": [\#(slice)], "has_old_messages": true}}"#)
            }
            if url.contains("get_older_messages") {
                return .init(body: #"{"message": {"messages": [], "has_old_messages": false}}"#)
            }
            if url.contains("get_newer_messages"), from == "m012" {
                let slice = [15, 14, 13].map(msgJSON).joined(separator: ",")
                return .init(body: #"{"message": {"messages": [\#(slice)], "has_new_messages": true}}"#)
            }
            if url.contains("get_newer_messages"), from == "m015" {
                return .init(body: #"{"message": {"messages": [], "has_new_messages": false}}"#)
            }
            if url.contains("get_newer_messages"), from == "m014" {
                let slice = [msgJSON(15)].joined(separator: ",")
                return .init(body: #"{"message": {"messages": [\#(slice)], "has_new_messages": false}}"#)
            }
            let latest = [308, 307, 306].map(msgJSON).joined(separator: ",")
            return .init(body: #"{"message": {"messages": [\#(latest)], "has_old_messages": true, "has_new_messages": false}}"#)
        }
        let session = syntheticSession(client: client)
        session.isWindowActive = true
        session.mentions["general"] = ["m308"]
        session.unread["general"] = 3
        session.select("general")
        await wait("deep reveal: initial latest page loaded") { session.windows["general"]?.items.map(\.id) == ["m306", "m307", "m308"] }

        // Deleted message: clear notice, no endless loading.
        session.scroll(to: "deleted-id", in: "general")
        await wait("deep reveal: deleted message shows clear notice") {
            session.notice == "That message was deleted or isn't available."
        }

        // Far back message: loads around it with hasOlder and hasNewer.
        session.scroll(to: "m010", in: "general")
        await wait("deep reveal: loads around m010") {
            session.reveal?.id == "m010" && session.windows["general"]?.hasOlder == true && session.windows["general"]?.hasNewer == true
        }
        // Live message must NOT drop into the middle while hasNewer is true.
        session.handle(.messageCreated(message(999, by: "u1", "live")))
        check("deep reveal: live message does not enter detached historical window",
              session.windows["general"]?.items.contains { $0.id == "m999" } == false)
        // didSee in a historical slice must NOT clear unread or mentions.
        if let m010 = session.windows["general"]?.items.first(where: { $0.id == "m010" })?.message {
            session.didSee(m010)
        }
        check("deep reveal: viewing history does not mark unread or mentions read",
              session.unread["general"] == 3 && session.mentions["general"] == ["m308"])

        await session.loadOlder(in: "general")?.value
        check("deep reveal: older page prepends cleanly",
              session.windows["general"]?.items.map(\.id) == ["m005", "m006", "m007", "m008", "m009", "m010", "m011", "m012"])
        await session.loadNewer(in: "general")?.value
        check("deep reveal: newer page appends cleanly",
              session.windows["general"]?.items.map(\.id) == ["m005", "m006", "m007", "m008", "m009", "m010", "m011", "m012", "m013", "m014", "m015"])
        await session.loadNewer(in: "general")?.value
        check("deep reveal: newer paging stops cleanly on empty tail", session.windows["general"]?.hasNewer == false)

        // Jump to latest reloads present.
        session.load("general")
        await wait("deep reveal: reloaded latest") { session.windows["general"]?.items.map(\.id) == ["m306", "m307", "m308"] }
        session.scroll(to: "m010", in: "general")
        await wait("deep reveal: detached again") { session.windows["general"]?.hasNewer == true }
        session.jumpToLatest(in: "general")
        await wait("deep reveal: jump to latest restores present") {
            session.windows["general"]?.hasNewer == false && session.windows["general"]?.items.map(\.id) == ["m306", "m307", "m308"]
        }
        session.stop()
    }

    private static func checkSearchKeyboardAndSwitcher() async {
        let (session, root) = seededSession(client: SearchFakeSite.client { _ in
            .init(body: #"{"message": [\#(jsonRow(id: "s1", content: "<mark>hello</mark>", creation: "2026-12-31 10:00:00"))]}"#)
        })
        session.go(to: "general")
        session.openSearch()
        check("search keyboard: ⌘F opens search and remembers previous area",
              session.area == .search && session.areaBeforeSearch == .workspace("Acme"))
        session.searchText = "hello"
        session.runSearchNow()
        await wait("search keyboard: result loaded") { session.searchLoader.items.map(\.id) == ["s1"] }
        session.open(session.searchLoader.items[0], focus: false)
        check("search keyboard: opening result keeps area Search", session.area == .search && session.openedRow == "s1")

        // Leave search returns to previous area.
        session.leaveSearch()
        check("search keyboard: leaving search returns to previous area", session.area == .workspace("Acme"))

        // ⇧⌘F in channel vs thread.
        session.go(to: "general")
        session.searchInCurrentConversation()
        check("search ⇧⌘F: limits to current channel", session.area == .search && session.searchChannelID == "general")
        session.leaveSearch()
        session.openThread(root)
        session.focusComposer(root.id)
        session.searchInCurrentConversation()
        check("search ⇧⌘F: limits to active thread", session.area == .search && session.searchChannelID == root.id)
        session.stop()
    }

    // MARK: Live server checks

    static func checkSearchLive(_ aliceLogin: Credentials, _ bobLogin: Credentials) async {
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier()),
              let dm = alice.channels.values.first(where: { $0.isDirectMessage && $0.peerID == bob.me.id })?.id,
              let room = alice.channels.values.first(where: { $0.name == "general" && $0.kind == .public && !$0.isDirectMessage && $0.isMember && bob.channels[$0.id]?.isMember == true })?.id
        else { return check("search live: sessions open", false) }
        defer { alice.stop(); bob.stop() }

        let marker = "srch\(Int.random(in: 100_000...999_999))"
        var toDelete: [(Credentials, String)] = []
        var channelsToDelete: [(Credentials, String)] = []

        // Helper: POST / PUT / DELETE straight against the local site (never logs keys).
        func rest(_ login: Credentials, _ path: String, method: String = "GET", body: [String: Any]? = nil) async -> (Int, Any?) {
            guard let url = URL(string: path, relativeTo: login.siteURL)?.absoluteURL else { return (0, nil) }
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.setValue("token \(login.apiKey):\(login.apiSecret)", forHTTPHeaderField: "Authorization")
            if let body {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            }
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse else { return (0, nil) }
            return (http.statusCode, try? JSONSerialization.jsonObject(with: data))
        }

        // Edits a newly sent message so RavenSearch.index_doc_now indexes it immediately on Frappe 17.
        func sendAndIndex(_ login: Credentials, channel: String, text: String) async -> String? {
            guard let sent = try? await RavenClient(credentials: login).send(html: "<p>\(MessageHTML.escape(text))</p>", to: channel) else {
                return nil
            }
            toDelete.append((login, sent.id))
            _ = await rest(login, "/api/resource/Raven%20Message/\(sent.id)", method: "PUT", body: [
                "text": "<p>\(MessageHTML.escape(text)) indexed</p>",
                "is_edited": 1,
            ])
            return sent.id
        }

        // 1. Bob writes unique word in a channel, a DM, and a thread; Alice finds all 3 and opening lands on each.
        guard let rootMsg = try? await bob.client.messages(in: room, limit: 50).messages.first(where: { $0.isThread }) else {
            return check("search live: found a thread in general", false)
        }
        let chID = await sendAndIndex(bobLogin, channel: room, text: "\(marker) channel message")
        let dmID = await sendAndIndex(bobLogin, channel: dm, text: "\(marker) dm message")
        let thID = await sendAndIndex(bobLogin, channel: rootMsg.id, text: "\(marker) thread reply")
        check("search live: bob sent channel, dm, thread messages", chID != nil && dmID != nil && thID != nil)

        if let chID, let dmID, let thID {
            let page = try? await alice.client.search(SearchQuery(text: marker), limit: 10)
            let foundIDs = Set(page?.results.map(\.messageID) ?? [])
            check("search live: alice finds bob's channel, DM, and thread messages",
                  foundIDs.isSuperset(of: [chID, dmID, thID]))

            for result in page?.results ?? [] where [chID, dmID, thID].contains(result.messageID) {
                alice.open(result, focus: false)
                await wait("search live: opening \(result.messageID) lands on it") {
                    alice.reveal?.id == result.messageID
                }
            }
        }

        // 2. Private channel Alice is NOT in: Alice must not find Bob's message.
        let secretWord = "priv\(Int.random(in: 100_000...999_999))"
        if let workspace = alice.channels[room]?.workspace,
           let secretChannel = try? await bob.client.createChannel("srch-priv-\(secretWord)", kind: .private, about: "", in: workspace) {
            channelsToDelete.append((bobLogin, secretChannel.id))
            let secretMsgID = await sendAndIndex(bobLogin, channel: secretChannel.id, text: "\(secretWord) secret")
            check("search live: bob sent secret private message", secretMsgID != nil)
            let alicePage = try? await alice.client.search(SearchQuery(text: secretWord), limit: 10)
            check("search live: alice does not find private channel message", alicePage?.results.isEmpty == true)
        } else {
            check("search live: bob created private channel", false)
        }

        // 3. 300+ messages back in a temporary channel: open far back, page both directions with no gap or duplicate.
        let bulkWord = "bulk\(Int.random(in: 100_000...999_999))"
        if let workspace = alice.channels[room]?.workspace,
           let bulkChannel = try? await alice.client.createChannel("srch-bulk-\(bulkWord)", kind: .private, about: "", in: workspace) {
            channelsToDelete.append((aliceLogin, bulkChannel.id))
            let total = 345
            var sentIDs: [String] = []
            for batchStart in stride(from: 1, through: total, by: 1) {
                let text = "\(bulkWord) item \(batchStart)"
                if let msg = try? await alice.client.send(html: "<p>\(text)</p>", to: bulkChannel.id) {
                    sentIDs.append(msg.id)
                }
            }
            check("search live: seeded \(sentIDs.count) messages in temp channel", sentIDs.count == total)
            if sentIDs.count == total {
                await alice.refreshChannels()
                let targetID = sentIDs[40] // > 300 messages back, > 25 older messages too
                alice.select(bulkChannel.id)
                await wait("search live: bulk channel latest loaded") { alice.windows[bulkChannel.id]?.isLoaded == true }
                alice.scroll(to: targetID, in: bulkChannel.id)
                await wait("search live: revealed message 300 back") {
                    alice.reveal?.id == targetID && alice.windows[bulkChannel.id]?.hasOlder == true && alice.windows[bulkChannel.id]?.hasNewer == true
                }
                // Send a live message while detached; it must NOT appear in the middle.
                if let live = try? await alice.client.send(html: "<p>\(bulkWord) live tail</p>", to: bulkChannel.id) {
                    sentIDs.append(live.id)
                    alice.handle(.messageCreated(live))
                    check("search live: live message not dropped into detached window",
                          alice.windows[bulkChannel.id]?.items.contains { $0.id == live.id } == false)
                }
                // Page older to the very start.
                while alice.windows[bulkChannel.id]?.hasOlder == true {
                    guard let task = alice.loadOlder(in: bulkChannel.id) else { break }
                    await task.value
                }
                // Page newer all the way to the live tail.
                while alice.windows[bulkChannel.id]?.hasNewer == true {
                    guard let task = alice.loadNewer(in: bulkChannel.id) else { break }
                    await task.value
                }
                let loadedIDs = alice.windows[bulkChannel.id]?.items.map(\.id) ?? []
                // System "created this channel" message may be at index 0.
                let messageOnly = loadedIDs.filter { sentIDs.contains($0) }
                check("search live: bidirectional paging has no gap and no duplicate",
                      messageOnly == sentIDs && Set(loadedIDs).count == loadedIDs.count)
            }
        } else {
            check("search live: alice created bulk temp channel", false)
        }

        // 4. Paging 120 indexed hits in a temporary channel: each once in order.
        let pageWord = "pg\(Int.random(in: 100_000...999_999))"
        if let workspace = alice.channels[room]?.workspace,
           let pageChannel = try? await alice.client.createChannel("srch-pg-\(pageWord)", kind: .private, about: "", in: workspace) {
            channelsToDelete.append((aliceLogin, pageChannel.id))
            var indexedIDs: Set<String> = []
            for i in 1...120 {
                if let id = await sendAndIndex(aliceLogin, channel: pageChannel.id, text: "\(pageWord) hit \(i)") {
                    indexedIDs.insert(id)
                }
            }
            check("search live: seeded 120 indexed messages", indexedIDs.count == 120)
            var seen: [SearchResult] = []
            var cursor: SearchCursor?
            var pages = 0
            while pages < 10 {
                pages += 1
                guard let page = try? await alice.client.search(SearchQuery(text: pageWord, channelID: pageChannel.id), after: cursor, limit: 30) else { break }
                seen.append(contentsOf: page.results)
                if !page.hasMore || page.nextCursor == nil || page.results.isEmpty { break }
                cursor = page.nextCursor
            }
            check("search live: 120 hits paged once each in descending order",
                  seen.count == 120
                  && Set(seen.map(\.messageID)) == indexedIDs
                  && seen.map(\.createdAt) == seen.map(\.createdAt).sorted(by: >))
        }

        // 5. Special characters against the real server never fail or crash.
        var allOK = true
        for query in ["\"quoted", "*", "-", "AND", "NEAR(", "%", "👋", "नमस्ते", String(repeating: "a", count: 500), "!@#$^&*()"] {
            if (try? await alice.client.search(SearchQuery(text: query), limit: 5)) == nil {
                allOK = false
            }
        }
        check("search live: special queries return cleanly", allOK)

        // Clean up everything we created.
        var cleanupOK = true
        for (login, id) in toDelete {
            let (status, _) = await rest(login, "/api/resource/Raven%20Message/\(id)", method: "DELETE")
            if !(200..<300).contains(status) { cleanupOK = false }
        }
        for (login, channelID) in channelsToDelete {
            let (status, _) = await rest(login, "/api/resource/Raven%20Channel/\(channelID)", method: "DELETE")
            if !(200..<300).contains(status) { cleanupOK = false }
        }
        check("search live: cleaned up temporary channels and messages", cleanupOK)
    }
}
#endif
