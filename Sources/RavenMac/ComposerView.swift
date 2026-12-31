import RavenKit
import SwiftUI

struct ComposerView: View {
    let session: Session
    let channelID: String

    var body: some View {
        Group {
            if let channel = session.channelToJoin {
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
        VStack(alignment: .leading, spacing: 0) {
            if let message = session.drafts[channelID]?.replyTo { replyBanner(message) }
            HStack(alignment: .bottom, spacing: 8) {
                ChatTextView(text: text, placeholder: placeholder, focus: session.composerFocus, onCommand: handle)
                    .id(channelID)
                    .padding(.vertical, 4)
                Button(action: session.send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 22))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(
                            session.canSend ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary),
                            session.canSend ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary)
                        )
                }
                .buttonStyle(PressableStyle())
                .disabled(!session.canSend)
                .help("Send (Return)")
                .accessibilityLabel("Send")
            }
            .padding(.leading, 12)
            .padding([.vertical, .trailing], 6)
        }
        .background(.background, in: shape)
        .overlay { shape.strokeBorder(.separator) }
        .clipShape(shape)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }

    private var text: Binding<String> {
        Binding { session.drafts[channelID]?.text ?? "" } set: { session.drafts[channelID, default: .init()].text = $0 }
    }

    private var placeholder: String {
        if session.thread != nil { return "Reply in thread" }
        guard let channel = session.selectedChannel else { return "Message" }
        return "Message \(channel.isDirectMessage ? "" : "#")\(session.title(of: channel))"
    }

    private func handle(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline):
            session.send()
        case #selector(NSResponder.cancelOperation):
            session.drafts[channelID]?.replyTo = nil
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
            Button { session.drafts[channelID]?.replyTo = nil } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).padding(4)
            }
            .buttonStyle(PressableStyle())
            .help("Cancel reply (Esc)")
            .accessibilityLabel("Cancel reply")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 12)
        .padding(.trailing, 7)
        .padding(.vertical, 8)
        .background { Rectangle().fill(.quinary) }
    }

    private func joinBar(_ channel: Channel) -> some View {
        HStack {
            Text("You are not a member of #\(channel.name).").foregroundStyle(.secondary)
            Spacer()
            Button("Open in Browser to Join") { session.openInBrowser() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quinary, in: shape)
    }
}

/// A small push under the pointer, so a click feels heard.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
