import Foundation
import RavenKit

/// Sending, retrying and matching the server's echo.
extension Session {
    func canSend(in id: String) -> Bool {
        guard windows[id]?.isLoaded == true, !mustJoin(id), edits[id] == nil, !laterState.busyConversations.contains(id), let draft = drafts[id] else { return false }
        return !draft.isEmpty && !draft.files.contains(where: \.isFailed)
    }

    func send(in id: String, silently: Bool = false) {
        guard canSend(in: id), let draft = drafts[id], let window = windows[id] else { return }
        stopTyping()
        if !draft.files.isEmpty {
            sendBatch(draft: draft, in: id, window: window, silently: silently)
            registerShare(of: draft.gif)
            return
        }
        let (text, mentions) = Mention.trimming(draft.text, mentions: draft.mentions)
        let message = Message(
            id: "local \(UUID().uuidString)", channelID: id, authorID: me.id,
            html: Self.messageHTML(text, mentions: mentions, gif: draft.gif),
            plainText: Self.plainText(text, gif: draft.gif), createdAt: ServerTime.string(from: .now, in: site.timeZone),
            quote: draft.replyTo.map { .init(messageID: $0.id, authorID: $0.authorID, preview: $0.plainText) }
        )
        let item = TranscriptItem(message: message, state: .sending, id: message.id)
        // Far back, the newest message here is old, and the same words of mine from since then would pass for this send.
        // ponytail: a floor by this Mac's clock; more than 10 min fast, and a lost answer from there sends twice.
        let floor = window.hasNewer ? ServerTime.string(from: .now - 600, in: site.timeZone) : ""
        outbox[id, default: []].append(PendingSend(item: item, sentAfter: max(window.newestAt, floor), isSilent: silently))
        drafts[id] = nil
        sendNext(in: id)
        registerShare(of: draft.gif)
    }

    func retry(_ item: TranscriptItem) {
        let id = item.message.channelID
        if let batchID = outbox[id]?.first(where: { $0.item.id == item.id })?.batchID {
            retryBatch(batchID, in: id)
            return
        }
        setState(.sending, of: item.id, in: id)
        sendNext(in: id)
    }

    func discard(_ item: TranscriptItem) {
        let id = item.message.channelID
        if let batchID = outbox[id]?.first(where: { $0.item.id == item.id })?.batchID {
            discardBatch(batchID, in: id)
            return
        }
        outbox[id]?.removeAll { $0.item.id == item.id }
    }

    var unsentCount: Int { outbox.values.reduce(0) { $0 + $1.count } }

    private func setState(_ state: TranscriptItem.SendState, of itemID: String, in id: String) {
        guard let index = outbox[id]?.firstIndex(where: { $0.item.id == itemID }) else { return }
        outbox[id]?[index].item.state = state
    }

    /// Sends the waiting messages of a channel one at a time, so they arrive in the order they were typed.
    func sendNext(in id: String) {
        keptUnread.remove(id)
        // Every send and retry of my own takes a reader who is far back to the present.
        if windows[id]?.hasNewer == true { load(id) }
        guard !sendingIDs.contains(id) else { return }
        sendingIDs.insert(id)
        Task {
            let isNewThread = unmadeThreads[id] != nil
            while !isStopped, let index = outbox[id]?.firstIndex(where: { $0.item.state == .sending }), let pending = outbox[id]?[index] {
                if let batchID = pending.batchID {
                    await attemptBatch(batchID, in: id)
                } else {
                    await attempt(pending, in: id)
                }
                for echo in heldEchoes.removeValue(forKey: id) ?? [] {
                    windows[id]?.apply(.messageCreated(echo))
                    settleSends(in: id, with: [echo])
                }
            }
            sendingIDs.remove(id)
            // The server's "added" line, and whatever came before the subscription.
            if isNewThread, !isStopped, unmadeThreads[id] == nil { load(id) }
        }
    }

    private func attempt(_ pending: PendingSend, in id: String) async {
        let message = pending.item.message
        do {
            try await makeThread(id)
            if let index = outbox[id]?.firstIndex(where: { $0.item.id == pending.item.id }) { outbox[id]?[index].wasAttempted = true }
            if pending.wasAttempted {
                // The first try may have reached the server although its answer did not reach us.
                let page = try await latestPages(in: id, limit: 50) { ($0.first?.createdAt ?? "") <= pending.sentAfter }
                settleSends(in: id, with: page.messages)
                guard outbox[id]?.contains(where: { $0.item.id == pending.item.id }) == true else { return }
            }
            let sent = try await client.send(html: message.html, to: id, replyingTo: message.quote?.messageID, silently: pending.isSilent)
            confirm(pending.item.id, as: sent, in: id)
        } catch {
            if !failUnmade(id, error.userText) { setState(.failed(error.userText), of: pending.item.id, in: id) }
        }
    }

    /// Turns a local send into its server message. The row keeps its id, so it does not flicker.
    func confirm(_ itemID: String, as message: Message, in id: String) {
        claimedIDs.insert(message.id)
        let isPending = outbox[id]?.contains { $0.item.id == itemID } == true
        outbox[id]?.removeAll { $0.item.id == itemID }
        if isPending {
            windows[id]?.confirm(message, rowID: itemID)
        } else {
            windows[id]?.apply(.messageCreated(message))
        }
    }

    func settleSends(in id: String, with messages: [Message]) {
        for message in messages {
            if recordBatchEcho(message, in: id) { continue }
        }
        for pending in outbox[id] ?? [] where pending.batchID == nil {
            if let message = pending.match(in: messages, claimed: claimedIDs) {
                confirm(pending.item.id, as: message, in: id)
            }
        }
    }
}
