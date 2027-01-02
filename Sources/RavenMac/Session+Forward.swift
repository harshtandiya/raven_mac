import Observation
import RavenKit

/// The sheet that forwards one message: what was typed and chosen, and how the sending goes.
@Observable
final class ForwardForm: Identifiable {
    let message: Message
    var query = ""
    /// In the order they were chosen.
    var chosen: [Channel] = []
    private(set) var isSending = false
    /// What the server said when it refused.
    var failure: String?

    init(_ message: Message) { self.message = message }

    var canForward: Bool { !chosen.isEmpty && !isSending }

    func toggle(_ destination: Channel) {
        if let index = chosen.firstIndex(where: { $0.id == destination.id }) {
            chosen.remove(at: index)
        } else {
            chosen.append(destination)
        }
    }

    /// Never again by itself: the server is not atomic, and a second try would send twice to some.
    func forward(in session: Session) async {
        guard canForward else { return }
        isSending = true
        failure = nil
        do {
            try await session.client.forward(message.id, to: chosen.map(Session.receiver))
            guard !session.isStopped, session.forwardForm === self else { return }
            session.forwardForm = nil
        } catch {
            isSending = false
            failure = error.userText + (chosen.count > 1 ? " Some of them may already have it." : "")
            // The window closed the sheet meanwhile.
            if !session.isStopped, session.forwardForm !== self { session.show(notice: "Couldn't forward the message. \(error.userText)") }
        }
    }
}

extension Session {
    /// A person without a direct message yet stands as a channel nobody is a member of, so that the search field's
    /// ranking and icons work for all alike. No channel id starts with "@".
    private static func placeholder(_ user: User) -> Channel {
        Channel(id: "@\(user.id)", name: user.fullName, isDirectMessage: true, peerID: user.id, isMember: false)
    }

    static func receiver(_ destination: Channel) -> ForwardReceiver {
        if destination.isDirectMessage, !destination.isMember, let peerID = destination.peerID { return .user(peerID) }
        return .channel(destination.id)
    }

    /// Where a message can go. Without a query the recent conversations come first, then the rest by name.
    func forwardDestinations(_ query: String) -> [Channel] {
        let open = channels.values.filter { $0.isMember || $0.kind == .open }
        let reached = Set(open.filter(\.isDirectMessage).compactMap(\.peerID))
        let all = open + users.values.filter { $0.isEnabled && !reached.contains($0.id) }.map(Self.placeholder)
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty { return ChatLogic.rank(query, all, unread: unread, name: title(of:)) }
        return all.map { (channel: $0, name: title(of: $0).localizedLowercase) }.sorted { a, b in
            let (aAt, bAt) = (a.channel.lastMessageAt ?? "", b.channel.lastMessageAt ?? "")
            return aAt != bAt ? aAt > bAt : (a.name, a.channel.id) < (b.name, b.channel.id)
        }.map(\.channel)
    }
}
