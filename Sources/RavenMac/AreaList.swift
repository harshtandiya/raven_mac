import RavenKit
import SwiftUI

/// Column 1: the areas, the workspaces, and me.
struct AreaList: View {
    let session: Session

    var body: some View {
        let workspaces = session.workspaceList
        List(selection: selection) {
            row(.directMessages, "DMs", "bubble.left.and.bubble.right", session.directMessageCount)
            row(.threads, "Threads", "text.bubble", session.unreadThreadCount)
            row(.notifications, "Notifications", "bell", session.unreadNotificationCount)
            row(.saved, "Saved", "bookmark", 0)
            if workspaces.count == 1 {
                row(.workspace(workspaces[0].id), "Channels", "number", session.mentionCount(in: workspaces[0].id))
            } else if !workspaces.isEmpty {
                Section("Workspaces") {
                    ForEach(workspaces) { workspace in
                        row(.workspace(workspace.id), workspace.name, Self.tile(workspace.name), session.mentionCount(in: workspace.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { me }
    }

    /// The first letter in a square. Not every letter and digit has a symbol.
    private static func tile(_ name: String) -> String {
        guard let first = name.lowercased().first, first.isASCII, first.isLetter || first.isNumber else { return "square.grid.2x2" }
        return "\(first).square"
    }

    private var selection: Binding<Area?> {
        Binding { session.area } set: { if let area = $0 { session.show(area, focus: isClick) } }
    }

    private func row(_ area: Area, _ title: String, _ icon: String, _ count: Int) -> some View {
        AreaRow(title: title, icon: icon, count: count)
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

/// Not a `Label` with a badge: their spacing does not leave room for "Notifications" in a slim column.
struct AreaRow: View {
    let title: String
    let icon: String
    let count: Int

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon).frame(width: 18)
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
