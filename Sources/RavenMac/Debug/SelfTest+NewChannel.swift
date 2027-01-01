#if DEBUG
import AppKit
@testable import RavenKit
import SwiftUI

/// "New channel": what a success and a refusal do to the form and the window.
extension SelfTest {
    /// The form as someone has left it, for the scenes.
    static func newChannelView(
        name: String = "", kind: Channel.Kind = .public, about: String = "", failure: String? = nil
    ) -> NewChannelView {
        let form = NewChannelForm()
        (form.name, form.kind, form.about, form.failure) = (name, kind, about, failure)
        return NewChannelView(session: syntheticSession(), workspace: "Acme", form: form) {}
    }

    private static func times(_ id: String, in session: Session) -> Int {
        session.sections(of: "Acme").flatMap(\.channels).count { $0.id == id }
    }

    static func checkNewChannel() async {
        let session = syntheticSession(client: FakeSite.client())
        let id = "acme-design-review"
        let reply = #"{"name": "acme-design-review", "channel_name": "design-review", "type": "Private", "workspace": "Acme"}"#
        session.go(to: "dm1")
        guard let (window, _) = realWindow(session, width: 1200, height: 600) else { return }
        var closed = 0
        let form = NewChannelForm()
        form.name = "   "
        await form.create(in: "Acme", of: session) { closed += 1 }
        check("new channel: only spaces is no name", !form.canCreate && FakeSite.count("insert") == 0 && closed == 0)

        form.name = "a/b"
        await form.create(in: "Acme", of: session) { closed += 1 }
        check("new channel: a/b is no name", !form.canCreate && FakeSite.count("insert") == 0 && closed == 0)
        form.name = "डिज़ाइन समीक्षा"
        check("new channel: Hindi is", form.canCreate && form.channelName == "डिज़ाइन-समीक्षा")

        (form.name, form.kind, form.about) = ("Design Review", .private, "Crit")
        FakeSite.answer("insert", nil)
        await form.create(in: "Acme", of: session) { closed += 1 }
        check("new channel: a refusal says why and keeps the form",
              form.failure?.isEmpty == false && closed == 0 && form.canCreate
                  && (form.name, form.kind, form.about) == ("Design Review", .private, "Crit"))
        check("new channel: and changes nothing else", session.channels[id] == nil && session.selectedID == "dm1")

        FakeSite.hold("insert")
        let running = Task { await form.create(in: "Acme", of: session) { closed += 1 } }
        await wait("new channel: a request runs") { form.isCreating }
        await wait("new channel: the server has it") { FakeSite.count("insert") == 2 }
        check("new channel: Create waits while it does, and the old error is gone", !form.canCreate && form.failure == nil)
        FakeSite.release("insert", reply)
        await running.value
        check("new channel: success closes the form once", closed == 1)
        check("new channel: and selects it in its workspace", session.selectedID == id && session.area == .workspace("Acme"))
        await wait("new channel: with the composer focused") { (window.firstResponder as? InputTextView)?.channelID == id }

        FakeSite.answer("get_all_channels", #"""
            {"channels": [{"name": "acme-design-review", "channel_name": "design-review", "type": "Private",
              "workspace": "Acme", "member_id": "m", "last_message_timestamp": "2027-01-01 10:00:00"}], "dm_channels": []}
            """#)
        session.handle(.channelListChanged)
        await wait("new channel: the live event brings it again") { session.channels[id]?.lastMessageAt != nil }
        check("new channel: it is listed once and stays selected", times(id, in: session) == 1 && session.selectedID == id)
        window.orderOut(nil)
        session.stop()

        // The popover closed while the request ran.
        let other = syntheticSession(client: FakeSite.client())
        other.go(to: "dm1")
        FakeSite.hold("insert")
        let left = NewChannelForm()
        left.name = "Design Review"
        let late = Task { await left.create(in: "Acme", of: other) { closed += 1 } }
        await wait("new channel: another request is out") { FakeSite.count("insert") == 1 }
        left.isClosed = true
        FakeSite.release("insert", reply)
        await late.value
        check("new channel: after the form is gone it is listed, and takes me nowhere",
              times(id, in: other) == 1 && other.selectedID == "dm1" && closed == 1)
        other.stop()
    }

    /// Creates a channel on the test server, and deletes it whatever the checks say.
    static func checkNewChannelLive(_ aliceLogin: Credentials, _ bobLogin: Credentials) async {
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier())
        else { return check("new channel live: both sessions open", false) }
        let typed = "Selftest समीक्षा \(UUID().uuidString.prefix(8))"
        let name = Channel.serverName(typed), id = "acme-\(name)"
        alice.start()
        // Subscriptions have no confirmation.
        try? await Task.sleep(for: .seconds(2))

        var closed = 0
        let form = NewChannelForm()
        (form.name, form.about) = (typed, "Made by the self-test")
        await form.create(in: "Acme", of: alice) { closed += 1 }
        check("new channel live: it is made and selected", closed == 1 && alice.selectedID == id && form.failure == nil)
        // Blanked here, so that only the server's list, fetched on the live event, can bring it back.
        alice.channels[id]?.about = nil
        await wait("new channel live: the live event brings it again") { alice.channels[id]?.about != nil }
        let made = alice.channels[id]
        check("new channel live: once, as it was asked for", times(id, in: alice) == 1 && alice.selectedID == id
            && made?.name == name && made?.about == "Made by the self-test" && made?.isMember == true)

        form.name = typed
        await form.create(in: "Acme", of: alice) { closed += 1 }
        check("new channel live: a taken name shows the server's words and keeps the form",
              form.failure == "A channel with this name already exists in this workspace." && form.name == typed && closed == 1)

        // Bob is not in this workspace, which the server refuses the same way as a member who may not create.
        let refused = NewChannelForm()
        refused.name = typed
        await refused.create(in: "Side Project", of: bob) { closed += 1 }
        check("new channel live: without permission the form stays and says who may",
              refused.failure == "Only admins can create channels in this workspace." && closed == 1 && bob.channels["side-project-\(name)"] == nil)

        _ = try? await alice.client.http.post("frappe.client.delete", ["doctype": "Raven Channel", "name": id])
        let after = try? await alice.client.channels()
        check("new channel live: the test channel is deleted", after?.contains { $0.id == id } == false)
        alice.stop()
        bob.stop()
    }
}
#endif
