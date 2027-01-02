import RavenKit
import SwiftUI

/// A message as the transcript shows it. Local sends appear before the server confirms them.
struct TranscriptItem: Identifiable, Hashable {
    enum SendState: Hashable { case sent, sending, failed(String) }
    var message: Message
    var state: SendState = .sent
    /// Stays the same when a local send becomes a server message, so the row does not flicker.
    var id: String

    /// A thread starts from a sent message that has none yet.
    func allowsThread(_ canCreateThread: Bool) -> Bool {
        canCreateThread && state == .sent && !message.isThread && message.kind != .system
    }
}

struct TranscriptActions {
    var loadOlder: () -> Void
    var loadNewer: () -> Void = {}
    var jumpToLatest: () -> Void = {}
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
    var replyInThread: (Message) -> Void
    /// A row with a thread came on screen: load its summary once.
    var threadAppeared: (String) -> Void
    var edit: (Message) -> Void = { _ in }
    var delete: (Message) -> Void = { _ in }
    var openQuote: (Message.Quote, String) -> Void = { _, _ in }
    /// A poll row came on screen: load its live data once.
    var pollAppeared: (String) -> Void = { _ in }
    var votePoll: (Message, [String]) -> Void = { _, _ in }
    var retryPoll: (Message) -> Void = { _ in }
    var dismissPollNotice: (Message) -> Void = { _ in }
    var retractVote: (Message) -> Void = { _ in }
    var closePoll: (Message) -> Void = { _ in }
    var canRetractVote: (Message) -> Bool = { _ in false }
    var canClosePoll: (Message) -> Bool = { _ in false }
    /// Safe loader for link preview images (foreign HTTPS only, no cookies/token/referrer).
    var loadPreviewImage: ((String) async throws -> Data)? = nil
    /// Sender-only toggle to hide or show a message's link preview for everyone.
    var setLinkPreviewHidden: ((Bool, Message) -> Void)? = nil
    var perform: (MessageCommand, Message) -> Void = { _, _ in }
    /// A preset of "Remind Me".
    var remind: (Message, ReminderPreset) -> Void = { _, _ in }
    var readers: (Message) async throws -> [String] = { _ in throw CancellationError() }
    /// Sent files on disk, for Quick Look, drag out and the menu.
    var files: AttachmentStore? = nil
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
    var hasNewer = false
    var isLoadingNewer = false
    /// Show a "New" divider above this item.
    let firstUnreadID: String?
    /// By the id of the first message.
    var threads: [String: ThreadSummary]
    var polls: [String: PollState] = [:]
    var pollNotices: [String: String] = [:]
    var busyPollIDs: Set<String> = []
    var canVoteOnPolls = false
    var onlineIDs: Set<String>
    var canCreateThread: Bool
    var canModifyMessages: Bool = false
    /// Nil leaves out what `MessageCommand` lists.
    var rules: MessageRules?
    /// The message currently open in the composer for editing.
    var editingMessageID: String? = nil
    /// Its thread line is shown as active.
    var openThreadID: String?
    /// A new count scrolls to the message and marks it briefly.
    var reveal: (id: String, count: Int)?
    /// A new count forces the transcript to jump all the way to the newest message.
    var jumpToLatestCount: Int = 0
    var linkPreviews: [String: LinkPreview?] = [:]
    var siteURL: URL? = nil
    let actions: TranscriptActions

    @ViewState private var model = TranscriptModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        TranscriptTable(view: self, model: model)
            // Not into the safe area: the header above reaches as far as the title bar.
            .background(Theme.card, ignoresSafeAreaEdges: [])
            .overlay(alignment: .top) {
                if isLoadingOlder {
                    ProgressView().controlSize(.small).padding(6)
                        .background(.regularMaterial, in: .circle).padding(.top, 8)
                        .accessibilityLabel("Loading older messages")
                }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    if isLoadingNewer {
                        ProgressView().controlSize(.small).padding(6)
                            .background(.regularMaterial, in: .circle)
                            .accessibilityLabel("Loading newer messages")
                    }
                    if showsJump {
                        jumpButton
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                    }
                }
            }
            .animation(.swift(0.16), value: showsJump)
    }

    private var showsJump: Bool { model.newCount > 0 || model.isFarFromNewest || hasNewer }

    /// Quiet when the reader is only far up, prominent with a count when messages came in.
    @ViewBuilder private var jumpButton: some View {
        let count = model.newCount
        let button = Button {
            if hasNewer { actions.jumpToLatest() } else { model.jumpToNewest() }
        } label: {
            Label(
                count == 0 ? "Jump to latest" : count == 1 ? "1 new message" : "\(count) new messages",
                systemImage: "arrow.down"
            )
            .monospacedDigit()
            // An inactive window draws the prominent button pale, where the light ink would not show.
            .foregroundStyle(count > 0 && appearsActive ? Theme.buttonInk : Color.primary)
        }
        Group {
            if count > 0 {
                button.buttonStyle(.glassProminent).tint(Theme.button)
            } else {
                // Enough of the card in the glass that the text reads over a picture. `Glass.tint` does nothing here.
                button.buttonStyle(.glass(.regular)).tint(Theme.card.opacity(0.65))
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        // An inactive window takes the tint out of the glass, and dark mode's white text fades on a bright picture.
        .background(Theme.card.opacity(appearsActive ? 0 : 0.65), in: .capsule)
        .padding(.bottom, 12)
        .accessibilityHint("Jumps to the newest message")
    }
}

/// What the rows read, and what they do. Rows live in their own hosting views, so it reaches them as an object.
@Observable
final class TranscriptModel {
    var users: [String: User] = [:]
    var channelNames: [String: String] = [:]
    var currentUserID = ""
    var timeZone: TimeZone = .gmt
    var threads: [String: ThreadSummary] = [:]
    var polls: [String: PollState] = [:]
    var pollNotices: [String: String] = [:]
    var busyPollIDs: Set<String> = []
    var canVoteOnPolls = false
    var onlineIDs: Set<String> = []
    var canCreateThread = false
    var canModifyMessages = false
    var rules: MessageRules?
    var editingMessageID: String?
    var openThreadID: String?
    var linkPreviews: [String: LinkPreview?] = [:]
    var siteURL: URL? = nil
    /// The row a reveal marks, until the mark fades.
    var flashedID: String?
    @ObservationIgnored var actions: TranscriptActions?
    /// The controller's. The chips tell it when they change or go.
    @ObservationIgnored weak var card: ReactionCardPresenter?

    var hoveredID: String?
    /// The clickable parts of that row under the pointer. A button in a card makes two.
    var hoveredParts: Set<String> = []
    /// Chips that just came or changed their count on a row on screen. Only these move.
    @ObservationIgnored var movingChips: Set<String> = []
    /// The message a key asked to react to: its chips change at once.
    @ObservationIgnored var keyedReaction: String?
    /// Code blocks and spoilers the reader opened. Kept here because rows are rebuilt while scrolling.
    var opened: Set<String> = []
    var newCount = 0
    /// More than one and a half screens above the newest message.
    var isFarFromNewest = false
    /// The conversation as shown, for the files that go together in Quick Look.
    @ObservationIgnored var items: [TranscriptItem] = []
    @ObservationIgnored var jumpToNewest: () -> Void = {}
    /// When a link in a message was last followed, by the clock of events.
    @ObservationIgnored var linkOpenedAt = -TimeInterval.infinity
    /// The button's frame is in the hover toolbar.
    @ObservationIgnored var pickReaction: (Message, CGRect) -> Void = { _, _ in }
    @ObservationIgnored var showReaders: (Message) -> Void = { _ in }

    static func chip(_ messageID: String, _ key: String) -> String { "\(messageID)\n\(key)" }
    /// With the message's id, so a reused row cannot carry a hover to another message.
    static func part(_ messageID: String, _ name: String) -> String { "\(messageID)\n\(name)" }

    func react(_ message: Message, _ emoji: String, event: NSEvent.EventType? = NSApp.currentEvent?.type) {
        keyedReaction = event == .keyDown || event == .keyUp ? message.id : nil
        actions?.react(message, emoji)
    }

    func name(of userID: String) -> String? { users[userID]?.fullName }

    /// For avatars, which can ask after the transcript is gone.
    func load(_ path: String) async throws -> Data {
        guard let load = actions?.loadData else { throw CancellationError() }
        return try await load(path)
    }

    func preview(for message: Message) -> (raw: String, data: LinkPreview)? {
        guard let raw = message.previewLink(siteURL: siteURL),
              let entry = linkPreviews[raw], let data = entry, data.isDisplayable
        else { return nil }
        return (raw, data)
    }
}
