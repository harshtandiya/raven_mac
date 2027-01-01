import RavenKit
import SwiftUI

/// Column 1: the areas, the workspaces, and me, as a narrow rail. A plain system sidebar: the system draws its
/// material and the selection.
struct AreaList: View {
    /// The window's three buttons sit centred over it.
    static let width: CGFloat = 84

    let session: Session

    var body: some View {
        let workspaces = session.workspaceList
        // Not insets over the list: rows that scroll would show through the window buttons and me.
        VStack(spacing: 0) {
            List(selection: selection) {
                row(.directMessages, "DMs", "bubble.left.and.bubble.right", count: session.directMessageCount)
                row(.threads, "Threads", "text.bubble", count: session.unreadThreadCount)
                row(.notifications, "Notifications", "bell", count: session.unreadNotificationCount)
                row(.saved, "Saved", "bookmark")
                // No header: "Workspaces" is wider than the rail. A line sets them apart, in a row of its own in place of a
                // section's gap. The keys step over it. Out to the selection's width.
                if !workspaces.isEmpty {
                    Divider().padding(.horizontal, -6).selectionDisabled().accessibilityHidden(true)
                }
                ForEach(workspaces) { workspace in
                    AreaRow(title: workspace.name, count: session.mentionCount(in: workspace.id)) {
                        WorkspaceTile(workspace: workspace, size: 24, load: session.client.data(at:))
                    }
                    .tag(Area.workspace(workspace.id))
                    .help(workspace.name)
                }
                if !session.joinableWorkspaces.isEmpty { more }
            }
            .listStyle(.sidebar)
            // The line's row is as low as the system lets a sidebar row be. The other rows have their own height.
            .environment(\.sidebarRowSize, .small)
            // A scroller that is always shown would take a fifth of the rail.
            .scrollIndicators(.never)
            .background(ClickHandsOnFocus())
            // A list that touches the title bar reaches under it.
            .padding(.top, 1)
            if session.canCreateWorkspaces { NewWorkspaceButton(session: session) }
            me
        }
    }

    /// The selected area has the filled symbol, where there is one.
    private func row(_ area: Area, _ title: String, _ icon: String, count: Int = 0) -> some View {
        AreaRow(title: title, icon: icon, count: count)
            .symbolVariant(session.area == area ? .fill : .none)
            .tag(area)
            .help(title)
    }

    /// A button, not a row to select: it leads to no list.
    private var more: some View {
        Button {
            session.openForm = .joinWorkspace
        } label: {
            AreaRow(title: "More", icon: "ellipsis", count: 0)
        }
        .buttonStyle(.plain)
        .selectionDisabled()
        .help("Workspaces you can join")
        .popover(isPresented: session.isShowing(.joinWorkspace), arrowEdge: .trailing) {
            JoinableList(session: session) { session.openForm = nil }
        }
        .onDisappear { session.isShowing(.joinWorkspace).wrappedValue = false }
    }

    private var selection: Binding<Area?> {
        Binding { session.area } set: { if let area = $0 { session.show(area, focus: isClick) } }
    }

    private var me: some View {
        let isOnline = session.isOnline(session.me.id)
        let name = "\(session.me.fullName), \(isOnline ? "Online" : "Away")"
        return AvatarView(
            user: session.me, name: session.me.fullName, size: 32, isOnline: isOnline, ring: .clear, isSquare: true,
            load: session.client.data(at:)
        )
        .help(name)
        .accessibilityElement()
        .accessibilityLabel(name)
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        // Its center is level with the composer's row of buttons, 33 points from the bottom.
        .padding(.bottom, 17)
    }
}

/// A drag on the divider folds a sidebar away, also one of a fixed width, and with no button and no menu item it
/// would stay away. So would one that an earlier version left folded. SwiftUI has no switch for that.
/// It goes beside the sidebar, not in it: a folded one is not laid out.
struct NeverFolds: NSViewRepresentable {
    func makeNSView(context: Context) -> NeverFoldsView { NeverFoldsView() }

    func updateNSView(_ view: NeverFoldsView, context: Context) {}
}

final class NeverFoldsView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // On layout too: the view is in the window before the split view has its items.
    override func layout() {
        super.layout()
        var view = superview
        while let parent = view, !(parent is NSSplitView) { view = parent.superview }
        guard let column = ((view as? NSSplitView)?.delegate as? NSSplitViewController)?.splitViewItems.first else { return }
        column.canCollapse = false
        // Not now: this is in the middle of the layout that it changes.
        if column.isCollapsed { DispatchQueue.main.async { column.isCollapsed = false } }
    }
}

/// A focused sidebar draws its selection blue: the sign of keyboard use. So a click does not leave the keyboard in
/// column 1. Where the composer does not take it, column 2's list does.
private struct ClickHandsOnFocus: NSViewRepresentable {
    func makeNSView(context: Context) -> ClickHandOnView { ClickHandOnView() }

    func updateNSView(_ view: ClickHandOnView, context: Context) {}
}

final class ClickHandOnView: NSView {
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            if let self, event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) {
                handOn(after: event.type)
            }
            return event
        }
    }

    /// A key leaves the keyboard where it is.
    func handOn(after event: NSEvent.EventType?) {
        guard Motion.isClick(event) else { return }
        // Not while the table tracks the mouse: column 2 still shows the old list then.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in Task { @MainActor in await self?.handOn() } }
    }

    private func handOn() async {
        guard let window, let focused = window.firstResponder as? NSTableView, isColumnOne(focused) else { return }
        // ponytail: a list that is still loading is waited for 2 s; after that the keyboard stays nowhere.
        for _ in 0..<20 {
            window.makeFirstResponder(window.contentView.flatMap(listOfColumnTwo))
            try? await Task.sleep(for: .milliseconds(100))
            // No list yet, or it was the old area's, which has gone and left the keyboard with nobody.
            guard window.firstResponder === window else { return }
        }
    }

    /// Column 2's list reaches under column 1, but also beyond it.
    private func isColumnOne(_ table: NSTableView) -> Bool {
        table.convert(table.bounds, to: nil).maxX <= convert(bounds, to: nil).maxX + 1
    }

    private func listOfColumnTwo(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table is TranscriptNSTableView || isColumnOne(table) ? nil : table }
        return view.subviews.lazy.compactMap { self.listOfColumnTwo(in: $0) }.first
    }
}

/// The public workspaces I can join.
struct JoinableList: View {
    let session: Session
    let close: () -> Void

    var body: some View {
        List(session.joinableWorkspaces) { workspace in
            HStack(spacing: 10) {
                WorkspaceTile(workspace: workspace, size: 24, load: session.client.data(at:))
                Text(workspace.name).lineLimit(1).help(workspace.name)
                Spacer(minLength: 8)
                Button("Join") {
                    close()
                    session.join(workspace)
                }
                .accessibilityLabel("Join \(workspace.name)")
            }
            .padding(.vertical, 3)
        }
        .frame(width: 280, height: min(320, CGFloat(session.joinableWorkspaces.count) * 38 + 20))
    }
}

/// An icon with its name under it. Every row is as tall as the others, whatever its icon and script.
struct AreaRow<Icon: View>: View {
    /// 3 points of air at each side inside the selection's shape, and just wide enough for "Notifications".
    static var labelWidth: CGFloat { 58 }
    /// One style for both states, or the label shifts when it is selected. A little tight, or "Notifications" does not fit.
    static func label(_ title: String) -> Text { Text(title).font(.system(size: 10)).tracking(-0.3) }

    let title: String
    let count: Int
    @ViewBuilder let icon: Icon

    var body: some View {
        VStack(spacing: 3) {
            icon
                .font(.system(size: 17))
                .frame(width: 24, height: 24)
                // From its own left edge, so a wide number grows away from the symbol.
                .overlay(alignment: .topLeading) {
                    // "99+" is wider, so it starts further in, to end inside the selection.
                    if count > 0 { CountBadge(count: count).fixedSize().offset(x: count > 99 ? 11 : 15, y: -4) }
                }
            Self.label(title).lineLimit(1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: 12)
        }
        .frame(width: Self.labelWidth)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        // The list insets its rows further than it insets the selection.
        .padding(.horizontal, -8)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(count > 0 ? String(count) : "")
    }
}

extension AreaRow where Icon == Image {
    init(title: String, icon: String, count: Int) {
        self.init(title: title, count: count) { Image(systemName: icon) }
    }
}
