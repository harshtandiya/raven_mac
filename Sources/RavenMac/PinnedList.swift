import RavenKit
import SwiftUI

/// The pin and its number in a channel's header, there only with pins.
struct PinnedButton: View {
    let session: Session
    let channel: Channel

    var body: some View {
        let count = channel.pinnedMessageIDs.count
        // The popover stays when the last one is unpinned from it.
        if count > 0 || session.openForm == .pinned {
            Button {
                session.openForm = .pinned
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "pin")
                    Text("\(count)").monospacedDigit()
                }
            }
            .buttonStyle(.borderless)
            .help("Pinned messages")
            .accessibilityLabel(count == 1 ? "1 pinned message" : "\(count) pinned messages")
            .popover(isPresented: session.isShowing(.pinned), arrowEdge: .bottom) {
                PinnedList(session: session, channelID: channel.id)
            }
            .onDisappear { session.isShowing(.pinned).wrappedValue = false }
        }
    }
}

struct PinnedList: View {
    private static let width: CGFloat = 340, maxHeight: CGFloat = 420

    let session: Session
    let channelID: String

    /// Kept while a newer answer is on its way.
    @ViewState private var messages: [Message]?
    @ViewState private var failure: String?
    @ViewState private var tries = 0
    @ViewState private var height: CGFloat = 0

    private struct Load: Equatable {
        var ids: [String]
        var tries: Int
    }

    private var ids: [String] { session.channels[channelID]?.pinnedMessageIDs ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Pinned Messages").font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 14)
            content.frame(maxWidth: .infinity)
        }
        .font(.system(size: 13))
        .padding(.vertical, 10)
        .frame(width: Self.width)
        .task(id: Load(ids: ids, tries: tries)) {
            guard !ids.isEmpty else { return }
            do {
                messages = try await session.client.pinnedMessages(in: channelID)
                failure = nil
            } catch {
                if !Task.isCancelled { failure = error.userText }
            }
        }
    }

    @ViewBuilder private var content: some View {
        let rows = Session.pinnedRows(messages ?? [], ids: ids)
        if !rows.isEmpty {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(rows) { PinnedRow(session: session, message: $0) }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            // As tall as its rows, and no taller than this.
            .frame(height: min(max(height, 60), Self.maxHeight))
        } else if !ids.isEmpty, let failure {
            VStack(spacing: 8) {
                Text(failure).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again") {
                    self.failure = nil
                    tries += 1
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
        } else if !ids.isEmpty, messages == nil {
            ProgressView().controlSize(.small).frame(height: 32).accessibilityLabel("Loading")
        } else {
            Text("No pinned messages").foregroundStyle(.secondary).frame(height: 32)
        }
    }
}

private struct PinnedRow: View {
    let session: Session
    let message: Message
    @ViewState private var isHovered = false

    private var canUnpin: Bool { session.messageRules(in: message.channelID).canPin }

    var body: some View {
        let name = session.name(of: message.authorID)
        let time = session.shortTime(message.createdAt)
        Button {
            session.openForm = nil
            session.scroll(to: message.id, in: message.channelID)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                AvatarView(
                    user: session.users[message.authorID], name: name, size: 30, load: session.client.data(at:))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: name).fontWeight(.medium).lineLimit(1)
                        Spacer(minLength: 0)
                        // The unpin button takes its place under the pointer.
                        Text(time).font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                            .opacity(isHovered && canUnpin ? 0 : 1)
                    }
                    Text(verbatim: previewText(message)).foregroundStyle(.secondary).lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(isHovered ? Theme.hover : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(time). \(previewText(message))")
        .accessibilityAddTraits(.isButton)
        .accessibilityActions { if canUnpin { Button("Unpin") { session.setPinned(false, message) } } }
        .overlay(alignment: .topTrailing) {
            if isHovered, canUnpin {
                Button {
                    session.setPinned(false, message)
                } label: {
                    Image(systemName: "pin.slash")
                }
                .buttonStyle(.borderless)
                .help("Unpin")
                .accessibilityLabel("Unpin")
                .padding(.horizontal, 14).padding(.vertical, 6)
            }
        }
        .contextMenu { if canUnpin { Button("Unpin", systemImage: "pin.slash") { session.setPinned(false, message) } } }
        .onHover { isHovered = $0 }
    }
}
