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

    var body: some View { Text("Transcript") }
}
