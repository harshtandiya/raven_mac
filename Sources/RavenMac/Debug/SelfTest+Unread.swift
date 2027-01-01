#if DEBUG
import AppKit
import RavenKit

/// The "Unread" group of a workspace's channel list.
extension SelfTest {
    static func checkUnread() async {
        checkUnreadGroup()
        checkOpenChannelStays()
        checkStepping()
        await checkUnreadList()
    }

    /// One workspace with every kind of channel the group cares about. Ids are the names.
    private static func unreadSession() -> Session {
        let session = syntheticSession()
        func room(_ name: String, isMember: Bool = true, isMuted: Bool = false) -> Channel {
            Channel(id: name, name: name, workspace: "W", isMember: isMember, isMuted: isMuted, lastMessageAt: "2026-12-31 09:00:00")
        }
        let rooms = [
            room("alpha"), room("bravo"), room("charlie"), room("delta"), room("echo"), room("foxtrot", isMuted: true),
            room("golf", isMuted: true), room("hotel"), room("india", isMember: false),
        ]
        session.channels = Dictionary(uniqueKeysWithValues: rooms.map { ($0.id, $0) })
        session.pinnedIDs = ["delta", "echo"]
        session.unread = ["alpha": 1, "charlie": 1, "delta": 2, "foxtrot": 5, "india": 1]
        session.mentions = ["charlie": ["x"], "golf": ["y"]]
        return session
    }

    /// "Unread: alpha bravo", one for each group.
    private static func listed(_ session: Session) -> [String] {
        session.sections(of: "W").map { "\($0.title): \($0.channels.map(\.id).joined(separator: " "))" }
    }

    private static let atFirst = [
        "Unread: charlie golf alpha delta", "Favourites: echo", "Channels: bravo foxtrot hotel", "Not Joined: india",
    ]

    private static func checkUnreadGroup() {
        let session = unreadSession()
        // Muted foxtrot stays out, muted golf has a mention. Each channel is in one group only.
        check("unread group: first, mentions then names, muted only with a mention, each channel once", listed(session) == atFirst)
        session.unread["alpha"] = 40
        session.unread["delta"] = 90
        session.mentions["charlie"]?.insert("z")
        check("unread group: new messages move nothing", listed(session) == atFirst)
        session.mentions["delta"] = ["d"]
        check("unread group: a first mention does", listed(session).first == "Unread: charlie delta golf alpha")
        session.unread = [:]
        session.mentions = [:]
        check("unread group: gone when nothing waits", session.sections(of: "W").map(\.kind) == [.favourites, .channels, .notJoined])
        session.stop()
    }

    private static func checkOpenChannelStays() {
        let session = unreadSession()
        session.show(.workspace("W"))
        check("unread group: the workspace opens its first channel with nothing waiting", session.selectedID == "echo")
        session.select("charlie")
        session.markAsRead("charlie")
        check("unread group: the open channel stays in its place when read", session.mentions["charlie"] == nil && listed(session) == atFirst)
        session.select("charlie")
        session.show(.workspace("W"))
        check("unread group: and when it is picked again", listed(session) == atFirst)
        session.select("alpha")
        check("unread group: it leaves when I open another", listed(session) == [
            "Unread: golf alpha delta", "Favourites: echo", "Channels: bravo charlie foxtrot hotel", "Not Joined: india",
        ])
        session.markAsRead("alpha")
        session.show(.notifications)
        check("unread group: and when I go to another area", listed(session)[0] == "Unread: golf delta")

        // Open and read, then new messages: as when the window is away.
        session.go(to: "bravo")
        check("unread group: a read channel opens where it is", listed(session)[0] == "Unread: golf delta")
        session.unread["bravo"] = 2
        session.mentions["bravo"] = ["n"]
        check("unread group: an open channel with news stays in its group",
              listed(session)[0] == "Unread: golf delta" && listed(session)[2] == "Channels: alpha bravo charlie foxtrot hotel")
        session.selectNeighbor(1)
        check("unread group: ⌃Tab goes on from where it is shown, and then it moves up",
              session.selectedID == "charlie" && listed(session)[0] == "Unread: bravo golf delta")

        session.select("delta")
        session.channels["delta"]?.isMember = false
        session.forgetUnread("delta")
        check("unread group: one I leave does not stay", listed(session)[0] == "Unread: bravo golf")
        session.stop()

        checkFirstOpened()
    }

    /// Coming to a workspace with no channel remembered there.
    private static func checkFirstOpened() {
        func opened(_ unread: [String]) -> String? {
            let session = unreadSession()
            defer { session.stop() }
            for id in unread { session.unread[id] = 1 }
            session.show(.workspace("W"))
            return session.selectedID
        }
        check("unread group: a muted channel with messages is not opened by itself either", opened(["echo", "bravo"]) == "hotel")
        check("unread group: with all unread the top one opens", opened(["echo", "bravo", "hotel"]) == "charlie")
    }

    private static func checkStepping() {
        let session = unreadSession()
        let order = session.sections(of: "W").filter { $0.kind != .notJoined }.flatMap(\.channels).map(\.id)
        session.show(.workspace("W"))
        session.select(order[0])
        /// Steps to the end of the list, each channel read before the next step, as its transcript does.
        func walk(_ step: Int) -> [String] {
            var visited = [session.selectedID ?? ""]
            // More steps than rows, so that a loop shows.
            for _ in 0..<order.count * 2 {
                session.markAsRead(visited.last!)
                session.selectNeighbor(step)
                if session.selectedID != visited.last { visited.append(session.selectedID ?? "") }
            }
            return visited
        }
        let down = walk(1)
        check("unread group: ⌃Tab visits each channel once, in the order shown", down == order)
        check("unread group: what was stepped past is in its group again", listed(session) == [
            "Favourites: delta echo", "Channels: alpha bravo charlie foxtrot golf hotel", "Not Joined: india",
        ])
        check("unread group: ⌃⇧Tab goes back the same way", walk(-1) == Array(order.reversed()))
        session.select("bravo")
        session.selectNeighbor(1)
        check("unread group: after a click, ⌃Tab follows the screen", session.selectedID == "charlie")

        // Faster than the transcript loads: nothing is read, nothing moves.
        let quick = unreadSession()
        quick.show(.workspace("W"))
        quick.select(order[0])
        var seen = [quick.selectedID ?? ""]
        for _ in 1..<order.count {
            quick.selectNeighbor(1)
            seen.append(quick.selectedID ?? "")
        }
        check("unread group: ⌃Tab through channels that stay unread", seen == order && listed(quick) == atFirst)
        session.stop()
        quick.stop()
    }

    /// The list itself: what search leaves of it, and that the open row does not move when it is read.
    private static func checkUnreadList() async {
        let session = unreadSession()
        session.show(.workspace("W"))
        session.select("alpha")
        func pause() async { try? await Task.sleep(for: .milliseconds(300)) }
        func rows(_ query: String, _ then: (NSTableView) async -> Void = { _ in }) async -> Int {
            let window = offscreenWindow(ChannelList(session: session, workspace: "W", query: query), width: 260, height: 600)
            defer { window.contentView = nil }
            if query == "nothing like this" {
                // Negative check: confirm no matching rows appear.
                await pause()
            } else {
                await wait(until: { (window.contentView.flatMap { views(NSTableView.self, in: $0).first }?.numberOfRows ?? 0) > 0 })
            }
            guard let table = window.contentView.flatMap({ views(NSTableView.self, in: $0).first }) else { return -1 }
            await then(table)
            return table.numberOfRows
        }
        var before = -1, after = -1
        // Headers are rows too: 4 of them and 8 channels. Not Joined is folded.
        let all = await rows("") { table in
            before = table.selectedRow
            session.markAsRead("alpha")
            await pause()
            after = table.selectedRow
        }
        check("unread group: the open row does not move when read", all == 12 && before == 3 && after == before)
        // golf in Unread, echo in Favourites, and bravo, foxtrot and hotel.
        let some = await rows("o")
        let one = await rows("charlie")
        let none = await rows("nothing like this")
        check("unread group: search filters it like the others", some == 8 && one == 2 && none == 0)
        session.stop()
    }
}
#endif
