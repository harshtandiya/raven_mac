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
                if showsJump {
                    jumpButton
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                }
            }
            .animation(.easeOut(duration: 0.16), value: showsJump)
            .sheet(item: $model.preview) { ImagePreview(item: $0, loadData: actions.loadData) }
    }

    private var showsJump: Bool { model.newCount > 0 || model.isFarFromNewest }

    /// Quiet when the reader is only far up, prominent with a count when messages came in.
    @ViewBuilder private var jumpButton: some View {
        let count = model.newCount
        let button = Button { model.jumpToNewest() } label: {
            Label(
                count == 0 ? "Jump to latest" : count == 1 ? "1 new message" : "\(count) new messages",
                systemImage: "arrow.down"
            )
            .monospacedDigit()
        }
        Group {
            if count > 0 { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        // An inactive window draws the button see-through, over the messages.
        .background(.background, in: .capsule)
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
    /// More than one and a half screens above the newest message.
    var isFarFromNewest = false
    var preview: Preview?
    @ObservationIgnored var jumpToNewest: () -> Void = {}

    func name(of userID: String) -> String? { users[userID]?.fullName }
}
