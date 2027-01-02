#if DEBUG
import RavenKit
import SwiftUI

/// Forward and Pin: where a message can go, what is sent, and what a refusal leaves behind.
extension SelfTest {
    private static let forwardCall = "forward_message", pinCall = "toggle_pin_message"

    static func checkForwardPin() async {
        checkDestinations()
        await checkForwarding()
        await checkPinnedIDs()
        await checkPinning()
    }

    /// Long and non-Latin names, a colleague without a direct message, and one who left.
    private static func forwardSession(client: RavenClient? = nil) -> Session {
        let session = syntheticSession(client: client)
        for user in [
            User(id: "u5", fullName: "Zoya Newcomer"), User(id: "u6", fullName: "محمد العبدالله"),
            User(id: "u7", fullName: "佐藤 明日香"), User(id: "u8", fullName: "Gone Person", isEnabled: false),
        ] { session.users[user.id] = user }
        return session
    }

    private static func checkDestinations() {
        let session = forwardSession()
        let all = session.forwardDestinations("")
        let ids = all.map(\.id)
        check("forward: recent conversations first",
              Array(ids.prefix(6)) == ["general", "design", "dm4", "dm3", "dm2", "dm1"])
        check("forward: my channels and open ones, not one I have not joined",
              ids.contains("random") && ids.contains("launch") && !ids.contains("news"))
        check("forward: people without a DM, and nobody disabled or twice",
              Set(ids.filter { $0.hasPrefix("@") }) == ["@u0", "@u5", "@u6", "@u7"])
        let found = session.forwardDestinations(" zoya ")
        check("forward: a query ranks like Go To", found.map(\.id) == ["@u5"])
        check("forward: a person goes as a user, a conversation as a channel",
              found.map(Session.receiver) == [.user("u5")]
                && all.filter { ["general", "dm1"].contains($0.id) }.map(Session.receiver) == [.channel("general"), .channel("dm1")])
        session.stop()
    }

    private static func checkForwarding() async {
        let session = forwardSession(client: FakeSite.client())
        let all = session.forwardDestinations("")
        func destination(_ id: String) -> Channel { all.first { $0.id == id }! }
        session.perform(.forward, on: message(1))
        guard let form = session.forwardForm else { return check("forward: the command opens the sheet", false) }
        check("forward: nothing chosen, nothing to send", !form.canForward)
        form.toggle(destination("general"))
        form.toggle(destination("@u5"))
        form.toggle(destination("dm1"))
        form.toggle(destination("dm1"))
        FakeSite.hold(forwardCall)
        let sending = Task { await form.forward(in: session) }
        await wait(until: { FakeSite.count(forwardCall) == 1 })
        await form.forward(in: session)
        check("forward: no second send while one runs", form.isSending && !form.canForward && FakeSite.count(forwardCall) == 1)
        FakeSite.release(forwardCall, nil)
        await sending.value
        check("forward: a refusal keeps the sheet and says why",
              session.forwardForm === form && !form.isSending && form.failure?.isEmpty == false && form.chosen.count == 2)
        let sent = FakeSite.bodies(forwardCall).first
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        check("forward: the payload", sent?["message_id"] as? String == "m1"
            && sent?["message_receivers"] as? [[String: String]]
                == [["type": "Channel", "name": "general"], ["type": "User", "name": "u5"]])
        let again = Task { await form.forward(in: session) }
        await wait(until: { FakeSite.count(forwardCall) == 2 })
        FakeSite.release(forwardCall, #""messages forwarded""#)
        await again.value
        check("forward: success closes it", session.forwardForm == nil)
        session.stop()
    }

    private static func checkPinnedIDs() async {
        let client = FakeSite.client()
        FakeSite.answer("get_all_channels", #"{"channels": [{"name": "c", "member_id": "x", "pinned_messages_string": "\nm1\r\n m2 \n\nm1\n<b>\n"}, {"name": "d", "pinned_messages_string": null}]}"#)
        let channels = try? await client.channels()
        check("pins: decoded from any text", channels?.map(\.pinnedMessageIDs) == [["m1", "m2", "<b>"], []])
        check("pins: the latest pin first, a deleted one left out",
              Session.pinnedRows([message(1), message(2), message(3)], ids: ["m3", "gone", "m1"]).map(\.id) == ["m1", "m3"])
    }

    private static func checkPinning() async {
        let session = syntheticSession(client: FakeSite.client())
        session.seed([message(1), message(2)], in: "general")
        session.channels["general"]?.pinnedMessageIDs = ["m9", "m1", "m8"]
        func pins() -> [String] { session.channels["general"]?.pinnedMessageIDs ?? [] }

        FakeSite.hold(pinCall)
        session.perform(.pin, on: message(2))
        session.perform(.pin, on: message(2))
        session.perform(.unpin, on: message(2))
        check("pin: at once, as the latest", pins() == ["m9", "m1", "m8", "m2"])
        session.setChannels(session.channels.values.map { channel in
            var channel = channel
            if channel.id == "general" { channel.pinnedMessageIDs = ["m9", "m1", "m8"] }
            return channel
        })
        check("pin: a list from before does not undo it", pins() == ["m9", "m1", "m8", "m2"])
        await wait(until: { FakeSite.count(pinCall) == 1 })
        FakeSite.release(pinCall, nil)
        await wait("pin: a refusal says so") { session.notice?.hasPrefix("Couldn't pin the message.") == true }
        check("pin: and moves back, after one request", pins() == ["m9", "m1", "m8"] && FakeSite.count(pinCall) == 1)
        check("pin: the request", FakeSite.bodies(pinCall).first.map {
            $0.contains(#""channel_id":"general""#) && $0.contains(#""message_id":"m2""#)
        } == true)

        session.perform(.unpin, on: message(1))
        check("unpin: at once", pins() == ["m9", "m8"])
        await wait(until: { FakeSite.count(pinCall) == 2 })
        FakeSite.release(pinCall, nil)
        await wait("unpin: a refusal puts it back where it was") { pins() == ["m9", "m1", "m8"] }

        check("pin: members may, not in a thread",
              session.messageRules(in: "general").canPin && !session.messageRules(in: "news").canPin
                && !session.messageRules(in: "m1").canPin)
        session.stop()
    }

    // MARK: Scenes

    static func forwardScene(failed: Bool) -> AnyView {
        let session = forwardSession()
        var quoted = message(1, by: "u4")
        quoted.plainText = "The release notes are ready. Please read them before Friday, प्रिया has the last word on the Hindi text and we ship on Monday."
        let form = ForwardForm(quoted)
        let all = session.forwardDestinations("")
        for id in ["general", "launch", "dm4", "@u6", "@u7"] {
            if let destination = all.first(where: { $0.id == id }) { form.toggle(destination) }
        }
        if failed { form.failure = "You do not have permission to send messages in this channel. Some of them may already have it." }
        session.forwardForm = form
        return AnyView(ForwardSheet(session: session, form: form))
    }

    static func pinnedScene(empty: Bool) -> AnyView {
        let session = syntheticSession(client: FakeSite.client())
        session.channels["general"]?.pinnedMessageIDs = empty ? [] : ["p4", "p3", "p2", "p1"]
        let row = { (id: String, owner: String, type: String, content: String) in
            #"{"name": "\#(id)", "channel_id": "general", "owner": "\#(owner)", "creation": "2026-12-31 09:00:00.000000", "message_type": "\#(type)", "content": "\#(content)"}"#
        }
        FakeSite.answer("get_pinned_messages", "[" + [
            row("p1", "u1", "Text", "Standup is at 10:00 from Monday."),
            row("p2", "u4", "Text", "Release checklist: freeze the branch on Thursday, run the full checks, write the notes, ask प्रिया for the Hindi text, tag the build, and tell the whole company in this channel when it is out."),
            row("p3", "u2", "File", "quarterly-planning-and-roadmap-final-version-2.pdf"),
            row("p4", "u3", "Poll", "Which day should the offsite be?"),
        ].joined(separator: ",") + "]")
        return AnyView(PinnedList(session: session, channelID: "general"))
    }

    // MARK: Live

    /// Alice pins and unpins a message of Bob's and forwards it to the channel and to Bob; Bob's app sees it.
    static func checkForwardPinLive(_ aliceLogin: Credentials, _ bobLogin: Credentials, dm: String, room: String) async {
        let text = "selftest forward \(UUID().uuidString)"
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier()),
              let sent = try? await bob.client.send(html: "<p>\(text)</p>", to: room)
        else { return check("forward live: sessions open and Bob writes", false) }
        func pins(_ session: Session) -> [String] { session.channels[room]?.pinnedMessageIDs ?? [] }
        func copies(in id: String) -> [Message] {
            bob.windows[id]?.items.map(\.message).filter { $0.plainText.contains(text) && $0.isForwarded } ?? []
        }
        for session in [alice, bob] { session.start() }
        alice.select(room)
        bob.select(room)
        await wait("forward live: the channel loads") { bob.windows[room]?.isLoaded == true }
        // Subscriptions have no confirmation.
        try? await Task.sleep(for: .seconds(2))

        for isPinned in [true, false] {
            alice.setPinned(isPinned, sent)
            await wait("pin live: Bob sees it \(isPinned ? "pinned" : "unpinned")") { pins(bob).contains(sent.id) == isPinned }
            await wait(until: { alice.pendingPins.isEmpty })
            let listed = try? await alice.client.pinnedMessages(in: room)
            check("pin live: and the site's list", listed?.contains { $0.id == sent.id } == isPinned)
        }

        alice.forwardForm = ForwardForm(sent)
        let destinations = alice.forwardDestinations("")
        for id in [room, dm] { if let found = destinations.first(where: { $0.id == id }) { alice.forwardForm?.toggle(found) } }
        await alice.forwardForm?.forward(in: alice)
        check("forward live: the site takes it", alice.forwardForm == nil)
        await wait("forward live: Bob gets it in the channel") { copies(in: room).count == 1 }
        bob.select(dm)
        await wait("forward live: and in his DM") { copies(in: dm).count == 1 }

        await delete(copies(in: room).map(\.id) + copies(in: dm).map(\.id), as: alice)
        await delete([sent.id], as: bob)
        [alice, bob].forEach { $0.stop() }
    }
}
#endif
