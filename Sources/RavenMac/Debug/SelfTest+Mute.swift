#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// Mute and unmute, from the menus to the counts.
extension SelfTest {
    private static let muteCall = "set_channel_muted"

    static func checkMute() async {
        await checkMuteMenus()
        await checkMuteCounts()
        await checkMuteRequests()
        await checkMuteRace()
    }

    private static func checkMuteMenus() async {
        let session = syntheticSession()
        let model = AppModel()
        model.showForChecks(session)
        let bar = NSHostingMenu(rootView: ConversationMenuItems(model: model))
        func inBar() -> NSMenuItem? { items(bar).first { $0.title.contains("ute ") } }
        func inRow(_ id: String) -> [String] {
            listed(NSHostingMenu(rootView: ChannelActions(session: session, channel: session.channels[id]!)))
                .filter { $0.contains("ute ") }
        }
        for (id, title) in [("general", "Mute Channel"), ("random", "Unmute Channel"),
                            ("dm1", "Mute Conversation"), ("dm3", "Unmute Conversation")] {
            session.select(id)
            await wait(until: { inBar()?.title == title && inBar()?.isEnabled == true })
            check("mute: \(id) says \(title), on its row and in the menu bar",
                  inRow(id) == [title] && inBar()?.title == title && inBar()?.isEnabled == true && inBar()?.keyEquivalent == "")
        }
        session.select("news")
        await wait(until: { inBar()?.isEnabled == false })
        check("mute: not a member: nothing on the row, dimmed in the menu bar", inRow("news").isEmpty && inBar()?.isEnabled == false)
        session.stop()
    }

    private static func checkMuteCounts() async {
        let client = FakeSite.client()
        FakeSite.answer(muteCall, "null")
        let session = syntheticSession(client: client)
        session.mentions = ["general": ["m"]]
        func dock() -> String? { NSApplication.shared.dockTile.badgeLabel }
        func inUnread(_ id: String) -> Bool {
            session.sections(of: "Acme").contains { $0.kind == .unread && $0.channels.contains { $0.id == id } }
        }
        func set(_ id: String, _ muted: Bool) async {
            session.setMuted(id, muted)
            await wait(until: { session.channels[id]?.isMuted == muted && session.busyIDs.isEmpty })
        }
        check("mute: before", session.directMessageCount == 120 && dock() == "121" && inUnread("design"))
        await set("dm2", true)
        check("mute: a DM leaves the DM count and the Dock", session.directMessageCount == 0 && dock() == "1")
        check("mute: and its banners are cleared", session.mutedClearsForChecks == ["dm2"])
        await set("design", true)
        check("mute: a channel leaves the Unread group", !inUnread("design"))
        await set("general", true)
        check("mute: a mention still counts", dock() == "1" && session.mentionCount(in: "Acme") == 1)
        await set("dm2", false)
        await set("design", false)
        check("mute: unmuting brings the counts back", session.directMessageCount == 120 && dock() == "121" && inUnread("design"))
        check("mute: unmuting clears no banners", session.mutedClearsForChecks == ["dm2", "design", "general"])
        session.stop()
    }

    private static func checkMuteRequests() async {
        let client = FakeSite.client()
        var session = syntheticSession(client: client)
        session.setMuted("general", true)
        await wait("mute: a refused one says so") { session.notice?.hasPrefix("Couldn't mute.") == true }
        check("mute: and leaves the channel as it was",
              session.channels["general"]?.isMuted == false && session.mutedClearsForChecks.isEmpty)
        session.setMuted("random", false)
        await wait("mute: the same for unmute") { session.notice?.hasPrefix("Couldn't unmute.") == true }
        check("mute: still muted", session.channels["random"]?.isMuted == true)
        session.stop()

        session = syntheticSession(client: FakeSite.client())
        FakeSite.hold(muteCall)
        session.setMuted("general", true)
        session.setMuted("general", true)
        await wait(until: { FakeSite.count(muteCall) > 0 })
        check("mute: nothing changes before the server answers", session.channels["general"]?.isMuted == false)
        FakeSite.release(muteCall, "null")
        await wait("mute: then it does") { session.channels["general"]?.isMuted == true && session.busyIDs.isEmpty }
        check("mute: a second choice while one runs sends nothing", FakeSite.count(muteCall) == 1)
        let body = (try? JSONSerialization.jsonObject(with: Data((FakeSite.bodies(muteCall).first ?? "").utf8))) as? [String: Any]
        check("mute: the request names the channel and says true",
              body?.count == 2 && body?["channel_id"] as? String == "general" && body?["muted"] as? Bool == true)
        session.stop()
    }

    /// A list asked for before the mute was confirmed comes back after it.
    private static func checkMuteRace() async {
        let session = syntheticSession(client: FakeSite.client())
        let fetch = "get_all_channels"
        func list(muted: Int) -> String {
            #"{"channels": [{"name": "general", "channel_name": "general", "type": "Public", "member_id": "x", "muted": \#(muted)}], "dm_channels": []}"#
        }
        FakeSite.hold(fetch)
        FakeSite.answer(muteCall, "null")
        let refresh = Task { await session.refreshChannels() }
        await wait(until: { FakeSite.count(fetch) == 1 })
        session.setMuted("general", true)
        await wait(until: { session.channels["general"]?.isMuted == true })
        FakeSite.release(fetch, list(muted: 0))
        await wait("mute: an older channel list is asked for again") { FakeSite.count(fetch) == 2 }
        check("mute: and does not undo the mute", session.channels["general"]?.isMuted == true)
        FakeSite.release(fetch, list(muted: 1))
        await refresh.value
        check("mute: the newer list is taken", session.channels["general"]?.isMuted == true && session.channels.count == 1)
        session.stop()
    }

    /// Two sessions of one user, as two devices. Ends with the channel as it was.
    static func checkMuteLive(_ login: Credentials, room: String) async {
        guard let here = try? await Session.open(login, notifier: Notifier()),
              let there = try? await Session.open(login, notifier: Notifier()),
              let was = here.channels[room]?.isMuted
        else { return check("mute live: two sessions open", false) }
        there.start()
        await wait("mute live: the second one is connected") { !there.hasTimer("offline") && !there.isOffline }
        for muted in [!was, was] {
            here.setMuted(room, muted)
            await wait("mute live: \(muted ? "mute" : "unmute") is confirmed here") {
                here.channels[room]?.isMuted == muted && here.busyIDs.isEmpty
            }
            await wait("mute live: and reaches the other device") { there.channels[room]?.isMuted == muted }
        }
        there.stop()
        here.stop()
    }
}
#endif
