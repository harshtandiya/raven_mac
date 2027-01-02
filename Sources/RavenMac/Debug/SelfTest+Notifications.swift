#if DEBUG
import AppKit
@testable import RavenKit
import UserNotifications

/// The switches of Settings, Notifications, and the notification for a reaction.
extension SelfTest {
    static var notificationKeys: [String] {
        [Notifier.enabledKey, Notifier.soundKey] + Notifier.Kind.allCases.map(\.rawValue)
    }

    private static func clearNotificationSettings() {
        notificationKeys.forEach { LocalSettings.store.removeObject(forKey: $0) }
    }

    private static func turn(_ key: String, _ isOn: Bool) { LocalSettings.store.set(isOn, forKey: key) }

    static func checkNotifications() async {
        clearNotificationSettings()
        defer { clearNotificationSettings() }
        checkNotificationSwitches()
        await checkNotificationKinds()
        await checkMentionInReply()
        await checkReactionNotifications()
        await checkNotificationPane()
    }

    private static func checkNotificationPane() async {
        for isOff in [false, true] {
            guard let (window, host) = settingsWindow(.notifications, notificationsOff: isOff) else { return }
            defer {
                window.orderOut(nil)
                window.contentView = nil
            }
            func switches() -> [NSSwitch] { views(NSSwitch.self, in: host) }
            await wait(until: { switches().count == 6 })
            check("notifications: the switches under the first \(isOff ? "are" : "are not") dimmed when it is \(isOff ? "off" : "on")",
                  switches().count == 6 && switches().count(where: \.isEnabled) == (isOff ? 1 : 6))
        }
        clearNotificationSettings()
        LocalSettings.store.removeObject(forKey: LocalSettings.paneKey)
    }

    private static func checkNotificationSwitches() {
        let notifier = Notifier()
        check("notifications: all kinds but reactions are on at first",
              Notifier.Kind.allCases.filter(notifier.wants) == [.directMessage, .mention, .threadReply])
        func post(_ kind: Notifier.Kind, _ id: String) { notifier.post(kind, id: id, channelID: "c", title: "t", body: "b") }
        for kind in Notifier.Kind.allCases {
            turn(kind.rawValue, false)
            post(kind, kind.rawValue)
            check("notifications: \(kind) off posts nothing", !notifier.postedIDs.contains(kind.rawValue))
            turn(kind.rawValue, true)
            post(kind, kind.rawValue)
            check("notifications: \(kind) on posts", notifier.postedIDs.contains(kind.rawValue))
            turn(Notifier.enabledKey, false)
            post(kind, "master \(kind.rawValue)")
            check("notifications: \(kind) with all off posts nothing", !notifier.postedIDs.contains("master \(kind.rawValue)"))
            turn(Notifier.enabledKey, true)
        }

        for plays in [true, false, true] {
            turn(Notifier.soundKey, plays)
            post(.mention, "sound \(plays) \(notifier.postedIDs.count)")
            guard let content = notifier.lastContentForChecks else { return check("notifications: content", false) }
            check("notifications: sound \(plays ? "on" : "off")", (content.sound != nil) == plays
                && Notifier.presentation(of: content).contains(.sound) == plays
                && Notifier.presentation(of: content).contains(.banner))
        }
        clearNotificationSettings()
    }

    /// A switch stops the banner and nothing else.
    private static func checkNotificationKinds() async {
        for isOn in [false, true] {
            Notifier.Kind.allCases.forEach { turn($0.rawValue, isOn) }
            let (session, _) = seededSession(client: FakeSite.client())
            let unread = session.unread["dm1"] ?? 0
            session.handle(.channelActivity(ChannelActivity(
                channelID: "dm1", kind: .newMessage, senderID: "u1", isDirectMessage: true, at: reply(50, in: "dm1").createdAt,
                preview: "Hi")))
            check("notifications: a DM, switch \(isOn ? "on" : "off")",
                  session.notifier.postedIDs.count == (isOn ? 1 : 0) && session.unread["dm1"] == unread + 1)
            await session.receiveMention("m1", in: "design")
            check("notifications: a mention, switch \(isOn ? "on" : "off")",
                  session.notifier.postedIDs.count == (isOn ? 2 : 0) && session.mentions["design"] == ["m1"])
            session.stop()
        }
        clearNotificationSettings()
    }

    /// One message, two events.
    private static func checkMentionInReply() async {
        let thread = "dm1-2", id = "\(thread)-20", at = reply(20, in: thread).createdAt
        for (mentions, replies) in [(true, true), (true, false), (false, true), (false, false)] {
            for mentionFirst in [true, false] {
                turn(Notifier.Kind.mention.rawValue, mentions)
                turn(Notifier.Kind.threadReply.rawValue, replies)
                let (session, _) = seededSession(client: FakeSite.client())
                FakeSite.answer("get_messages", #"{"messages": [{"name": "\#(id)", "channel_id": "\#(thread)", "owner": "u1", "message_type": "Text", "text": "<p>Hi</p>", "content": "Hi", "creation": "\#(at)"}], "has_old_messages": false, "has_new_messages": false}"#)
                FakeSite.answer("get_thread_details", #"{"members": {"u0": {}, "u1": {}}, "message_count": 1}"#)
                if mentionFirst { await session.receiveMention(id, in: thread) }
                await session.notifyOfReply(in: thread, at: at)
                if !mentionFirst { await session.receiveMention(id, in: thread) }
                check("notifications: a mention in a reply, mentions \(mentions), replies \(replies), mention first \(mentionFirst)",
                      session.notifier.postedIDs == (mentions || replies ? [id] : []) && session.mentions[thread] == [id])
                session.stop()
            }
        }
        clearNotificationSettings()
    }

    private static func checkReactionNotifications() async {
        /// A row of the notification list: everybody who reacted and with what, newest first.
        func row(_ channel: String, by reactors: [String] = ["u1"], _ emoji: String = "👍", custom: Bool = false,
                 at second: Int = 1, isThread: Bool = false) -> String {
            let people = reactors.map { "\"\($0)\"" }.joined(separator: ",")
            return #"{"name": "\#(channel)-1", "message_id": "\#(channel)-1", "channel_id": "\#(channel)", "notification_type": "reaction", "creation": "2026-12-31 11:00:0\#(second).000000", "is_read": 0, "is_thread": \#(isThread ? 1 : 0), "message_type": "Text", "content": "Ship it", "reactors": [\#(people)], "reactions": [{"reaction": "\#(emoji)", "is_custom": \#(custom ? 1 : 0)}]}"#
        }
        func serve(_ rows: String...) { FakeSite.answer("get_notifications", "[\(rows.joined(separator: ","))]") }
        func asked() -> Int { FakeSite.count("get_notifications") }
        func session() -> Session { seededSession(client: FakeSite.client()).0 }

        var alice = session()
        serve(row("dm1"))
        await alice.notifyOfReaction(to: "dm1-1")
        check("notifications: a reaction is off at first, and nothing is asked", alice.notifier.postedIDs.isEmpty && asked() == 0)
        turn(Notifier.Kind.reaction.rawValue, true)
        turn(Notifier.enabledKey, false)
        await alice.notifyOfReaction(to: "dm1-1")
        check("notifications: or with all off", alice.notifier.postedIDs.isEmpty && asked() == 0)
        turn(Notifier.enabledKey, true)

        alice.handle(.reactionNotification(messageID: "dm1-1", removed: false))
        await wait("notifications: a reaction posts") { alice.notifier.postedIDs.count == 1 }
        let content = alice.notifier.lastContentForChecks
        check("notifications: who, with what, on what, and where to", content?.title == "Bob Builder reacted 👍"
            && content?.body == "Ship it" && content?.userInfo["channelID"] as? String == "dm1")
        await alice.notifyOfReaction(to: "dm1-1")
        check("notifications: told twice, posted once", alice.notifier.postedIDs.count == 1)
        serve(row("dm1", by: ["u2", "u1"], "🎉", at: 2))
        await alice.notifyOfReaction(to: "dm1-1")
        check("notifications: a second person posts again", alice.notifier.postedIDs.count == 2
            && alice.notifier.lastContentForChecks?.title == "Carol Danvers reacted 🎉")
        serve(row("dm1", "/files/party.png", custom: true, at: 3))
        await alice.notifyOfReaction(to: "dm1-1")
        check("notifications: a custom emoji has no text", alice.notifier.lastContentForChecks?.title == "Bob Builder reacted")
        alice.stop()

        alice = session()
        // Only the list of the Notifications area asks again, a second later. A notification would ask at once.
        serve(row("dm1"))
        alice.handle(.reactionNotification(messageID: "dm1-1", removed: true))
        await wait("notifications: a removed reaction refreshes the list") { alice.notificationList.isLoaded }
        check("notifications: and posts nothing", alice.notifier.postedIDs.isEmpty && asked() == 1)
        await alice.notifyOfReaction(to: "gone")
        check("notifications: nothing known about it, nothing posted", alice.notifier.postedIDs.isEmpty)
        FakeSite.answer("get_notifications", nil)
        await alice.notifyOfReaction(to: "dm1-1")
        check("notifications: nor when the list can't be read", alice.notifier.postedIDs.isEmpty)
        serve(row("dm3"))
        await alice.notifyOfReaction(to: "dm3-1")
        check("notifications: not in a muted conversation", alice.notifier.postedIDs.isEmpty)
        alice.isWindowActive = true
        alice.select("dm1")
        serve(row("dm1"))
        await alice.notifyOfReaction(to: "dm1-1")
        check("notifications: not in the conversation in front", alice.notifier.postedIDs.isEmpty)
        alice.stop()

        for (parent, mine, posts) in [("dm1", "{}", 1), ("dm1", #"{"muted": 1}"#, 0), ("dm3", "{}", 0)] {
            alice = session()
            serve(row("t1", isThread: true))
            FakeSite.answer("get_message_batch", #"[{"name": "t1", "channel_id": "\#(parent)"}]"#)
            FakeSite.answer("get_thread_details", #"{"members": {"u0": \#(mine), "u1": {}}, "message_count": 1}"#)
            await alice.notifyOfReaction(to: "t1-1")
            check("notifications: a thread in \(parent), me \(mine)", alice.notifier.postedIDs.count == posts)
            alice.stop()
        }
        clearNotificationSettings()
    }

    /// Bob reacts to a message of Alice's on the test server, and her app hears of it.
    static func checkNotificationsLive(_ aliceLogin: Credentials, _ bobLogin: Credentials, dm: String) async {
        turn(Notifier.Kind.reaction.rawValue, true)
        defer { clearNotificationSettings() }
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier())
        else { return check("notifications live: both sessions open", false) }
        alice.start()
        defer {
            alice.stop()
            bob.stop()
        }
        await wait("notifications live: alice is connected") { !alice.hasTimer("offline") && !alice.isOffline }
        guard let sent = try? await alice.client.send(html: "<p>selftest react to this</p>", to: dm),
              (try? await bob.client.toggleReaction("👍", on: sent.id)) != nil
        else { return check("notifications live: a message and a reaction", false) }
        await wait("notifications live: alice is told of bob's reaction") {
            alice.notifier.postedIDs.contains { $0.hasPrefix("reaction-\(sent.id)-") }
        }
        let content = alice.notifier.lastContentForChecks
        check("notifications live: with his name and the emoji",
              content?.title == "\(alice.name(of: bob.me.id)) reacted 👍" && content?.body == "selftest react to this")
        await delete([sent.id], as: alice)
    }
}
#endif
