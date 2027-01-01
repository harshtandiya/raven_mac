import RavenKit
import SwiftUI

/// Column 1: the areas, the workspaces, and me.
struct AreaList: View {
    let session: Session
    @ViewState private var isPickingWorkspace = false

    var body: some View {
        let workspaces = session.workspaceList
        List(selection: selection) {
            row(.directMessages, AreaRow(title: "DMs", icon: "bubble.left.and.bubble.right", count: session.directMessageCount))
            row(.threads, AreaRow(title: "Threads", icon: "text.bubble", count: session.unreadThreadCount))
            row(.notifications, AreaRow(title: "Notifications", icon: "bell", count: session.unreadNotificationCount))
            row(.saved, AreaRow(title: "Saved", icon: "bookmark", count: 0))
            if !workspaces.isEmpty || !session.joinableWorkspaces.isEmpty {
                Section("Workspaces") {
                    ForEach(workspaces) { workspace in
                        row(.workspace(workspace.id), AreaRow(title: workspace.name, count: session.mentionCount(in: workspace.id)) {
                            WorkspaceTile(workspace: workspace, load: session.client.data(at:))
                        })
                        .help(workspace.name)
                    }
                    if !session.joinableWorkspaces.isEmpty { more }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { me }
    }

    /// A button, not a row to select: it leads to no list.
    private var more: some View {
        Button {
            isPickingWorkspace = true
        } label: {
            AreaRow(title: "More…", icon: "ellipsis", count: 0).contentShape(.rect)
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

    private func row(_ area: Area, _ content: some View) -> some View {
        content
            .tag(area)
            // A focused list turns `.primary` white, which the pale fill cannot carry.
            .foregroundStyle(Color(nsColor: .textColor))
            .listRowBackground(
                session.area == area
                    ? RoundedRectangle(cornerRadius: 8).fill(Theme.areaSelected).padding(.horizontal, 8) : nil)
    }

    private var me: some View {
        let isOnline = session.isOnline(session.me.id)
        return HStack(spacing: 8) {
            AvatarView(
                user: session.me, name: session.me.fullName, size: 28, isOnline: isOnline, ring: Theme.canvas,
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
