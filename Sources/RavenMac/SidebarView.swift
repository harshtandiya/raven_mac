import RavenKit
import SwiftUI

struct SidebarView: View {
    let session: Session
    @SceneStorage("showsNotJoined") private var showsNotJoined = false

    var body: some View {
        List(selection: selection) {
            ForEach(session.sections) { section in
                if section.kind == .notJoined {
                    Section(section.title, isExpanded: $showsNotJoined) { rows(section) }
                } else {
                    Section(section.title) { rows(section) }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if session.sections.isEmpty {
                ContentUnavailableView("No Channels", systemImage: "number", description: Text("Channels you join on the site show up here."))
            }
        }
    }

    private var selection: Binding<String?> {
        Binding { session.selectedID } set: { if let id = $0 { session.select(id) } }
    }

    private func rows(_ section: SidebarSection) -> some View {
        ForEach(section.channels) { channel in
            SidebarRow(session: session, channel: channel).tag(channel.id)
        }
    }
}

struct SidebarRow: View {
    let session: Session
    let channel: Channel

    private var unread: Int { session.unread[channel.id] ?? 0 }
    private var isLoud: Bool { unread > 0 && !channel.isMuted }

    var body: some View {
        HStack(spacing: 7) {
            ChannelIcon(session: session, channel: channel)
            Text(session.title(of: channel))
                .fontWeight(isLoud ? .semibold : .regular)
                .lineLimit(1)
            Spacer(minLength: 4)
            if isLoud {
                Text(unread > 99 ? "99+" : String(unread))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: .capsule)
            } else if channel.isMuted {
                Image(systemName: "bell.slash.fill").font(.caption).foregroundStyle(.secondary)
            }
        }
        .opacity(channel.isMuted ? 0.55 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [session.title(of: channel)]
        if isLoud { parts.append("\(unread) unread") }
        if channel.isMuted { parts.append("muted") }
        return parts.joined(separator: ", ")
    }
}

/// The avatar of a DM, or the sign for the kind of channel.
struct ChannelIcon: View {
    let session: Session
    let channel: Channel
    var size: CGFloat = 20

    var body: some View {
        if channel.isDirectMessage {
            let peer = channel.peerID.flatMap { session.users[$0] }
            AvatarView(user: peer, name: peer?.fullName ?? channel.name, size: size, load: session.client.data(at:))
        } else {
            Image(systemName: channel.kind == .private ? "lock.fill" : "number")
                .font(.system(size: size * 0.6, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}
