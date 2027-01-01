import RavenKit
import SwiftUI

/// Column 1: the areas, the workspaces, and me. A plain system sidebar: the system draws its glass and the selection.
struct AreaList: View {
    let session: Session
    @ViewState private var isPickingWorkspace = false

    var body: some View {
        let workspaces = session.workspaceList
        List(selection: selection) {
            AreaRow(title: "Search", icon: "magnifyingglass", count: 0).tag(Area.search)
            AreaRow(title: "DMs", icon: "bubble.left.and.bubble.right", count: session.directMessageCount).tag(Area.directMessages)
            AreaRow(title: "Threads", icon: "text.bubble", count: session.unreadThreadCount).tag(Area.threads)
            AreaRow(title: "Notifications", icon: "bell", count: session.unreadNotificationCount).tag(Area.notifications)
            AreaRow(title: "Saved", icon: "bookmark", count: 0).tag(Area.saved)
            if !workspaces.isEmpty || !session.joinableWorkspaces.isEmpty {
                Section {
                    ForEach(workspaces) { workspace in
                        AreaRow(title: workspace.name, count: session.mentionCount(in: workspace.id)) {
                            WorkspaceTile(workspace: workspace, load: session.client.data(at:))
                        }
                        .tag(Area.workspace(workspace.id))
                        .help(workspace.name)
                    }
                    if !session.joinableWorkspaces.isEmpty { more }
                } header: {
                    SectionTitle(title: "Workspaces")
                }
            }
        }
        .listStyle(.sidebar)
        .background(ClickHandsOnFocus())
        .safeAreaInset(edge: .bottom, spacing: 0) { me }
    }

    /// A button, not a row to select: it leads to no list.
    private var more: some View {
        Button {
            isPickingWorkspace = true
        } label: {
            AreaRow(title: "More", icon: "ellipsis", count: 0).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .selectionDisabled()
        .help("Workspaces you can join")
        .popover(isPresented: $isPickingWorkspace, arrowEdge: .trailing) {
            JoinableList(session: session) { isPickingWorkspace = false }
        }
    }

    private var selection: Binding<Area?> {
        Binding { session.area } set: { if let area = $0 { session.show(area, focus: isClick) } }
    }

    private var me: some View {
        let isOnline = session.isOnline(session.me.id)
        return HStack(spacing: 8) {
            AvatarView(
                user: session.me, name: session.me.fullName, size: 28, isOnline: isOnline, ring: .clear,
                load: session.client.data(at:))
            VStack(alignment: .leading, spacing: 0) {
                Text(session.me.fullName).font(.callout).lineLimit(1)
                Text(isOnline ? "Online" : "Away").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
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
            if let list = window.contentView.flatMap(listOfColumnTwo) {
                window.makeFirstResponder(list)
                return
            }
            window.makeFirstResponder(nil)
            try? await Task.sleep(for: .milliseconds(100))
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

/// Not a `Label` with a badge: their spacing does not leave room for "Notifications" in a slim column.
struct AreaRow<Icon: View>: View {
    let title: String
    let count: Int
    @ViewBuilder let icon: Icon

    var body: some View {
        HStack(spacing: 4) {
            icon.frame(width: 20)
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
            if count > 0 {
                Text(count > 99 ? "99+" : String(count)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .fixedSize()
            }
        }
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
