import RavenKit
import SwiftUI

/// A message as the transcript shows it. Local sends appear before the server confirms them.
struct TranscriptItem: Identifiable, Hashable {
    enum SendState: Hashable { case sent, sending, failed(String) }
    var message: Message
    var state: SendState = .sent
    /// Stays the same when a local send becomes a server message, so the row does not flicker.
    var id: String
}

struct TranscriptActions {
    var loadOlder: () -> Void
    /// The newest message that has been on screen while the window was active.
    var didSee: (Message) -> Void
    var retry: (TranscriptItem) -> Void
    var discard: (TranscriptItem) -> Void
    var reply: (Message) -> Void
    var react: (Message, String) -> Void
    var openThread: (Message) -> Void
    var openChannel: (String) -> Void
    var openInBrowser: (Message) -> Void
    /// Authenticated download of a site file or image.
    var loadData: (String) async throws -> Data
}

/// Scrolling history of one channel. Opens at the bottom, or at the unread divider.
struct TranscriptView: View {
    /// A change means another channel: scroll state resets.
    let channelID: String
    /// Oldest first.
    let items: [TranscriptItem]
    let users: [String: User]
    let channelNames: [String: String]
    let currentUserID: String
    let timeZone: TimeZone
    let hasOlder: Bool
    let isLoadingOlder: Bool
    /// Show a "New" divider above this item.
    let firstUnreadID: String?
    let actions: TranscriptActions

    @ViewState private var model = TranscriptModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TranscriptTable(view: self, model: model)
            .overlay(alignment: .top) {
                if isLoadingOlder {
                    ProgressView().controlSize(.small).padding(6)
                        .background(.regularMaterial, in: .circle).padding(.top, 8)
                        .accessibilityLabel("Loading older messages")
                }
            }
            .overlay(alignment: .bottom) {
                if model.newCount > 0 {
                    newMessagesButton
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                }
            }
            .animation(.easeOut(duration: 0.16), value: model.newCount > 0)
            .sheet(item: $model.preview) { ImagePreview(item: $0, loadData: actions.loadData) }
    }

    private var newMessagesButton: some View {
        Button { model.jumpToNewest() } label: {
            Label(model.newCount == 1 ? "1 new message" : "\(model.newCount) new messages", systemImage: "arrow.down")
                .font(.callout.weight(.medium)).monospacedDigit()
                .padding(.horizontal, 12).padding(.vertical, 6)
                .foregroundStyle(.white)
                .background(Color.accentColor, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(PressButtonStyle())
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .padding(.bottom, 12)
        .accessibilityHint("Jumps to the newest message")
    }
}

/// What the rows read, and what they do. Rows live in their own hosting views, so it reaches them as an object.
@Observable
final class TranscriptModel {
    struct Preview: Identifiable {
        var path: String
        var name: String
        var id: String { path }
    }

    var users: [String: User] = [:]
    var channelNames: [String: String] = [:]
    var currentUserID = ""
    @ObservationIgnored var actions: TranscriptActions?

    var hoveredID: String?
    /// Code blocks and spoilers the reader opened. Kept here because rows are rebuilt while scrolling.
    var opened: Set<String> = []
    var newCount = 0
    var preview: Preview?
    @ObservationIgnored var jumpToNewest: () -> Void = {}

    func name(of userID: String) -> String? { users[userID]?.fullName }
}

struct PressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
