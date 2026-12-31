import RavenKit
import SwiftUI

/// Finds a channel or person by name. Used many times a day, so it opens and closes without animation.
struct QuickSwitcher: View {
    let session: Session
    @ViewState var query = ""
    @ViewState private var index = 0

    private var results: [Channel] {
        let candidates = session.channels.values.filter { !query.isEmpty || $0.id != session.selectedID }
        return Array(ChatLogic.rank(query, Array(candidates), unread: session.unread, name: session.title(of:)).prefix(50))
    }

    var body: some View {
        let results = results
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                ChatTextView(text: $query, placeholder: "Go to channel or person", fontSize: 17, maxHeight: 24) { handle($0, results) }
            }
            .padding(14)
            Divider()
            if results.isEmpty {
                Text("No matches").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(24)
            } else {
                list(results)
            }
        }
        .frame(width: 460)
        .background(.regularMaterial, in: shape)
        .overlay { shape.strokeBorder(.separator) }
        .clipShape(shape)
        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
        .onChange(of: query) { index = 0 }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 14, style: .continuous) }

    private func list(_ results: [Channel]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { position, channel in
                        Button { open(channel) } label: { row(channel, isSelected: position == index) }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(position == index ? .isSelected : [])
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 332)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: index) { if results.indices.contains(index) { proxy.scrollTo(results[index].id) } }
        }
    }

    private func row(_ channel: Channel, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            ChannelIcon(session: session, channel: channel, size: 22)
            Text(session.title(of: channel)).lineLimit(1)
            if let workspace = channel.workspace, !channel.isDirectMessage {
                Text(workspace).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let unread = session.unread[channel.id], !channel.isMuted {
                Text("\(unread) unread").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(isSelected ? AnyShapeStyle(.tint.opacity(0.22)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
        .contentShape(.rect)
    }

    private func handle(_ command: Selector, _ results: [Channel]) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown):
            index = min(index + 1, max(results.count - 1, 0))
        case #selector(NSResponder.moveUp):
            index = max(index - 1, 0)
        case #selector(NSResponder.insertNewline):
            if results.indices.contains(index) { open(results[index]) }
        case #selector(NSResponder.cancelOperation):
            session.isSwitcherShown = false
        default:
            return false
        }
        return true
    }

    private func open(_ channel: Channel) {
        session.isSwitcherShown = false
        session.select(channel.id)
    }
}
