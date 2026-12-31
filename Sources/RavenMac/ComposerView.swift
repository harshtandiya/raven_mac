import RavenKit
import SwiftUI

struct ComposerView: View {
    let session: Session
    let channelID: String

    var body: some View {
        Group {
            if let channel = session.channelToJoin(for: channelID) {
                joinBar(channel)
            } else {
                input
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    private var input: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if let message = session.drafts[channelID]?.replyTo {
                    replyBanner(message)
                    Divider()
                }
                HStack(alignment: .bottom, spacing: 8) {
                    ChatTextView(
                        text: text, placeholder: placeholder,
                        focus: session.composerFocus.id == channelID ? session.composerFocus.count : nil,
                        channelID: channelID, onFocus: { session.lastComposerID = channelID },
                        isActive: { session.activeComposerID == channelID }, onCommand: handle
                    )
                        .id(channelID)
                        .padding(.vertical, 4)
                    Button("Send", systemImage: "arrow.up", action: { session.send(in: channelID) })
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.circle)
                        .disabled(!session.canSend(in: channelID))
                        .help("Send (Return)")
                }
            }
            .padding(4)
        }
    }

    private var text: Binding<String> {
        Binding { session.drafts[channelID]?.text ?? "" } set: { session.drafts[channelID, default: .init()].text = $0 }
    }

    private var placeholder: String {
        if session.thread?.id == channelID { return "Reply in thread" }
        guard let channel = session.channels[channelID] else { return "Message" }
        return "Message \(channel.isDirectMessage ? "" : "#")\(session.title(of: channel))"
    }

    private func handle(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline):
            session.send(in: channelID)
        // The input method gets Esc first while text is being composed.
        case #selector(NSResponder.cancelOperation):
            if session.drafts[channelID]?.replyTo != nil {
                session.drafts[channelID]?.replyTo = nil
            } else if session.thread?.id == channelID {
                session.closeThread()
            }
        default:
            return false
        }
        return true
    }

    private func replyBanner(_ message: Message) -> some View {
        HStack(spacing: 8) {
            Capsule().fill(.tint).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text("Replying to \(session.name(of: message.authorID))").font(.callout.weight(.medium))
                Text(message.plainText.isEmpty ? "Attachment" : message.plainText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Cancel reply", systemImage: "xmark.circle.fill") { session.drafts[channelID]?.replyTo = nil }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Cancel reply (Esc)")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func joinBar(_ channel: Channel) -> some View {
        GroupBox {
            HStack {
                Text("You are not a member of #\(channel.name).").foregroundStyle(.secondary)
                Spacer()
                Button("Open in Browser to Join") { session.openInBrowser() }
            }
            .padding(4)
        }
    }
}
