#if DEBUG
import AppKit
@testable import RavenKit
import SwiftUI

/// Workspaces in column 1, and the panes beside it.
extension SelfTest {
    static func checkSidebar() async {
        await checkOneWorkspace()
        await checkRailLine()
        await checkJoining()
        checkMissingServer()
        await checkPanes()
    }

    private static func settle(_ milliseconds: Int = 600) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    /// Column 2's field says what it narrows, and fits the narrowest list: 10 points each side, and the field's own inset.
    private static func checkPrompts(_ session: Session) {
        let areas: [(Area, String)] = [
            (.workspace("Acme"), "Filter channels"), (.directMessages, "Filter people"), (.threads, "Filter threads"),
            (.notifications, "Filter notifications"), (.saved, "Filter saved messages"),
        ]
        let was = session.area
        var widest: CGFloat = 0
        for (area, prompt) in areas {
            session.area = area
            check("column 2: its field says \"\(prompt)\"", ListColumn(session: session).searchPrompt == prompt)
            widest = max(widest, NSHostingView(rootView: Text(prompt).fixedSize()).fittingSize.width)
        }
        session.area = was
        let room = PaneWidths.listLimits.lowerBound - 20 - 16
        print("      column 2: the widest prompt is \(widest), the narrowest field holds \(room)")
        check("column 2: and none is cut at its minimum width", widest <= room)
    }

    private static func checkOneWorkspace() async {
        let (session, _) = seededSession()
        session.channels["launch"] = nil
        session.workspaces = [Workspace(id: "Acme", name: "Acme")]
        session.go(to: "general")
        guard let (window, host) = realWindow(session, width: 1200, height: 600) else { return }
        await wait(until: { table(1, in: host)?.numberOfRows == 6 })
        // The four areas, the line and the workspace.
        check("workspaces: one workspace still has its line", table(1, in: host)?.numberOfRows == 6)
        check("workspaces: and column 2 is called by its name",
              ListColumn(session: session).title == "Acme")
        checkPrompts(session)
        window.orderOut(nil)
        session.stop()
    }

    /// The line over the workspaces is a row of the list, which the keyboard must step over.
    private static func checkRailLine() async {
        let (session, _) = seededSession()
        session.go(to: "general")
        session.show(.saved)
        guard let (window, host) = realWindow(session, width: 1200, height: 600) else { return }
        await wait(until: { table(1, in: host)?.selectedRow == 3 })
        guard let rail = table(1, in: host), rail.selectedRow == 3 else {
            return check("rail line: Saved is selected in the rail", false)
        }
        window.makeFirstResponder(rail)
        func press(_ key: Int, _ code: UInt16) {
            let characters = String(UnicodeScalar(key)!)
            rail.keyDown(with: NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
        }
        press(NSDownArrowFunctionKey, 125)
        await wait("rail line: ↓ goes from Saved to the first workspace") {
            session.area == .workspace("Acme") && rail.selectedRow == 5
        }
        press(NSUpArrowFunctionKey, 126)
        await wait("rail line: and ↑ back") { session.area == .saved && rail.selectedRow == 3 }
        // No workspace at all, so nothing to set apart.
        session.channels = session.channels.filter { $0.value.isDirectMessage }
        await wait(until: { rail.numberOfRows == 4 })
        check("rail line: no line without workspaces", rail.numberOfRows == 4)
        window.orderOut(nil)
        session.stop()
    }

    private static func checkJoining() async {
        let session = syntheticSession(client: FakeSite.client())
        let mine = #"{"name": "Acme", "type": "Private", "workspace_member_name": "m1"}"#
        let open = #"{"name": "Book Club", "type": "Public"}"#
        FakeSite.answer("get_list", "[\(mine), \(open)]")
        // Left over from before: a channel that names the workspace must not make it look joined.
        session.channels["reads"] = Channel(id: "reads", name: "reads", kind: .open, workspace: "Book Club")
        await session.loadWorkspaces()
        check("workspaces: one I can join is kept apart",
              session.joinableWorkspaces.map(\.id) == ["Book Club"] && session.workspaces.map(\.id) == ["Acme"])
        check("workspaces: and is not listed as joined", !session.workspaceList.contains { $0.id == "Book Club" })

        guard let book = session.joinableWorkspaces.first else { return }
        FakeSite.answer("join_workspace", nil)
        session.show(.directMessages)
        session.join(book)
        await wait("join: a failure says why") { session.notice?.hasPrefix("Couldn't join Book Club. ") == true }
        await wait("join: and it is still there to join") { session.joinableWorkspaces == [book] }
        check("join: nothing else moves after a failure",
              session.area == .directMessages && !session.workspaceList.contains { $0.id == "Book Club" })

        FakeSite.answer("join_workspace", #"{"name": "m2"}"#)
        FakeSite.answer("get_list", #"[\#(mine), {"name": "Book Club", "type": "Public", "workspace_member_name": "m2"}]"#)
        FakeSite.answer("get_all_channels", #"""
            {"channels": [{"name": "reads", "type": "Open", "workspace": "Book Club"}], "dm_channels": []}
            """#)
        await wait("join: ready for another try") { !session.busyIDs.contains(book.id) }
        session.join(book)
        await wait("join: then the workspace is shown, with its channel") {
            session.area == .workspace("Book Club") && session.selectedID == "reads"
        }
        check("join: and nothing is left to join",
              session.joinableWorkspaces.isEmpty && session.workspaces.map(\.id) == ["Acme", "Book Club"])
        session.stop()
    }

    private static func checkMissingServer() {
        let session = syntheticSession()
        session.handle(.unreachable(address: "127.0.0.1:9"))
        check("live: a missing server is named", session.missingServer == "127.0.0.1:9")
        session.handle(.connected(isReconnect: false))
        check("live: and the line goes when one comes back", session.missingServer == nil)
        session.handle(.unreachable(address: "127.0.0.1:9"))
        session.retryConnection()
        check("live: Try Again takes the line away", session.missingServer == nil)
        session.stop()
    }

    // MARK: Panes

    /// As a mouse does it, `by` points to the right from `start`.
    private static func drag(_ window: NSWindow, from start: NSPoint, by distance: CGFloat, settleAfter: Bool = false) async {
        func send(_ type: NSEvent.EventType, x: CGFloat) {
            guard let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: start.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)
            else { return }
            window.sendEvent(event)
        }
        send(.leftMouseDown, x: start.x)
        for step in 1...4 {
            send(.leftMouseDragged, x: start.x + distance * CGFloat(step) / 4)
            await settle(40)
        }
        send(.leftMouseUp, x: start.x + distance)
        if settleAfter { await settle(300) }
    }

    /// The right edge of column 2, in window coordinates.
    static func listEdge(_ host: NSView) -> CGFloat {
        table(2, in: host)?.enclosingScrollView.map { $0.convert($0.bounds, to: nil).maxX } ?? 0
    }

    private static func checkPanes() async {
        // A store of this process's own: two runs side by side must not read each other's widths.
        // Named by a path, so its file is in the temporary folder and not in ~/Library/Preferences.
        let suite = URL.temporaryDirectory.appending(path: "raven-panes-\(getpid())").path
        let store = UserDefaults(suiteName: suite)!
        defer {
            store.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(atPath: suite + ".plist")
        }

        var (session, root) = seededSession()
        session.select("dm1")
        guard var (window, host) = realWindow(session, width: 1400, height: 700, store: store) else { return }
        (window as? OffscreenWindow)?.looksKey = true
        session.openThread(root)
        // The table, not its scroll view: that one reaches under column 1.
        func width(_ column: Int) -> CGFloat { table(column, in: host).map { $0.convert($0.bounds, to: nil).width } ?? 0 }
        func thread() -> CGFloat { inputs(in: host).first { $0.channelID == root.id }?.enclosingScrollView?.frame.width ?? 0 }
        func listHandle() -> NSPoint { NSPoint(x: listEdge(host) + Theme.gap / 2, y: 300) }
        await wait(until: {
            views(NSSplitView.self, in: host).count == 1 && inputs(in: host).count == 2
                && table(2, in: host) != nil && listEdge(host) > 0 && thread() > 0
        })
        check("panes: no split divider but column 1's", views(NSSplitView.self, in: host).count == 1)
        let list = width(2), pane = thread()
        checkNoDivider(window, host, list: listEdge(host), thread: 1400 - Theme.gap - 318)

        await drag(window, from: listHandle(), by: 40)
        await wait(until: { abs(width(2) - list - 40) < 1 })
        print("      panes: list \(list) → \(width(2))")
        check("panes: column 2 can be resized", abs(width(2) - list - 40) < 1)
        await drag(window, from: NSPoint(x: 1400 - Theme.gap - 318 - Theme.gap / 2, y: 300), by: -60)
        await wait(until: { abs(thread() - pane - 60) < 1 })
        print("      panes: thread text \(pane) → \(thread())")
        check("panes: the thread can be resized", abs(thread() - pane - 60) < 1)
        check("panes: the widths are kept for the next launch",
              ["listWidth", "threadWidth"].map { store.double(forKey: $0) } == [Double(list) + 40, 378])

        await drag(window, from: listHandle(), by: 900)
        await wait(until: { abs(width(2) - PaneWidths.listLimits.upperBound) < 1 })
        check("panes: column 2 stops at its widest", abs(width(2) - PaneWidths.listLimits.upperBound) < 1)
        await drag(window, from: listHandle(), by: -900)
        await wait(until: { abs(width(2) - PaneWidths.listLimits.lowerBound) < 1 })
        check("panes: and at its narrowest", abs(width(2) - PaneWidths.listLimits.lowerBound) < 1)
        await drag(window, from: NSPoint(x: 1400 - Theme.gap - 378 - Theme.gap / 2, y: 300), by: 900, settleAfter: true)
        check("panes: the thread cannot be dragged shut", session.thread?.id == root.id && abs(pane - thread() - 38) < 1)
        window.orderOut(nil)
        session.stop()

        (session, root) = seededSession()
        session.select("dm1")
        guard let next = realWindow(session, width: 1400, height: 700, store: store) else { return }
        (window, host) = next
        await wait(until: { abs(width(2) - PaneWidths.listLimits.lowerBound) < 1 })
        check("panes: a new window has the width left before", abs(width(2) - PaneWidths.listLimits.lowerBound) < 1)
        window.orderOut(nil)
        session.stop()
    }

    /// The canvas runs from column 2 to the cards, with no line in it.
    private static func checkNoDivider(_ window: NSWindow, _ host: NSView, list: CGFloat, thread: CGFloat) {
        guard let bitmap = capture(window) else { return print("skip panes: no divider is drawn, no screen capture") }
        let scale = CGFloat(bitmap.pixelsWide) / window.frame.width
        func level(_ x: Int, _ y: Int) -> CGFloat {
            let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
            return color.map { ($0.redComponent + $0.greenComponent + $0.blueComponent) / 3 } ?? 0
        }
        for (name, edges) in [("column 2", list - 3 ... list + Theme.gap - 1), ("the card", thread - Theme.gap ... thread - 1)] {
            var worst: CGFloat = 0
            for y in [120, 300, 500, 640] {
                let row = Int(CGFloat(y) * scale)
                let canvas = level(Int(edges.lowerBound * scale), row)
                for x in Int(edges.lowerBound * scale)..<Int(edges.upperBound * scale) { worst = max(worst, abs(level(x, row) - canvas)) }
            }
            print("      panes: beside \(name) the canvas varies by \(worst)")
            // The card's own shadow reaches in a little. A divider differs by about 0.1.
            check("panes: no divider is drawn beside \(name)", worst < 0.05)
        }
    }
}
#endif
