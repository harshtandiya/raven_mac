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
        /// What was posted, by the same names as `calls`.
        var bodies: [String: [String]] = [:]
        /// Every call in order: the method, what the address asks for, and what was posted.
        var log: [(method: String, text: String)] = []
        /// Of the newest client, in the port of its address.
        var port = 1000
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func client() -> RavenClient {
        let port = state.withLock { state in
            state = State(port: state.port + 1)
            return state.port
        }
        return RavenClient(
            credentials: Credentials(siteURL: URL(string: "http://127.0.0.1:\(port)")!, apiKey: "", apiSecret: ""),
            session: SiteHTTP.makeSession(protocolClasses: [FakeSite.self]))
    }

    static func answer(_ method: String, _ message: String?) { state.withLock { $0.answers[method] = message } }
    static func hold(_ method: String) { _ = state.withLock { $0.held.insert(method) } }
    static func count(_ method: String) -> Int { state.withLock { $0.calls[method] ?? 0 } }
    static func bodies(_ method: String) -> [String] { state.withLock { $0.bodies[method] ?? [] } }
    static var log: [(method: String, text: String)] { state.withLock { $0.log } }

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
        let full = String(request.url?.path().split(separator: "/").last ?? "")
        let method = String(full.split(separator: ".").last ?? "")
        let body = Self.body(of: request)
        let port = request.url?.port
        let (isHeld, message) = Self.state.withLock { state -> (Bool, String?) in
            // A session that was stopped still says "away". That is no call of the check that runs now.
            guard port == state.port else { return (false, nil) }
            state.calls[method, default: 0] += 1
            state.log.append((method, "\(request.url?.absoluteString.removingPercentEncoding ?? "") \(body)"))
            state.bodies[method, default: []].append(body)
            if full != method { state.calls[full, default: 0] += 1 }
            let isHeld = state.held.contains(full) || state.held.contains(method)
            if isHeld {
                if state.held.contains(full) { state.waiting[full, default: []].append(self) }
                if state.held.contains(method) { state.waiting[method, default: []].append(self) }
            }
            return (isHeld, state.answers[full] ?? state.answers[method])
        }
        if !isHeld { reply(message) }
    }

    /// URLSession hands a protocol the body as a stream.
    private static func body(of request: URLRequest) -> String {
        guard let stream = request.httpBodyStream else { return String(decoding: request.httpBody ?? Data(), as: UTF8.self) }
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable, case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(buffer, count: count)
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func reply(_ message: String?) {
        let response = HTTPURLResponse(url: request.url!, statusCode: message == nil ? 500 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // A document comes under "data", a method's answer under "message".
        let key = request.url?.path().contains("/api/resource/") == true ? "data" : "message"
        // The web app's page is a page, not a method's answer.
        let body = request.url?.path() == "/raven" ? message ?? "" : #"{"\#(key)": \#(message ?? "null")}"#
        client?.urlProtocol(self, didLoad: Data(body.utf8))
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
        await checkRedraws()
        await checkStartup()
    }

    /// Counts how often observation callbacks fire when nothing visible changed.
    private static func checkRedraws() async {
        func hits(_ body: () -> Void, after mutate: () -> Void) -> Int {
            let counter = OSAllocatedUnfairLock(initialState: 0)
            withObservationTracking(body) { counter.withLock { $0 += 1 } }
            mutate()
            return counter.withLock { $0 }
        }

        // 1a) Equal channel update -> channelNames
        let session = syntheticSession(client: FakeSite.client())
        let general = session.channels["general"]!
        let nameHits = hits { _ = session.channelNames } after: { session.channels["general"] = general }
        print("      perf: equal channel update -> channelNames hits = \(nameHits)")
        check("redraws: equal channel update does not touch channelNames", nameHits == 0)

        // 1a) holdUnread equal write -> unreadHolds
        session.select("general")
        let holdHits = hits { _ = session.unreadHolds } after: { session.holdUnread() }
        print("      perf: equal holdUnread() -> unreadHolds hits = \(holdHits)")
        check("redraws: equal holdUnread does not touch unreadHolds", holdHits == 0)

        // 1a) Notifier.setBadge equal write
        let notifier = Notifier()
        notifier.setBadge(3)
        let badgeBefore = NSApplication.shared.dockTile.badgeLabel
        notifier.setBadge(3)
        let badgeSame = NSApplication.shared.dockTile.badgeLabel
        notifier.setBadge(0)
        print("      perf: setBadge(3)=\(badgeBefore ?? "nil") repeat=\(badgeSame ?? "nil") clear=\(NSApplication.shared.dockTile.badgeLabel ?? "nil")")
        check("redraws: setBadge updates and clears the Dock badge",
              badgeBefore == "3" && badgeSame == "3" && NSApplication.shared.dockTile.badgeLabel == nil)

        // 1b) Draft typing: ChannelRow and DirectMessageRow (both unselected with/without draft)
        let otherChannel = session.channels["design"]!
        let dm1 = session.channels["dm1"]!
        let dm2 = session.channels["dm2"]!
        session.drafts["dm2"] = .init(text: "saved draft")
        check("redraws: unselected DM draft shows its flag and preview",
              session.hasDraft("dm2") && session.draftPreview("dm2") == "saved draft")
        session.select("dm1")
        func draftHits(_ mutate: () -> Void) -> (ch: Int, dm: Int, dmWithDraft: Int) {
            let ch = OSAllocatedUnfairLock(initialState: 0)
            let dm = OSAllocatedUnfairLock(initialState: 0)
            let dm2c = OSAllocatedUnfairLock(initialState: 0)
            withObservationTracking { _ = ChannelRow(session: session, channel: otherChannel).body } onChange: { ch.withLock { $0 += 1 } }
            withObservationTracking { _ = DirectMessageRow(session: session, channel: dm1).body } onChange: { dm.withLock { $0 += 1 } }
            withObservationTracking { _ = DirectMessageRow(session: session, channel: dm2).body } onChange: { dm2c.withLock { $0 += 1 } }
            mutate()
            return (ch.withLock { $0 }, dm.withLock { $0 }, dm2c.withLock { $0 })
        }
        let first = draftHits { session.drafts["dm1"] = .init(text: "a") }
        let second = draftHits { session.drafts["dm1"]?.text = "ab" }
        let third = draftHits { session.drafts["dm1"]?.text = "abc" }
        let last = draftHits { session.drafts["dm1"]?.text = "" }
        let reply = draftHits { session.drafts["dm1", default: .init()].replyTo = message(1) }
        print("      perf: draft first=\(first) second=\(second) third=\(third) last=\(last) reply=\(reply)")
        check("redraws: first and last letter touch row draft dependencies", first.ch == 1 && last.ch == 1)
        check("redraws: second and third letter do not touch row dependencies",
              second == (0, 0, 0) && third == (0, 0, 0))
        check("redraws: setting reply without text does not touch row dependencies", reply == (0, 0, 0))

        // Draft icon/preview through typing, switching, clearing, sending and whitespace.
        session.drafts["dm1"] = .init(text: "hello")
        check("redraws: active DM hides its own draft flag", !session.hasDraft("dm1"))
        session.select("general")
        check("redraws: switching away reveals the draft flag and preview",
              session.hasDraft("dm1") && session.draftPreview("dm1") == "hello")
        session.drafts["dm1"] = .init(text: "   ")
        check("redraws: whitespace-only draft clears the flag", !session.hasDraft("dm1") && session.draftPreview("dm1").isEmpty)
        session.drafts["dm1"] = .init(text: "hi")
        var sentWindow = ChannelWindow()
        _ = sentWindow.beginLoad()
        sentWindow.finishLoad([], hasOlder: false)
        session.setForChecks(window: sentWindow, in: "dm1")
        session.send(in: "dm1")
        check("redraws: sending clears the draft flag and preview", !session.hasDraft("dm1") && session.draftPreview("dm1").isEmpty)
        session.drafts["design"] = .init(text: "keep")
        session.drafts = [:]
        check("redraws: clearing all drafts clears flags and previews",
              session.draftIDs.isEmpty && session.inactiveDraftText.isEmpty)

        // 1c) Presence: MessageRow.body vs AuthorAvatar.body, setOnline equal & refreshPresence equal
        let model = TranscriptModel()
        model.users = session.users
        model.onlineIDs = ["u1"]
        let row = MessageRow(rowID: "r1", item: TranscriptItem(message: message(1, by: "u1"), id: "m1"), date: .now, isFirst: true, model: model)
        let avatar = AuthorAvatar(author: session.users["u1"], name: "Bob", authorID: "u1", model: model)
        let rowHits = hits { _ = row.body } after: { model.onlineIDs = ["u1", "u2"] }
        let avatarHits = hits { _ = avatar.body } after: { model.onlineIDs = ["u1"] }
        print("      perf: presence change -> MessageRow.body hits = \(rowHits), AuthorAvatar.body hits = \(avatarHits)")
        check("redraws: presence change does not rebuild MessageRow", rowHits == 0 && avatarHits == 1)

        session.onlineIDs = ["u1"]
        let setOnlineHits = hits { _ = session.onlineIDs } after: {
            session.setOnline("u1", true)
            session.setOnline("u9", false)
        }
        print("      perf: equal setOnline -> session.onlineIDs hits = \(setOnlineHits)")
        check("redraws: equal setOnline does not touch onlineIDs", setOnlineHits == 0)

        FakeSite.answer("get_active_users", #"["u1"]"#)
        let refreshCounter = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking { _ = session.onlineIDs } onChange: { refreshCounter.withLock { $0 += 1 } }
        session.refreshPresence()
        await wait("redraws: presence refresh answered") { FakeSite.count("get_active_users") == 1 }
        try? await Task.sleep(for: .milliseconds(50))
        let refreshHits = refreshCounter.withLock { $0 }
        print("      perf: equal refreshPresence -> session.onlineIDs hits = \(refreshHits)")
        check("redraws: equal refreshPresence does not touch onlineIDs", refreshHits == 0)

        session.stop()
    }

    private static func checkStartup() async {
        let siteURL = URL(string: "http://127.0.0.1:9")!
        let credentials = Credentials(siteURL: siteURL, apiKey: "k", apiSecret: "s")
        let meDoc = """
            {"name": "u0", "full_name": "Alice Tester", "pinned_channels": [{"channel_id": "general"}]}
            """
        let usersDoc = #"[{"name": "u0", "full_name": "Alice Tester"}]"#
        let channelsDoc = """
            {"channels": [{"name": "general", "channel_name": "general", "type": "Public", "workspace": "Acme"}], "dm_channels": []}
            """
        let spacesDoc = """
            [{"name": "Acme", "type": "Public", "workspace_member_name": "m1"},
             {"name": "Book Club", "type": "Public"}]
            """
        func answerLogin(workspaces: String?) {
            FakeSite.answer("get_client_id", #"{"sitename": "chat.test", "system_timezone": "UTC"}"#)
            FakeSite.answer("get_current_raven_user", meDoc)
            FakeSite.answer("raven.api.raven_users.get_list", usersDoc)
            FakeSite.answer("get_all_channels", channelsDoc)
            FakeSite.answer("get_unread_count_for_channels", "[]")
            FakeSite.answer("get_notifications", "[]")
            FakeSite.answer("raven.api.workspaces.get_list", workspaces)
            FakeSite.answer("get_active_users", "[]")
            FakeSite.answer("get_unread_threads_count", "[]")
            FakeSite.answer("get_channel_members", "{}")
        }

        // 1) Normal login: 1 current-user request, pinned & workspaces ready right after open.
        let client = FakeSite.client()
        answerLogin(workspaces: spacesDoc)
        guard let session = try? await Session.open(credentials, notifier: Notifier(), client: client) else {
            return check("startup: login succeeds", false)
        }
        check("startup: login makes one request for the current user",
              FakeSite.count("get_current_raven_user") == 1)
        check("startup: login makes one request for workspaces",
              FakeSite.count("raven.api.workspaces.get_list") == 1)
        check("startup: pinned channels and workspaces are ready right after open",
              session.pinnedIDs == ["general"]
                  && session.workspaces.map(\.id) == ["Acme"]
                  && session.joinableWorkspaces.map(\.id) == ["Book Club"])
        session.start()
        await pause(150)
        check("startup: start does not refetch current user or workspaces",
              FakeSite.count("get_current_raven_user") == 1
                  && FakeSite.count("raven.api.workspaces.get_list") == 1)

        // 2) Reconnect fetches workspaces and pinned channels side by side.
        let userBefore = FakeSite.count("get_current_raven_user")
        let spacesBefore = FakeSite.count("raven.api.workspaces.get_list")
        FakeSite.hold("get_current_raven_user")
        FakeSite.hold("raven.api.workspaces.get_list")
        session.handle(.connected(isReconnect: true))
        await wait("startup: reconnect requests both workspaces and pinned in parallel") {
            FakeSite.count("get_current_raven_user") == userBefore + 1
                && FakeSite.count("raven.api.workspaces.get_list") == spacesBefore + 1
        }
        FakeSite.release("raven.api.workspaces.get_list", #"[{"name": "Acme", "type": "Public", "workspace_member_name": "m1"}, {"name": "Design", "type": "Public", "workspace_member_name": "m2"}]"#)
        FakeSite.release("get_current_raven_user", #"{"name": "u0", "full_name": "Alice Tester", "pinned_channels": [{"channel_id": "design"}]}"#)
        await wait("startup: reconnect updates both workspaces and pinned") {
            session.workspaces.map(\.id) == ["Acme", "Design"] && session.pinnedIDs == ["design"]
        }

        // 3) Older reconnect answer must not overwrite a newer pin toggle or workspace join.
        session.joinableWorkspaces = [Workspace(id: "Book Club", name: "Book Club")]
        let staleUser = FakeSite.count("get_current_raven_user")
        let staleSpaces = FakeSite.count("raven.api.workspaces.get_list")
        session.handle(.connected(isReconnect: true))
        await wait("startup: stale reconnect calls are out") {
            FakeSite.count("get_current_raven_user") == staleUser + 1
                && FakeSite.count("raven.api.workspaces.get_list") == staleSpaces + 1
        }
        FakeSite.answer("toggle_pinned_channel", #"{"name": "u0", "pinned_channels": [{"channel_id": "design"}, {"channel_id": "general"}]}"#)
        session.toggleFavourite("general")
        await wait("startup: pin toggle finishes") { !session.busyIDs.contains("general") }
        FakeSite.answer("join_workspace", #"{"name": "m3"}"#)
        session.join(Workspace(id: "Book Club", name: "Book Club"))
        await wait("startup: workspace join sends refresh") {
            FakeSite.count("raven.api.workspaces.get_list") == staleSpaces + 2
        }
        // Release the older reconnect answers AFTER the mutations.
        FakeSite.release("get_current_raven_user", #"{"name": "u0", "full_name": "Alice Tester", "pinned_channels": []}"#)
        FakeSite.release("raven.api.workspaces.get_list", #"[{"name": "Acme", "type": "Public", "workspace_member_name": "m1"}]"#)
        FakeSite.release("raven.api.workspaces.get_list", #"[{"name": "Acme", "type": "Public", "workspace_member_name": "m1"}, {"name": "Book Club", "type": "Public", "workspace_member_name": "m3"}]"#)
        await pause(150)
        check("startup: older pin answer does not overwrite a toggle",
              session.pinnedIDs == ["design", "general"])
        check("startup: older workspace list does not overwrite a join",
              session.workspaces.map(\.id) == ["Acme", "Book Club"])
        session.stop()

        // 4) Workspaces failure does not fail login; pins still load.
        let failingClient = FakeSite.client()
        answerLogin(workspaces: nil)
        guard let fallback = try? await Session.open(credentials, notifier: Notifier(), client: failingClient) else {
            return check("startup: login survives workspace failure", false)
        }
        check("startup: workspace failure keeps login and pinned channels",
              fallback.workspaces.isEmpty && fallback.joinableWorkspaces.isEmpty && fallback.pinnedIDs == ["general"])
        fallback.stop()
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
        check("quit: no timer is left that would say active again", session.timerKeysForChecks.isDisjoint(with: ["active", "away"]))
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
        session.replyInThread(on: message(1))
        session.drafts["m1"] = .init(text: "first")
        session.send(in: "m1")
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
        session.wantedReveal = nil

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
        check("stop: cancels loads and timers", load.isCancelled && session.timerKeysForChecks.isEmpty)
        session.later("late", after: .seconds(60)) {}
        check("stop: nothing is timed after it", session.timerKeysForChecks.isEmpty)
    }

    // MARK: Focus and columns

    static func checkFocusAndColumns() async {
        let (session, _) = seededSession()
        session.select("dm1")
        guard let (window, host) = realWindow(session, width: 1400, height: 700) else { return }
        func findLists() -> (NSTableView, NSTableView)? {
            let tables = views(NSTableView.self, in: host)
            let areas = tables.first { $0.convert($0.bounds, to: nil).minX < 20 }
            let list = tables.first { $0.numberOfRows == 4 && $0 !== areas }
            return areas.flatMap { a in list.map { (a, $0) } }
        }
        await wait(until: { findLists() != nil })
        guard let (areas, list) = findLists() else { return check("focus: the two lists are there", false) }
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
        await wait(until: { focused() == session.selectedID })
        check("focus: ⌃Tab moves on to the composer", focused() == session.selectedID)

        // Labels of the rail, in the selected row with a count too.
        session.notificationList.seed((10..<98).map { notification("n\($0)", "m\($0)", in: "general") })
        session.show(.notifications)
        session.notificationList.seed((10..<98).map { notification("n\($0)", "m\($0)", in: "general") })
        let needed = ["DMs", "Threads", "Notifications", "Later", "More"].map {
            NSHostingView(rootView: AreaRow<Image>.label($0).fixedSize()).fittingSize.width
        }.max()!
        /// The row's content reaches past its cell, into the list's inset.
        func room() -> CGFloat { areas.view(atColumn: 0, row: areas.selectedRow, makeIfNecessary: false)?.frame.width ?? 0 }
        /// The system's pill behind the selected row, which it draws as a view of its own.
        func pill() -> CGFloat {
            areas.rowView(atRow: areas.selectedRow, makeIfNecessary: false)
                .flatMap { views(NSVisualEffectView.self, in: $0).first }?.frame.width ?? 0
        }
        await wait(until: { room() > 0 })
        print("      rail: the selection is \(pill()) wide")
        check("rail: a label stays inside the selection's shape", AreaRow<Image>.labelWidth <= pill())
        // Of the longest area's name, and of a longer workspace's, which is cut at the label's width.
        let air = (pill() - needed) / 2
        print("      rail: air beside \"Notifications\" \(air), beside a name that is cut \((pill() - AreaRow<Image>.labelWidth) / 2)")
        check("rail: with 3 points of air on each side", air >= 3 && pill() - AreaRow<Image>.labelWidth >= 6)
        print("      rail: the widest label needs \(needed), a row is \(AreaRow<Image>.labelWidth), its cell \(room()), the rail \(areas.enclosingScrollView?.frame.width ?? 0)")
        check("rail: every label fits in full",
              needed <= AreaRow<Image>.labelWidth && room() + 16 >= AreaRow<Image>.labelWidth)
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
            if query.isEmpty {
                await wait(until: { FakeSite.count("get_notifications") > 0 })
            } else {
                // Negative check: a search must not page through the history.
                await pause(600)
            }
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
