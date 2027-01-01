import RavenKit
import SwiftUI

struct ComposerView: View {
    let session: Session
    let channelID: String

    var body: some View {
        Group {
            if session.mustJoin(channelID) {
                joinBar
            } else {
                input
            }
        }
        .padding(10)
        .overlay { RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.border) }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private var input: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = session.drafts[channelID]?.replyTo {
                replyBanner(message)
                Divider()
            }
            ChatTextView(
                text: text, placeholder: placeholder,
                focus: session.composerFocus.id == channelID ? session.composerFocus.count : nil,
                channelID: channelID, onFocus: { session.lastComposerID = channelID },
                isActive: { session.activeComposerID == channelID }, onCommand: handle
            )
            .id(channelID)
            .frame(minHeight: 22, alignment: .top)
            HStack(spacing: 12) {
                Button("Emoji & Symbols", systemImage: "face.smiling", action: pickEmoji)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Emoji & Symbols")
                Spacer(minLength: 0)
                Button {
                    session.send(in: channelID)
                } label: {
                    Label("Send", systemImage: "arrow.up")
                        .foregroundStyle(session.canSend(in: channelID) ? AnyShapeStyle(Theme.buttonInk) : AnyShapeStyle(.secondary))
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.button)
                .disabled(!session.canSend(in: channelID))
                .help("Send (Return)")
            }
        }
    }

    /// The system's palette types into the view that has the focus.
    private func pickEmoji() {
        session.focusComposer(channelID)
        Task { NSApp.orderFrontCharacterPalette(nil) }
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
            } else if session.thread?.id == channelID, session.selectedID != nil {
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
                Text(previewText(message))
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

    private var joinBar: some View {
        HStack {
            Text(session.channels[channelID].map { "You are not a member of #\($0.name)." } ?? "You are not in this thread.")
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
            Button("Join") { session.join(channelID) }
                .buttonStyle(.borderedProminent)
        }
    }
}
