#if DEBUG
import AppKit
@testable import RavenKit
import SwiftUI

/// "New workspace": who gets the button, and what a success and a refusal do to the form and the window.
extension SelfTest {
    /// The form as someone has left it, for the scenes.
    static func newWorkspaceView(
        name: String = "", kind: Channel.Kind = .public, about: String = "", failure: String? = nil
    ) -> NewWorkspaceView {
        let form = NewWorkspaceForm()
        (form.name, form.kind, form.about, form.failure) = (name, kind, about, failure)
        return NewWorkspaceView(session: syntheticSession(), form: form) {}
    }

    private static let made = #"{"name": "Design Guild", "workspace_name": "Design Guild", "type": "Private"}"#

    private static func times(_ id: String, in session: Session) -> Int {
        session.workspaceList.count { $0.id == id }
    }

    static func checkNewWorkspace() async {
        await checkWorkspaceRight()
        await checkWorkspaceForm()
        await checkClosedWorkspaceForm()
        await checkRefusedWorkspace()
    }

    private static func checkWorkspaceRight() async {
        let session = syntheticSession(client: FakeSite.client())
        session.go(to: "general")
        guard let (window, host) = realWindow(session, width: 1200, height: 600) else { return }
        /// Where the rail's list ends, from the window's bottom. The button under it takes its height from the list.
        func listEnd() -> CGFloat {
            table(1, in: host)?.enclosingScrollView.map { $0.convert($0.bounds, to: nil).minY } ?? 0
        }
        await wait(until: { listEnd() > 0 })
        let without = listEnd()
        check("new workspace: no button before the server has said", !session.canCreateWorkspaces)
        for (name, answer) in [("no", #"{"has_permission": false}"#), ("an odd answer", #""yes""#), ("a failure", nil)] {
            session.canCreateWorkspaces = true
            FakeSite.answer("has_permission", answer)
            await session.loadWorkspaceRight()
            check("new workspace: no button after \(name)", !session.canCreateWorkspaces)
        }
        FakeSite.answer("has_permission", #"{"has_permission": true}"#)
        session.refreshExtras()
        await wait("new workspace: the button takes its place once the server says yes") {
            // 32 of the button and 6 of room above it.
            session.canCreateWorkspaces && abs(listEnd() - without - 38) < 1
        }
        session.canCreateWorkspaces = false
        await wait("new workspace: and gives it back with the right") { abs(listEnd() - without) < 1 }
        window.orderOut(nil)
        session.stop()
    }

    private static func checkWorkspaceForm() async {
        let session = syntheticSession(client: FakeSite.client())
        session.workspaces = [Workspace(id: "Acme", name: "Acme")]
        session.go(to: "general")
        var closed = 0
        let form = NewWorkspaceForm()
        form.name = "  \n "
        await form.create(in: session) { closed += 1 }
        check("new workspace: only spaces is no name", !form.canCreate && FakeSite.count("insert") == 0 && closed == 0)

        (form.name, form.kind, form.about) = (" Design Guild ", .private, "Crit")
        FakeSite.answer("insert", nil)
        await form.create(in: session) { closed += 1 }
        check("new workspace: a refusal says why and keeps the form",
              form.failure?.isEmpty == false && closed == 0 && form.canCreate
                  && (form.name, form.kind, form.about) == (" Design Guild ", .private, "Crit"))
        check("new workspace: and changes nothing else",
              session.workspaces.map(\.id) == ["Acme"] && session.selectedID == "general" && session.notice == nil)

        FakeSite.hold("insert")
        FakeSite.answer("get_list", #"""
            [{"name": "Acme", "type": "Public", "workspace_member_name": "m1"},
             {"name": "Design Guild", "type": "Private", "workspace_member_name": "m2"}]
            """#)
        FakeSite.answer("get_all_channels", #"{"channels": [], "dm_channels": []}"#)
        let running = Task { await form.create(in: session) { closed += 1 } }
        await wait("new workspace: a request runs") { form.isCreating }
        await wait("new workspace: the server has it") { FakeSite.count("insert") == 2 }
        check("new workspace: Create waits while it does, and the old error is gone", !form.canCreate && form.failure == nil)
        FakeSite.release("insert", made)
        await running.value
        let sent = FakeSite.bodies("insert").last ?? ""
        check("new workspace: the name goes without the spaces around it",
              sent.contains(#""workspace_name":"Design Guild""#) && sent.contains(#""type":"Private""#))
        check("new workspace: success closes the form once", closed == 1)
        check("new workspace: lists it once", times("Design Guild", in: session) == 1)
        check("new workspace: reloads the workspaces and the channels",
              FakeSite.count("get_list") == 1 && FakeSite.count("get_all_channels") == 1)
        check("new workspace: and shows it", session.area == .workspace("Design Guild") && session.selectedID == nil)
        session.stop()
    }

    private static func checkClosedWorkspaceForm() async {
        // The popover closed while the request ran. The lists cannot be fetched, which must not lose the new one.
        let session = syntheticSession(client: FakeSite.client())
        session.go(to: "general")
        let area = session.area
        var closed = 0
        FakeSite.hold("insert")
        let left = NewWorkspaceForm()
        left.name = "Design Guild"
        let late = Task { await left.create(in: session) { closed += 1 } }
        await wait("new workspace: another request is out") { FakeSite.count("insert") == 1 }
        left.isClosed = true
        FakeSite.release("insert", made)
        await late.value
        check("new workspace: after the form is gone it is listed once, and takes me nowhere",
              times("Design Guild", in: session) == 1 && session.area == area && session.selectedID == "general" && closed == 0)

        let refused = Task { await left.create(in: session) { closed += 1 } }
        await wait("new workspace: a third request is out") { FakeSite.count("insert") == 2 }
        FakeSite.release("insert", nil)
        await refused.value
        check("new workspace: a late failure becomes a notice", session.notice?.hasPrefix("Couldn't create Design Guild. ") == true)
        session.stop()

        let stopped = syntheticSession(client: FakeSite.client())
        FakeSite.hold("insert")
        let form = NewWorkspaceForm()
        form.name = "Design Guild"
        let after = Task { await form.create(in: stopped) { closed += 1 } }
        await wait("new workspace: a last request is out") { FakeSite.count("insert") == 1 }
        stopped.stop()
        FakeSite.release("insert", made)
        await after.value
        check("new workspace: a session that has ended gets nothing", stopped.workspaces.isEmpty && closed == 0)
    }

    private static func checkRefusedWorkspace() async {
        func refusal(_ status: Int, _ body: String) async -> String? {
            let session = syntheticSession(client: SearchFakeSite.client { _ in .init(status: status, body: body) })
            defer { session.stop() }
            let form = NewWorkspaceForm()
            form.name = "Acme"
            await form.create(in: session) {}
            return form.failure
        }
        let forbidden = await refusal(403, "{}")
        check("new workspace: a 403 says who may", forbidden == "Only Raven admins can create workspaces.")
        let taken = await refusal(409, #"{"_server_messages": "[\"{\\\"message\\\": \\\"Raven Workspace Acme already exists\\\"}\"]"}"#)
        check("new workspace: a taken name shows the server's words", taken == "Raven Workspace Acme already exists")
    }

    /// The test users are neither Raven admins nor system managers.
    static func checkNewWorkspaceLive(_ aliceLogin: Credentials) async {
        let client = RavenClient(credentials: aliceLogin)
        let may = try? await client.canCreateWorkspace()
        check("new workspace live: the server answers that a test user may not", may == false)
        guard may == false, let session = try? await Session.open(aliceLogin, notifier: Notifier()) else { return }
        let form = NewWorkspaceForm()
        form.name = "Selftest \(UUID().uuidString.prefix(8))"
        await form.create(in: session) {}
        check("new workspace live: and refuses the creation the way the app expects",
              form.failure == "Only Raven admins can create workspaces.")
        // Only if the server let it through after all.
        _ = try? await client.http.post("frappe.client.delete", ["doctype": "Raven Workspace", "name": form.name])
        session.stop()
    }
}
#endif
