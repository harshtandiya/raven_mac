import RavenKit

/// A pin or unpin of a message that is on its way.
struct PendingPin {
    var channelID: String
    var isPinned: Bool
}

/// Pinned messages of a channel. Favourite channels, `Session.pinnedIDs`, are something else.
extension Session {
    private static func pinning(_ ids: [String], _ messageID: String, _ isPinned: Bool, at index: Int? = nil) -> [String] {
        var ids = ids
        if !isPinned {
            ids.removeAll { $0 == messageID }
        } else if !ids.contains(messageID) {
            ids.insert(messageID, at: min(index ?? ids.count, ids.count))
        }
        return ids
    }

    /// A list from the site may not know yet of what is on its way.
    func applyPendingPins(to list: inout [String: Channel]) {
        for (messageID, pin) in pendingPins {
            guard let ids = list[pin.channelID]?.pinnedMessageIDs else { continue }
            list[pin.channelID]?.pinnedMessageIDs = Self.pinning(ids, messageID, pin.isPinned)
        }
    }

    /// At once here. The server only toggles, so one request at a time for a message, and the channel list tells after.
    func setPinned(_ isPinned: Bool, _ message: Message) {
        let id = message.channelID
        guard pendingPins[message.id] == nil, let before = channels[id]?.pinnedMessageIDs,
              before.contains(message.id) != isPinned
        else { return }
        let index = before.firstIndex(of: message.id)
        pendingPins[message.id] = PendingPin(channelID: id, isPinned: isPinned)
        channels[id]?.pinnedMessageIDs = Self.pinning(before, message.id, isPinned)
        Task {
            do {
                try await client.togglePin(message.id, in: id)
                pendingPins[message.id] = nil
                pinRevision += 1
            } catch {
                pendingPins[message.id] = nil
                guard !isStopped else { return }
                if let now = channels[id]?.pinnedMessageIDs {
                    channels[id]?.pinnedMessageIDs = Self.pinning(now, message.id, !isPinned, at: index)
                }
                show(notice: "Couldn't \(isPinned ? "pin" : "unpin") the message. \(error.userText)")
            }
            if !isStopped { await refreshChannels() }
        }
    }

    /// The rows of the pinned list: the latest pin first. What the answer lacks, such as a deleted one, is left out.
    static func pinnedRows(_ messages: [Message], ids: [String]) -> [Message] {
        let byID = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        return ids.reversed().compactMap { byID[$0] }
    }

    /// From a menu: the popover hangs on the header's button, so the channel has to be on screen.
    func showPinned(in id: String) {
        if selectedID != id { open(id) }
        // Later: the header may only now be coming.
        Task { openForm = .pinned }
    }
}
