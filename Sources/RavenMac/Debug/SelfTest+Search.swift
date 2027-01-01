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
        await checkReviewPoints()
        await checkReviewGaps()
    }

    /// Cases the first round of checks above did not reach.
    private static func checkReviewGaps() async {
        // A message held at the seam is still edited and deleted like any other.
        var held = ChannelWindow()
        held.replaceAround(MessagePage(messages: [message(10)], hasOlder: true, hasNewer: true))
        held.isLoadingNewer = true
        held.apply(.messageCreated(message(14)))
        held.apply(.messageCreated(message(15)))
        held.apply(.messageDeleted(channelID: "general", messageID: "m14"))
        held.apply(.messageEdited(MessageEdit(
            channelID: "general", messageID: "m15", html: "<p>new</p>", plainText: "new", isEdited: true, isThread: false,
            reactions: [])))
        held.append(MessagePage(messages: [message(13)], hasOlder: false), after: "m10")
        check("review 1c: a held message that was deleted or edited meanwhile comes out that way",
              held.items.map(\.id) == ["m10", "m13", "m15"] && held.items.last?.message.plainText == "new")

        // A page that arrives while the reconnect refresh runs stays.
        var raced = ChannelWindow()
        raced.replaceAround(MessagePage(messages: [message(10), message(11)], hasOlder: true, hasNewer: true))
        raced.append(MessagePage(messages: [message(12)], hasOlder: false, hasNewer: true), after: "m11")
        raced.applyRefreshedSlice(
            MessagePage(messages: [message(10), message(11)], hasOlder: false, hasNewer: true),
            oldestID: "m10", newestPosition: message(11).position)
        check("review 2c: the refresh keeps a newer page that arrived meanwhile", raced.items.map(\.id) == ["m10", "m11", "m12"])

        func reconnected(slice: ClosedRange<Int>, gone: Set<Int>) async -> [TranscriptItem] {
            let session = syntheticSession(client: SearchFakeSite.client { history($0, gone: gone) })
            session.select("general")
            await wait("review 2: latest page is in") { session.windows["general"]?.isLoaded == true }
            session.replaceWindow(MessagePage(messages: slice.map { message($0) }, hasOlder: true, hasNewer: true), in: "general")
            session.handle(.connected(isReconnect: true))
            await pause(400)
            defer { session.stop() }
            return session.windows["general"]?.items ?? []
        }
        let long = await reconnected(slice: 1...150, gone: [])
        check("review 2d: a slice longer than one page is refreshed whole",
              long.count == 150 && long.last?.id == "m150" && long.last?.message.plainText == "M150")
        let headless = await reconnected(slice: 10...20, gone: [10])
        check("review 2e: a slice whose oldest message was deleted is still refreshed",
              headless.first?.id == "m011" && headless.count == 10)

        // Jumping to latest from far back asks for the latest page, not for the way back to the slice.
        let jumper = syntheticSession(client: SearchFakeSite.client { history($0, gone: []) })
        jumper.select("general")
        await wait("review 3: latest page is in") { jumper.windows["general"]?.isLoaded == true }
        jumper.replaceWindow(MessagePage(messages: (10...20).map { message($0) }, hasOlder: true, hasNewer: true), in: "general")
        func pageCalls() -> Int { SearchFakeSite.calls().count { $0.url!.path.contains("chat_stream") } }
        let callsBefore = pageCalls()
        jumper.jumpToLatest(in: "general")
        await wait("review 3: jumped") { jumper.windows["general"]?.hasNewer == false }
        check("review 3c: jump to latest is one page request", pageCalls() == callsBefore + 1)

        // A result in a slice that is still held, opened from another conversation, must not be thrown to the present.
        jumper.replaceWindow(MessagePage(messages: (10...20).map { message($0) }, hasOlder: true, hasNewer: true), in: "general")
        jumper.select("design")
        jumper.openConversation("general", parent: nil, at: "m15", focus: false)
        await pause(400)
        check("review 3d: a result in a kept slice stays on screen",
              jumper.reveal?.id == "m15" && jumper.windows["general"]?.items.contains { $0.id == "m15" } == true)

        // A slice is kept only while it is being read: opening the conversation anew and sending both go to the present.
        jumper.replaceWindow(MessagePage(messages: (10...20).map { message($0) }, hasOlder: true, hasNewer: true), in: "general")
        jumper.select("design")
        jumper.select("general")
        await wait("review 2f: opening the conversation anew goes to the present") {
            jumper.windows["general"]?.hasNewer == false && jumper.windows["general"]?.items.last?.id == "m400"
        }
        jumper.replaceWindow(MessagePage(messages: (10...20).map { message($0) }, hasOlder: true, hasNewer: true), in: "general")
        jumper.drafts["general"] = Session.Draft(text: "here")
        jumper.send(in: "general")
        await wait("review 2g: an own send goes to the present") {
            jumper.windows["general"]?.hasNewer == false && jumper.windows["general"]?.items.last?.id == "m400"
        }
        jumper.replaceWindow(MessagePage(messages: (10...20).map { message($0) }, hasOlder: true, hasNewer: true), in: "general")
        jumper.drafts["general"] = Session.Draft(files: [StagedFile(
            id: UUID(), url: URL(filePath: "/tmp/sample.pdf"), name: "sample.pdf", size: 10, isImage: false, thumbnail: nil,
            orientedSize: nil, status: .uploaded(UploadedFile(name: "f1", fileURL: "/private/files/sample.pdf", fileName: "sample.pdf", fileSize: 10)),
            isTemporaryFile: false, uploadID: nil)])
        jumper.send(in: "general")
        await wait("review 2h: sending a file goes to the present too") {
            jumper.windows["general"]?.hasNewer == false && jumper.windows["general"]?.items.last?.id == "m400"
        }
        jumper.stop()

        // ⌘F from outside drops the limit of ⇧⌘F from the results too, not only from the token.
        let limited = syntheticSession(client: SearchFakeSite.client { _ in .init(body: rowsJSON("a", 1)) })
        limited.show(.directMessages)
        limited.searchText = "x"
        limited.openSearch(in: "design")
        await wait("review 7: limited results are in") { limited.searchLoader.isLoaded }
        limited.show(.directMessages)
        limited.openSearch()
        await pause(200)
        check("review 7d: ⌘F from outside searches everywhere again", limited.searchLoader.activeQuery == limited.currentSearchQuery)
        limited.stop()

        // Leaving and coming back keeps paging alive.
        let paged = syntheticSession(client: SearchFakeSite.client { request in
            .init(body: rowsJSON(request.url!.absoluteString.contains("cursor_id") ? "b" : "a", 30))
        })
        paged.show(.directMessages)
        paged.openSearch()
        paged.searchAuthorID = "u1"
        paged.runSearchNow()
        await wait("review 5: first page is in") { paged.searchLoader.items.count == 30 }
        paged.leaveSearch()
        paged.show(.search)
        paged.searchLoader.loadMore()
        await pause(300)
        check("review 5b: after leaving and coming back, more results still load", paged.searchLoader.items.count == 60)
        paged.stop()

        // Both sides of the merge: a revealed slice and the pages after it get their link cards like any other page.
        let linked = syntheticSession(client: SearchFakeSite.client { request in
            guard request.url!.path.contains("get_newer_messages") else { return .init() }
            return .init(body: #"{"message": {"messages": [\#(msgJSON(21))], "has_new_messages": false, "previews": {"https://newer.example": null}}}"#)
        })
        linked.replaceWindow(
            MessagePage(messages: [message(20)], hasOlder: true, hasNewer: true, previews: ["https://around.example": nil]),
            in: "general")
        check("review 13a: a revealed slice brings its link previews", linked.linkPreviews.keys.contains("https://around.example"))
        await linked.loadNewer(in: "general")?.value
        check("review 13b: and so does the next newer page", linked.linkPreviews.keys.contains("https://newer.example"))
        linked.stop()

        // A send from far back that fails must not be taken for the same words I wrote long after the slice.
        let sender = syntheticSession(client: SearchFakeSite.client { request in
            guard request.httpMethod == "GET", request.url!.path.contains("get_messages") else { return nil }
            let mine = #"{"name":"m300","owner":"u0","creation":"2026-12-31 10:05:00.000000","text":"<p>ok</p>","content":"ok","channel_id":"general"}"#
            return .init(body: #"{"message": {"messages": [\#(mine)], "has_old_messages": false}}"#)
        })
        sender.select("general")
        await wait("review 14: latest page is in") { sender.windows["general"]?.isLoaded == true }
        sender.replaceWindow(MessagePage(messages: [message(10)], hasOlder: true, hasNewer: true), in: "general")
        sender.drafts["general"] = Session.Draft(text: "ok")
        sender.send(in: "general")
        await pause(400)
        check("review 14: a failed send from far back stays, whatever I said before",
              sender.outbox["general"]?.count == 1)
        sender.stop()
    }

    // The server for the checks below: messages 1 to 400, `gone` deleted while offline.
    private nonisolated static func history(_ request: URLRequest, gone: Set<Int>) -> SearchFakeSite.Entry {
        let url = request.url!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        func number(_ name: String) -> Int? { value(name).flatMap { Int($0.dropFirst()) } }
        let limit = value("limit").flatMap { Int($0) } ?? 30
        func body(_ numbers: [Int], older: Bool, newer: Bool) -> SearchFakeSite.Entry {
            let rows = numbers.reversed().map(msgJSON).joined(separator: ",")
            return .init(body: #"{"message": {"messages": [\#(rows)], "has_old_messages": \#(older), "has_new_messages": \#(newer)}}"#)
        }
        if url.path.contains("get_newer_messages"), let from = number("from_message") {
            // As Raven does: nothing at all from a message it no longer has.
            guard !gone.contains(from) else { return body([], older: false, newer: false) }
            let include = value("include_from_message") == "true"
            let all = (1...400).filter { !gone.contains($0) && (include ? $0 >= from : $0 > from) }
            return body(Array(all.prefix(limit)), older: false, newer: all.count > limit)
        }
        if url.path.contains("get_older_messages"), let from = number("from_message") {
            return body(Array((1..<from).suffix(limit)), older: from - limit > 1, newer: true)
        }
        if url.path.contains("get_messages") { return body(Array(371...400), older: true, newer: false) }
        return .init()
    }
    private nonisolated static func rowsJSON(_ prefix: String, _ count: Int) -> String {
        let list = (0..<count).map { jsonRow(id: "\(prefix)\($0)", content: "x", creation: String(format: "2026-12-31 10:00:%02d", 59 - $0)) }
        return #"{"message": [\#(list.joined(separator: ","))]}"#
    }
    /// Times the filter menu was built, which sorts every person and channel.
    static var filterMenuBuildsForChecks = 0

    private static func checkReviewPoints() async {
        // Point 1: Live message lost at the seam during final loadNewer & failed load after own send.
        do {
            var window = ChannelWindow()
            window.replaceAround(MessagePage(
                messages: [message(10), message(11), message(12)], hasOlder: true, hasNewer: true))
            window.isLoadingNewer = true
            let seamLive = message(14, by: "u1", "seam live")
            window.apply(.messageCreated(seamLive))
            window.append(MessagePage(messages: [message(13)], hasOlder: false, hasNewer: false), after: "m12")
            check("review 1a: live message during final loadNewer is kept",
                  window.items.map(\.id) == ["m10", "m11", "m12", "m13", "m14"])

            // Own send confirmed while detached and reload fails.
            var window2 = ChannelWindow()
            window2.replaceAround(MessagePage(
                messages: [message(10), message(11), message(12)], hasOlder: true, hasNewer: true))
            let own = message(15, by: "u0", "my own")
            window2.confirm(own, rowID: "local-15")
            window2.failLoad("offline")
            window2.append(MessagePage(messages: [message(13)], hasOlder: false, hasNewer: true), after: "m12")
            window2.append(MessagePage(messages: [message(14)], hasOlder: false, hasNewer: false), after: "m13")
            check("review 1b: confirmed own send survives failed reload until reaching present",
                  window2.items.contains { $0.message.id == "m15" })
        }

        // Point 2: Reconnect must keep the detached historical slice, not jump to the present.
        do {
            let client = SearchFakeSite.client { request in
                let url = request.url!.absoluteString
                if url.contains("get_all_channels") {
                    return .init(body: #"{"message": {"channels": [{"name": "general", "channel_name": "general", "type": "Public", "member_id": "m"}], "dm_channels": []}}"#)
                }
                if url.contains("get_newer_messages") {
                    // Return current slice (m10 edited, m11 deleted, m12 unchanged) with has_new_messages: true
                    let slice = #"[{"name":"m12","owner":"u1","creation":"2026-12-31 10:00:12.000000","text":"<p>M12</p>","content":"M12","channel_id":"general"},{"name":"m10","owner":"u1","creation":"2026-12-31 10:00:10.000000","text":"<p>Edited</p>","content":"Edited","is_edited":1,"channel_id":"general"}]"#
                    return .init(body: #"{"message": {"messages": \#(slice), "has_new_messages": true}}"#)
                }
                let latest = #"[{"name":"m308","owner":"u1","creation":"2026-12-31 10:05:08.000000","text":"<p>M308</p>","content":"M308","channel_id":"general"}]"#
                return .init(body: #"{"message": {"messages": \#(latest), "has_old_messages": true, "has_new_messages": false}}"#)
            }
            let session = syntheticSession(client: client)
            session.select("general")
            await wait("review 2: initial load") { session.windows["general"]?.isLoaded == true }
            session.replaceWindow(
                MessagePage(messages: [message(10), message(11), message(12)], hasOlder: true, hasNewer: true),
                in: "general")
            session.handle(.connected(isReconnect: true))
            await pause(250)
            check("review 2: reconnect keeps historical slice",
                  session.windows["general"]?.hasNewer == true
                  && session.windows["general"]?.items.contains { $0.id == "m10" } == true)
            check("review 2b: reconnect refreshes edits and deletes inside kept slice",
                  session.windows["general"]?.items.first { $0.id == "m10" }?.message.plainText == "Edited"
                  && session.windows["general"]?.items.contains { $0.id == "m11" } == false)
            session.stop()
        }

        // Point 3: Jump to latest with overlapping slice near present, and failure notice.
        do {
            let session = syntheticSession(client: SearchFakeSite.client { _ in nil })
            session.select("general")
            let slice = (295...302).map { message($0) }
            session.replaceWindow(MessagePage(messages: slice, hasOlder: true, hasNewer: true), in: "general")
            session.jumpToLatest(in: "general")
            await wait("review 3b: failed jump to latest shows notice") {
                session.notice?.hasPrefix("Couldn't jump to latest.") == true
            }
            session.stop()

            // Real TranscriptController test: slice overlaps latest page.
            let model = TranscriptModel()
            let controller = TranscriptController(model: model)
            let actions = TranscriptActions(
                loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in },
                react: { _, _ in }, openThread: { _ in }, openChannel: { _ in }, openInBrowser: { _ in },
                loadData: { _ in Data() }, replyInThread: { _ in }, threadAppeared: { _ in })
            let window = offscreenWindow(EmptyView(), width: 520, height: 220)
            window.contentView = controller.scrollView
            controller.scrollView.frame = NSRect(x: 0, y: 0, width: 520, height: 220)
            controller.scrollView.layoutSubtreeIfNeeded()
            let initial = (1...30).map { TranscriptItem(message: message($0, "line \($0) padding text for height"), id: "m\($0)") }
            func makeView(_ items: [TranscriptItem], hasNewer: Bool, jump: Int = 0) -> TranscriptView {
                TranscriptView(
                    channelID: "general", items: items, users: ["u1": User(id: "u1", fullName: "Bob")],
                    channelNames: [:], currentUserID: "u0", timeZone: .gmt,
                    hasOlder: true, isLoadingOlder: false, hasNewer: hasNewer, isLoadingNewer: false,
                    firstUnreadID: nil, threads: [:], onlineIDs: [], canCreateThread: false,
                    openThreadID: nil, reveal: nil, jumpToLatestCount: jump, actions: actions)
            }
            controller.update(makeView(initial, hasNewer: true))
            // Scroll so m22 (which IS in `latest` 20...45) is visible at the top, and post boundsChanged so the controller anchors to it.
            let clip = controller.scrollView.contentView
            let m22Y = controller.table.rect(ofRow: 21).minY
            clip.setBoundsOrigin(NSPoint(x: 0, y: m22Y))
            NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clip)
            await pause(100)
            let topBefore = clip.bounds.minY
            // Jump to latest: overlapping page reaches m45 with hasNewer == false.
            let latest = (20...45).map { TranscriptItem(message: message($0, "line \($0) padding text for height"), id: "m\($0)") }
            controller.update(makeView(latest, hasNewer: false, jump: 1))
            let bottomAfter = clip.bounds.maxY
            let contentBottom = controller.table.rect(ofRow: controller.rows.count - 1).maxY
            check("review 3a: jump to latest overlapping slice scrolls to bottom",
                  bottomAfter >= contentBottom)
            controller.stop()
            window.contentView = nil
        }

        // Point 4: Unread cleared when hasNewer turns false with no new row (empty tail).
        do {
            let model = TranscriptModel()
            let controller = TranscriptController(model: model)
            let seenIDs = OSAllocatedUnfairLock(initialState: [String]())
            let session = syntheticSession(client: SearchFakeSite.client { _ in
                .init(body: #"{"message": {"messages": [], "has_new_messages": false}}"#)
            })
            session.isWindowActive = true
            session.select("general")
            session.unread["general"] = 2
            let items = (1...5).map { message($0, by: "u1", "msg \($0)") }
            session.replaceWindow(MessagePage(messages: items, hasOlder: false, hasNewer: true), in: "general")
            let actions = TranscriptActions(
                loadOlder: {}, didSee: { msg in
                    seenIDs.withLock { $0.append(msg.id) }
                    session.didSee(msg)
                },
                retry: { _ in }, discard: { _ in }, reply: { _ in }, react: { _, _ in },
                openThread: { _ in }, openChannel: { _ in }, openInBrowser: { _ in },
                loadData: { _ in Data() }, replyInThread: { _ in }, threadAppeared: { _ in })
            let window = offscreenWindow(EmptyView(), width: 520, height: 400)
            window.contentView = controller.scrollView
            controller.scrollView.frame = NSRect(x: 0, y: 0, width: 520, height: 400)
            controller.isActive = { true }
            func makeView(_ hasNewer: Bool) -> TranscriptView {
                TranscriptView(
                    channelID: "general",
                    items: items.map { TranscriptItem(message: $0, id: $0.id) },
                    users: session.users, channelNames: [:], currentUserID: session.me.id, timeZone: session.site.timeZone,
                    hasOlder: false, isLoadingOlder: false, hasNewer: hasNewer, isLoadingNewer: false,
                    firstUnreadID: nil, threads: [:], onlineIDs: [], canCreateThread: false,
                    openThreadID: nil, reveal: nil, actions: actions)
            }
            controller.update(makeView(true))
            controller.reportSeen()
            await pause(100)
            check("review 4 pre: unread stays while hasNewer is true", session.unread["general"] == 2)
            // Now hasNewer flips false with NO new rows.
            session.replaceWindow(MessagePage(messages: items, hasOlder: false, hasNewer: false), in: "general")
            controller.update(makeView(false))
            await pause(150)
            check("review 4: unread clears when hasNewer turns false with empty tail", session.unread["general"] == nil)
            controller.stop()
            window.contentView = nil
            session.stop()
        }

        // Point 5: Returning to Search after Esc cancelled a filter-only search re-runs it (no endless spinner).
        do {
            let client = SearchFakeSite.client(held: true) { _ in
                .init(body: #"{"message": [\#(jsonRow(id: "r5", content: "ok", creation: "2026-12-31 10:00:00"))]}"#)
            }
            let session = syntheticSession(client: client)
            session.show(.search)
            session.searchAuthorID = "u1"
            session.runSearchNow()
            await wait("review 5: filter-only search started") { SearchFakeSite.calls().contains { $0.url!.absoluteString.contains("sqlite_search") } }
            session.leaveSearch()
            check("review 5 pre: cancelled leaves not loaded and not loading",
                  !session.searchLoader.isLoaded && !session.searchLoader.isLoading)
            SearchFakeSite.setHeld(false)
            // Release any held request from before.
            for _ in 0..<2 where SearchFakeSite.waitingCount() > 0 {
                SearchFakeSite.release(body: #"{"message": [\#(jsonRow(id: "r5", content: "ok", creation: "2026-12-31 10:00:00"))]}"#)
            }
            let before = SearchFakeSite.calls().count
            session.show(.search)
            await wait("review 5: returning to Search re-runs pending filter-only search") {
                SearchFakeSite.calls().count > before && session.searchLoader.isLoaded
            }
            session.stop()
        }

        // Point 7: ⌘K handoff clears all filters; ⌘F outside clears channel limit, inside keeps it.
        do {
            let session = syntheticSession(client: SearchFakeSite.client { _ in
                .init(body: #"{"message": []}"#)
            })
            session.searchAuthorID = "u1"
            session.searchChannelID = "design"
            session.searchKind = .files
            session.show(.directMessages)
            session.openSearch(query: "handoff")
            check("review 7a: ⌘K handoff clears From, In and kind",
                  session.searchAuthorID == nil && session.searchChannelID == nil
                  && session.searchKind == .messages && session.searchText == "handoff")

            session.show(.directMessages)
            session.searchChannelID = "design"
            session.openSearch()
            check("review 7b: ⌘F from outside Search clears earlier ⇧⌘F limit",
                  session.searchChannelID == nil)

            session.searchChannelID = "design"
            session.openSearch()
            check("review 7c: ⌘F inside Search keeps current limit",
                  session.searchChannelID == "design")
            session.stop()
        }

        // Point 8: Duplicate run skipped; old rows kept while new query loads (no blink); loadMore blocked while stale.
        do {
            let client = SearchFakeSite.client(held: true) { _ in
                .init(body: #"{"message": [\#(jsonRow(id: "r5", content: "ok", creation: "2026-12-31 10:00:00"))]}"#)
            }
            let session = syntheticSession(client: client)
            let loader = session.searchLoader
            loader.run(SearchQuery(text: "alpha"))
            await wait("review 8: alpha started") { SearchFakeSite.waitingQueries() == ["alpha"] }
            SearchFakeSite.release(query: "alpha", body: rowsJSON("a", SearchLoader.pageSize))
            await wait("review 8: alpha loaded") { loader.items.count == SearchLoader.pageSize && loader.hasMore }
            let callsAfterAlpha = SearchFakeSite.calls().count
            loader.run(SearchQuery(text: "alpha"))
            await pause(100)
            check("review 8a: identical completed query does not re-fetch",
                  SearchFakeSite.calls().count == callsAfterAlpha)

            loader.run(SearchQuery(text: "beta"))
            await wait("review 8: beta started") { SearchFakeSite.waitingQueries() == ["beta"] }
            check("review 8b: old rows stay visible until new query answers",
                  loader.items.first?.messageID == "a0" && loader.isLoading)
            let callsDuringBeta = SearchFakeSite.calls().count
            loader.loadMore()
            await pause(50)
            check("review 8c: loadMore blocked while showing stale rows",
                  SearchFakeSite.calls().count == callsDuringBeta)
            SearchFakeSite.release(query: "beta", body: #"{"message": [\#(jsonRow(id: "b1", content: "beta", creation: "2026-12-31 11:00:00"))]}"#)
            await wait("review 8d: beta replaces stale rows") { loader.items.map(\.messageID) == ["b1"] }
            await pause(100)
            // A queued next page would only go out now, with the old query's cursor.
            check("review 8e: and nothing was queued behind it", SearchFakeSite.calls().count == callsDuringBeta)
            session.stop()
        }

        // Point 9 & 12: Real NSEvents to off-screen window (⌘F, ↓ opens first, Return, Esc with text, Esc empty, Esc composing).
        do {
            let (session, _) = seededSession(client: SearchFakeSite.client { _ in
                .init(body: #"{"message": [\#(jsonRow(id: "k1", content: "<mark>hi</mark> one", creation: "2026-12-31 10:01:00", channel: "general")),\#(jsonRow(id: "k2", content: "<mark>hi</mark> two", creation: "2026-12-31 10:00:00", channel: "design"))]}"#)
            })
            session.go(to: "dm1")
            guard let (window, host) = realWindow(session, width: 1180, height: 740) else {
                return check("review 12: off-screen window created", false)
            }
            (window as? OffscreenWindow)?.looksKey = true
            await pause(500)
            func sendKey(_ chars: String, flags: NSEvent.ModifierFlags = [], code: UInt16) {
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil,
                    characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
                window.sendEvent(event)
            }

            // Simulate ⌘F action (SwiftUI menu shortcuts don't always dispatch via window.sendEvent without NSMenu).
            session.openSearch()
            await pause(400)
            let fieldResponder = window.firstResponder as? NSTextView
            check("review 12a: ⌘F opens Search and focuses field", session.area == .search && fieldResponder?.isFieldEditor == true)

            let builds = filterMenuBuildsForChecks
            for text in ["h", "hi", "hit", "hi"] {
                session.searchText = text
                await pause(60)
            }
            check("review 10: typing does not build the filter menu again", builds > 0 && filterMenuBuildsForChecks == builds)
            session.runSearchNow()
            await wait("review 12: results loaded") { session.searchLoader.items.map(\.id) == ["k1", "k2"] }
            await pause(300)

            // Ensure field has focus, then press ↓ (keyCode 125).
            if let field = fieldResponder { window.makeFirstResponder(field) }
            await pause(100)
            sendKey("\u{F701}", code: 125)
            await pause(300)
            check("review 9: ↓ from field selects AND opens first result",
                  session.openedRow == "k1" && session.selectedID == "general")
            check("review 9b: and the list has the keys", window.firstResponder is NSTableView)

            // A row selected but not shown, so that Return has something to do.
            session.openedRow = "k2"
            await pause(100)
            sendKey("\r", code: 36)
            await pause(200)
            check("review 12b: Return opens selected result", session.selectedID == "design")

            // Esc while composing (marked text) must NOT clear search or leave Search.
            if let field = window.firstResponder as? NSTextView ?? fieldResponder {
                _ = window.makeFirstResponder(field)
                field.setMarkedText("न", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                await pause(100)
                let wasMarked = field.hasMarkedText()
                sendKey("\u{1b}", code: 53)
                await pause(200)
                check("review 12c: Esc while composing does not leave Search or clear text",
                      wasMarked && session.area == .search && session.searchText == "hi")
                field.unmarkText()
            } else {
                check("review 12c: found search field text view", false)
            }

            // Use a fresh focus on the search field via ⌘F action (openSearch).
            session.searchText = "hi"
            session.openSearch()
            await pause(250)
            sendKey("\u{1b}", code: 53)
            await pause(250)
            check("review 12d: Esc with text clears query and stays in Search",
                  session.area == .search && session.searchText.isEmpty)

            // Esc without text leaves Search back to previous area.
            sendKey("\u{1b}", code: 53)
            await pause(250)
            check("review 12e: Esc without text leaves Search",
                  session.area == .directMessages)

            window.orderOut(nil)
            window.contentView = nil
            session.stop()
        }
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

        // 5. Empty query with Files or Links kind lists newest items.
        let emptyFiles = try? await alice.client.search(SearchQuery(kind: .files), limit: 5)
        check("search live: empty query with Files lists files", emptyFiles?.results.isEmpty == false)
        let emptyLinks = try? await alice.client.search(SearchQuery(kind: .links), limit: 5)
        check("search live: empty query with Links lists links", emptyLinks?.results.isEmpty == false)

        // 6. Special characters against the real server never fail or crash.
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
