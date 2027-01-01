#if DEBUG
import AppKit
import os
@testable import RavenKit
import SwiftUI

/// A site that answers from a table, in memory. A held call waits, so a check can choose the order of the answers.
nonisolated final class FakeSite: URLProtocol, @unchecked Sendable {
    private struct State {
        /// By the last part of the method name. A method that is not listed fails.
        var answers: [String: String] = [:]
        var held: Set<String> = []
        var waiting: [String: [FakeSite]] = [:]
        var calls: [String: Int] = [:]
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func client() -> RavenClient {
        state.withLock { $0 = State() }
        return RavenClient(
            credentials: Credentials(siteURL: URL(string: "http://127.0.0.1:9")!, apiKey: "", apiSecret: ""),
            session: SiteHTTP.makeSession(protocolClasses: [FakeSite.self]))
    }

    static func answer(_ method: String, _ message: String?) { state.withLock { $0.answers[method] = message } }
    static func hold(_ method: String) { _ = state.withLock { $0.held.insert(method) } }
    static func count(_ method: String) -> Int { state.withLock { $0.calls[method] ?? 0 } }

    /// Answers the held call number `index`, counted from the first that is still waiting.
    static func release(_ method: String, _ message: String?, at index: Int = 0) {
        // Nothing is waiting when the call a check expects was never made. The check says so.
        state.withLock { state in
            (state.waiting[method]?.count ?? 0) > index ? state.waiting[method]?.remove(at: index) : nil
        }?.reply(message)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let method = String(request.url?.path().split(separator: ".").last ?? "")
        let (isHeld, message) = Self.state.withLock { state in
            state.calls[method, default: 0] += 1
            let isHeld = state.held.contains(method)
            if isHeld { state.waiting[method, default: []].append(self) }
            return (isHeld, state.answers[method])
        }
        if !isHeld { reply(message) }
    }

    private func reply(_ message: String?) {
        let response = HTTPURLResponse(url: request.url!, statusCode: message == nil ? 500 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"message": \#(message ?? "null")}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// The state fixes of the redesign, each with the fault it is there for.
extension SelfTest {
    private static func summary(_ replies: Int) -> String { #"{"members": {"u0": {}}, "message_count": \#(replies)}"# }

    private static func pause(_ milliseconds: Int = 300) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    private static func activity(_ id: String) -> RealtimeEvent {
        .channelActivity(ChannelActivity(channelID: id, kind: .other, senderID: "u0", isDirectMessage: false, at: nil, preview: nil))
    }

    static func checkStateFixes() async {
        await checkPresenceTiming()
        await checkThreadState()
        await checkSummaryRaces()
        await checkChannelState()
        await checkJumps()
        await checkStopping()
    }

    private static func checkPresenceTiming() async {
        let session = syntheticSession(client: FakeSite.client())
        let report = "refresh_user_active_state"
        FakeSite.answer(report, "{}")
        session.isWindowActive = true
        await wait("presence: an active window reports") { FakeSite.count(report) == 1 }
        session.isWindowActive = false
        session.lastReport = .now - .seconds(599)
        session.isWindowActive = true
        await wait("presence: after a look elsewhere the next report is still on time") { FakeSite.count(report) == 2 }

        FakeSite.answer(report, nil)
        session.isWindowActive = false
        session.lastReport = .now - .seconds(700)
        session.isWindowActive = true
        await wait("presence: a report that fails is forgotten") { session.lastReport == nil }
        FakeSite.answer(report, "{}")
        let before = FakeSite.count(report)
        session.handle(.connected(isReconnect: true))
        await wait("presence: and goes out on reconnect") { FakeSite.count(report) == before + 1 }

        await session.leavePresenceBeforeQuit()
        check("quit: no timer is left that would say active again", session.timerKeys.isDisjoint(with: ["active", "away"]))
        session.stop()
    }

    private static func checkThreadState() async {
        var (session, root) = seededSession(client: FakeSite.client())
        let thread = root.id
        FakeSite.answer("get_all_threads", "[]")
        session.open("nobody-knows-this")
        await wait("threads: a thread with no known parent loads the list too") { session.threadList.isLoaded }

        session.area = .threads
        session.threadSearch = "database"
        session.show(.saved)
        check("threads: leaving the area drops the search", session.threadSearch.isEmpty)
        session.stop()

        // Partly read: the server still counts it, but my position is on its way.
        (session, root) = seededSession(client: FakeSite.client())
        FakeSite.answer("get_unread_threads", "[]")
        session.seed([reply(10, in: thread), reply(11, in: thread)], in: thread)
        session.unreadThreads[thread] = 2
        session.isWindowActive = true
        session.select("dm1")
        session.openThread(root)
        session.didSee(reply(10, in: thread))
        session.refetchUnreadThreads(after: .zero)
        await wait("unread threads: a refetch goes out") { FakeSite.count("get_unread_threads") > 0 }
        await pause()
        check("unread threads: replies below the read position stay unread", session.unreadThreads[thread] == 2)

        session.isWindowActive = false
        session.handle(.messageCreated(reply(12, in: thread)))
        check("unread threads: the divider of an unread thread does not move",
              session.firstUnreadIDs[thread] != reply(12, in: thread).id)
        session.stop()

        (session, root) = seededSession(client: FakeSite.client())
        FakeSite.answer("get_unread_threads", "[]")
        session.unreadThreads[thread] = 1
        session.handle(activity(thread))
        await wait("unread threads: one read on another device is cleared") { session.unreadThreads[thread] == nil }
        FakeSite.answer("get_all_channels", #"{"channels": [{"name": "fresh", "type": "Public", "member_id": "m"}], "dm_channels": []}"#)
        session.handle(activity("fresh"))
        await wait("channels: a new one is still found by the same event") { session.channels["fresh"] != nil }
        session.stop()
    }

    private static func checkSummaryRaces() async {
        let session = syntheticSession(client: FakeSite.client())
        let details = "get_thread_details"
        FakeSite.hold(details)
        session.loadSummary("t")
        await wait("summaries: the first request goes out") { FakeSite.count(details) == 1 }
        session.loadSummary("t")
        await wait("summaries: and the second") { FakeSite.count(details) == 2 }
        FakeSite.release(details, summary(5), at: 1)
        await wait("summaries: the newer answer shows") { session.threadSummaries["t"]?.replyCount == 5 }
        FakeSite.release(details, summary(1))
        await pause()
        check("summaries: an older answer does not overwrite it", session.threadSummaries["t"]?.replyCount == 5)

        session.threadAppeared("u")
        await wait("summaries: a row asks") { FakeSite.count(details) == 3 }
        session.handle(.threadReply(threadID: "u", parentID: nil, replyCount: 2, lastReplyAt: "2026-12-31 11:00:00"))
        await wait("summaries: a reply during the load asks again") { FakeSite.count(details) == 4 }
        FakeSite.release(details, summary(1))
        FakeSite.release(details, summary(2))
        await wait("summaries: and the count is the new one") { session.threadSummaries["u"]?.replyCount == 2 }

        session.seed([message(1)], in: "general")
        session.select("general")
        FakeSite.hold("create_thread")
        session.createThread(on: message(1))
        await wait("summaries: a thread is asked for") { FakeSite.count("create_thread") == 1 }
        session.select("design")
        FakeSite.release("create_thread", #"{"thread_id": "m1"}"#)
        await wait("summaries: its members load even if I moved on") { FakeSite.count(details) == 5 && session.thread == nil }
        session.stop()
    }

    private static func checkChannelState() async {
        var session = syntheticSession(client: FakeSite.client())
        session.mentions = ["general": ["m"]]
        session.open(notification("n", "m", in: "general"))
        check("mentions: opening one from Notifications takes it off the channel and the Dock", session.mentions["general"] == nil)

        let toggle = "toggle_pinned_channel"
        session.toggleFavourite("general")
        check("favourites: shows at once", session.pinnedIDs == ["general"])
        await wait("favourites: and is put back when the server says no") {
            session.pinnedIDs.isEmpty && session.notice?.hasPrefix("Couldn't change Favourites.") == true
        }
        FakeSite.answer(toggle, #"{"pinned_channels": [{"channel_id": "general"}, {"channel_id": "launch"}]}"#)
        session.toggleFavourite("general")
        await wait("favourites: the server's list wins") { session.pinnedIDs == ["general", "launch"] }

        FakeSite.answer("leave_channel", #""Ok""#)
        session.select("design")
        let revision = session.unreadRevision
        session.leave("design")
        await wait("leave: a private channel is gone, not one to join") {
            session.channels["design"] == nil && session.selectedID == nil
        }
        check("leave: an unread answer already on its way is dropped",
              session.unreadRevision > revision && session.unread["design"] == nil)
        session.leave("general")
        await wait("leave: a public one stays, not joined") { session.channels["general"]?.isMember == false }
        session.stop()

        // A private channel that goes takes its thread along, beside it or on its own page.
        for isPage in [false, true] {
            session = syntheticSession()
            var first = message(1)
            first.channelID = "design"
            session.seed([first], in: "design")
            session.seed([reply(2, in: first.id)], in: first.id)
            session.select("design")
            if isPage {
                session.show(.threads)
                session.openFromList(ThreadItem(id: first.id, root: first, replyCount: 1))
            } else {
                session.openThread(first)
            }
            session.setChannels(session.channels.values.filter { $0.id != "design" })
            check("channels: a lost channel closes its thread \(isPage ? "page" : "beside it")",
                  session.thread == nil && session.selectedID == nil && session.windows[first.id] == nil)
            session.stop()
        }
    }

    private static func checkJumps() async {
        let (session, root) = seededSession()
        session.select("design")
        session.select("dm1")
        session.scroll(to: "dm1-1", in: "dm1")
        check("reveal: a loaded message is shown at once", session.reveal?.id == "dm1-1")
        session.openThread(root)
        session.open(SavedItem(message: reply(3, in: "dm1")))
        check("reveal: a channel message closes a thread it has nothing to do with",
              session.thread == nil && session.reveal?.id == "dm1-3")

        // Only what is on screen, in a conversation I am in, gets read.
        session.isWindowActive = true
        session.seed([reply(1, in: "design")], in: "design")
        session.didSee(reply(1, in: "design"))
        check("read: a conversation that left the screen is not read", session.unread["design"] == 3)
        session.unread["news"] = 1
        session.select("news")
        session.seed([reply(1, in: "news")], in: "news")
        session.didSee(reply(1, in: "news"))
        check("read: a channel I have not joined is not read", session.unread["news"] == 1)
        session.stop()
    }

    private static func checkStopping() async {
        let session = syntheticSession(client: FakeSite.client())
        FakeSite.hold("get_messages")
        let load = session.load("general")
        session.later("soon", after: .seconds(60)) {}
        session.stop()
        check("stop: cancels loads and timers", load.isCancelled && session.timerKeys.isEmpty)
        session.later("late", after: .seconds(60)) {}
        check("stop: nothing is timed after it", session.timerKeys.isEmpty)
    }

    // MARK: Focus and columns

    private static func splitItems(_ host: NSView) -> [NSSplitViewItem] {
        views(NSSplitView.self, in: host).compactMap { $0.delegate as? NSSplitViewController }.flatMap(\.splitViewItems)
    }

    static func checkFocusAndColumns() async {
        var (session, root) = seededSession()
        session.select("dm1")
        guard var (window, host) = realWindow(session, width: 1400, height: 700) else { return }
        await pause(800)
        let tables = views(NSTableView.self, in: host)
        let areas = tables.first { $0.convert($0.bounds, to: nil).minX < 20 }
        let list = tables.first { $0.numberOfRows == 4 && $0 !== areas }
        guard let areas, let list else { return check("focus: the two lists are there", false) }
        func focused() -> String? { (window.firstResponder as? InputTextView)?.channelID }

        for table in [areas, list] {
            let name = table === areas ? "column 1" : "column 2"
            window.makeFirstResponder(table)
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "b", charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11)!
            anywhereIn(host)?.redirect(event)
            check("focus: typing in \(name) stays there", window.firstResponder === table)
        }
        // A selection that did not come from the mouse, as the keys and VoiceOver make it.
        window.makeFirstResponder(list)
        let start = session.selectedID
        list.selectRowIndexes([list.selectedRow == 0 ? 1 : 0], byExtendingSelection: false)
        await pause(600)
        check("focus: a row picked without the mouse keeps the list focused",
              session.selectedID != start && window.firstResponder === list)
        window.makeFirstResponder(list)
        session.selectNeighbor(1)
        await pause(600)
        check("focus: ⌥↓ moves on to the composer", focused() == session.selectedID)

        // Labels of column 1, with two digits, selected and so in the heavier type.
        session.notificationList.seed((10..<98).map { notification("n\($0)", "m\($0)", in: "general") })
        session.show(.notifications)
        session.notificationList.seed((10..<98).map { notification("n\($0)", "m\($0)", in: "general") })
        await pause(600)
        let needed = NSHostingView(rootView: AreaRow(title: "Notifications", icon: "bell", count: 88).fontWeight(.semibold))
            .fittingSize.width
        let room = areas.view(atColumn: 0, row: areas.selectedRow, makeIfNecessary: false)?.frame.width ?? 0
        print("      column 1: Notifications needs \(needed), has \(room), column \(areas.enclosingScrollView?.frame.width ?? 0)")
        check("column 1: every label fits with a two-digit count", needed <= room)
        window.orderOut(nil)
        session.stop()

        // The system shuts the thread panel. It is presented anew once, not for ever.
        (session, root) = seededSession()
        session.select("dm1")
        guard let made = realWindow(session, width: 1400, height: 700) else { return }
        (window, host) = made
        await pause(500)
        session.openThread(root)
        await pause(800)
        let panel = splitItems(host).first { $0.behavior == .inspector }
        panel?.isCollapsed = true
        await pause(800)
        check("panel: a first collapse is taken for a late one and undone", session.thread != nil && panel?.isCollapsed == false)
        panel?.isCollapsed = true
        await pause(800)
        check("panel: a second one closes the thread", session.thread == nil)

        window.orderOut(nil)
        session.stop()

        await checkSearchedList()
    }

    private static func anywhereIn(_ view: NSView) -> TypeAnywhereView? { views(TypeAnywhereView.self, in: view).first }

    /// A search over the loaded rows must not page through the whole history.
    private static func checkSearchedList() async {
        for query in ["", "nothing like this"] {
            let session = syntheticSession(client: FakeSite.client())
            session.notificationList.seed([notification("n", "m", in: "general")], hasMore: true)
            let window = offscreenWindow(NotificationList(session: session, query: query), width: 260, height: 500)
            window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
            window.orderFrontRegardless()
            await pause(600)
            let asked = FakeSite.count("get_notifications")
            check(query.isEmpty ? "lists: the end of a list asks for more" : "lists: a search does not page through the history",
                  query.isEmpty ? asked > 0 : asked == 0)
            window.orderOut(nil)
            window.contentView = nil
            session.stop()
        }
    }
}
#endif
