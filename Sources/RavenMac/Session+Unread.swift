import Foundation
import RavenKit

/// Channels, their unread counts and mentions, and reading.
extension Session {
    func setChannels(_ list: [Channel]) {
        var next = Dictionary(list.map { fetched in
            var channel = fetched
            // Live activity can be newer than the answer.
            if let old = channels[channel.id], (old.lastMessageAt ?? "") > (channel.lastMessageAt ?? "") {
                channel.lastMessageAt = old.lastMessageAt
                channel.lastMessagePreview = old.lastMessagePreview
                channel.lastMessageSenderID = old.lastMessageSenderID
            }
            return (channel.id, channel)
        }, uniquingKeysWith: { $1 })
        applyPendingPins(to: &next)
        let gone = Set(channels.keys).subtracting(next.keys)
        // Before the windows go: they are one way to know where the open thread hangs.
        let threadParent = thread.flatMap { parentID(ofThread: $0.id) }
        channels = next
        // A channel I lost takes its open thread and its rows with it.
        if let thread, let threadParent, gone.contains(threadParent) {
            self.thread = nil
            reveal = nil
            evict(thread.id)
        }
        if let selectedID, gone.contains(selectedID) {
            self.selectedID = nil
            thread = nil
        }
        gone.forEach(evict)
        followDetails()
        if !gone.isEmpty { threadList.items.removeAll { gone.contains($0.root.channelID) } }
    }

    func refetchChannels(after delay: Duration) {
        later("channels", after: delay) { Task { await self.refreshChannels() } }
    }

    func refreshChannels() async {
        while true {
            let revision = muteRevision + pinRevision
            guard let list = try? await client.channels(), !isStopped else { return }
            // A list asked for before my mute or pin was confirmed may not know it, so ask again.
            if revision == muteRevision + pinRevision { return setChannels(list) }
        }
    }

    func refetchUnread(after delay: Duration = .milliseconds(500)) {
        later("unread", after: delay) { Task { await self.refreshUnread() } }
    }

    private func refreshUnread() async {
        let revision = unreadRevision
        let known = mentions
        async let missed = try? client.unreadMentions()
        guard let counts = try? await client.unreadCounts(), !isStopped else { return }
        let mentioned = await missed
        guard !isStopped else { return }
        guard revision == unreadRevision else { return refetchUnread() }
        // The server is behind for channels whose read position is still on its way.
        let unsent = Set(unsentReads.keys).union(unsentMarks.keys)
        var merged = counts.filter { !unsent.contains($0.key) && $0.value > 0 }
        for id in unsent { merged[id] = unread[id] }
        for id in unread.keys where merged[id] == nil {
            mentions[id] = nil
            notifier.clear(channelID: id)
        }
        unread = merged
        guard let mentioned else { return }
        // Deleted or read elsewhere while we could not hear it. A full list (100) may have left some out.
        if mentioned.values.reduce(0, { $0 + $1.count }) < 100 {
            for (id, messageIDs) in known { messageIDs.filter { mentioned[id]?[$0] == nil }.forEach(forgetMention) }
        }
        addMentions(mentioned)
    }

    /// Mentions from before the connection. The server often leaves them unread after their channel was read,
    /// so only those past the user's read position count. Threads have no unread count and are left out.
    func addMentions(_ found: [String: [String: String]]) {
        for (id, candidates) in found where unread[id] != nil && unsentReads[id] == nil && channels[id]?.isDirectMessage == false {
            let new = candidates.filter { mentions[id]?.contains($0.key) != true && !unsentMentionReads.contains($0.key) }
            guard !new.isEmpty else { continue }
            Task {
                guard let page = try? await client.messages(in: id, limit: 1),
                      // Not read while we asked.
                      !isStopped, unread[id] != nil, unsentReads[id] == nil else { return }
                let read = max(page.lastVisit ?? "", readUpTo[id] ?? "")
                let unreadIDs = new.filter { $0.value > read }.keys
                if !unreadIDs.isEmpty { mentions[id, default: []].formUnion(unreadIDs) }
            }
        }
    }

    func markMentionsRead(_ messageIDs: Set<String>) {
        unsentMentionReads.formUnion(messageIDs)
        sendMentionReads()
    }

    /// One request at a time: two at once collide in the server's mention table.
    private func sendMentionReads() {
        guard !isSendingMentionReads, !unsentMentionReads.isEmpty else { return }
        isSendingMentionReads = true
        Task {
            defer { isSendingMentionReads = false }
            while !unsentMentionReads.isEmpty {
                let messageIDs = unsentMentionReads
                // After an error they stay and go out with the next flush.
                guard (try? await client.markMentionsRead(messageIDs)) != nil else { return }
                unsentMentionReads.subtract(messageIDs)
            }
        }
    }

    /// I left: nothing there is unread, and an answer already on its way does not know that.
    func forgetUnread(_ id: String) {
        unreadRevision += 1
        unread[id] = nil
        unreadThreads[id] = nil
        mentions[id] = nil
        notifier.clear(channelID: id)
    }

    func setUnread(_ count: Int, for channelID: String) {
        guard count != unread[channelID] ?? 0 else { return }
        unreadRevision += 1
        unread[channelID] = count > 0 ? count : nil
    }

    /// In front of the user, who may still be scrolled up in the history.
    func isInFront(_ channelID: String) -> Bool { isWindowActive && visibleIDs.contains(channelID) }
    /// Nothing is read there, but the user looks at it and needs no banner.
    private func isQuietInFront(_ channelID: String) -> Bool { keptUnread.contains(channelID) && isInFront(channelID) }

    func receive(_ activity: ChannelActivity) {
        let id = activity.channelID
        if activity.kind == .newMessage, let at = activity.at { catchUp(id, to: at) }
        guard !activity.isThread else { return }
        guard var channel = channels[id] else {
            // My own read on another device. For a thread the server does not say that it is one.
            if activity.kind == .other {
                refetchUnreadThreads()
                if unreadThreads[id] != nil || threadSummaries[id] != nil { return }
            }
            // This event also comes for private channels of other people, so ask only once per channel.
            // DMs go to their two people only. A new one must not lose its first message.
            guard unknownIDs.insert(id).inserted || activity.isDirectMessage else { return }
            Task {
                await refreshChannels()
                if channels[id] != nil { receive(activity) }
                refetchUnread()
            }
            return
        }
        switch activity.kind {
        case .newMessage:
            let isNewest = (activity.at ?? "~") > (channel.lastMessageAt ?? "")
            if isNewest { channel.lastMessageAt = activity.at ?? channel.lastMessageAt }
            if isNewest, let preview = activity.preview {
                channel.lastMessagePreview = preview
                channel.lastMessageSenderID = activity.senderID
            }
        case .edited:
            if let preview = activity.preview { channel.lastMessagePreview = preview }
        case .deleted:
            channel.lastMessageAt = activity.at ?? channel.lastMessageAt
            channel.lastMessagePreview = activity.preview
            channel.lastMessageSenderID = nil
        case .other:
            break
        }
        if channels[id] != channel { channels[id] = channel }

        if activity.kind != .newMessage { return refetchUnread() }
        if isInFront(id) {
            later("see \(id) \(activity.at ?? "")", after: Self.timeToSee) { self.countUnseen(activity, wasInFront: true) }
        } else {
            countUnseen(activity, wasInFront: false)
        }
    }

    private func countUnseen(_ activity: ChannelActivity, wasInFront: Bool) {
        let id = activity.channelID
        guard let channel = channels[id],
              ChatLogic.addsUnread(activity, channel: channel, me: me.id, readUpTo: readUpTo[id]) else { return }
        let count = unread[id] ?? 0
        if wasInFront {
            // A count from the server may include the message by now, so do not simply add one.
            let below = readUpTo[id].map { ChatLogic.unread(after: $0, in: windows[id]?.items ?? [], me: me.id) } ?? 0
            setUnread(max(count, below, 1), for: id)
        } else {
            setUnread(count + 1, for: id)
        }
        if ChatLogic.notifies(activity, channel: channel, me: me.id, readUpTo: readUpTo[id]), !isQuietInFront(id) {
            notifier.post(
                .directMessage, id: "\(id) \(activity.at ?? UUID().uuidString)", channelID: id,
                title: title(of: channel), body: activity.preview ?? "New message"
            )
        }
    }

    func receiveMention(_ messageID: String, in channelID: String) async {
        if channels[channelID] == nil { await refreshChannels() }
        // A DM already notifies and counts by itself.
        guard !isStopped, channels[channelID]?.isDirectMessage != true else { return }
        // Missing from a conversation in front: deleted, or still on its way.
        var isMissing = false
        if isInFront(channelID) {
            try? await Task.sleep(for: Self.timeToSee)
            guard !isStopped else { return }
            let item = windows[channelID]?.items.last(where: { $0.message.id == messageID })
            if let item, item.message.createdAt <= (readUpTo[channelID] ?? "") { return markMentionsRead([messageID]) }
            isMissing = item == nil
        }
        mentions[channelID, default: []].insert(messageID)

        let page = try? await client.messages(in: channelID)
        let message = page?.messages.first { $0.id == messageID }
        // Read in the meantime.
        guard !isStopped, mentions[channelID]?.contains(messageID) == true, message?.authorID != me.id else { return }
        if isMissing, page != nil, message == nil { return forgetMention(messageID) }
        guard !isQuietInFront(channelID) else { return }
        let place = channelNames[channelID].map { "#\($0)" } ?? "a thread"
        notifier.post(
            .mention, id: messageID, channelID: channelID,
            title: message.map { "\(name(of: $0.authorID)) in \(place)" } ?? "Mention in \(place)",
            body: message.map(\.plainText).flatMap { $0.isEmpty ? nil : $0 } ?? "You were mentioned."
        )
    }

    /// Somebody reacted to a message of mine. The event names only the message, so the notification list says the rest.
    func notifyOfReaction(to messageID: String) async {
        guard notifier.wants(.reaction),
              let items = try? await client.notifications(offset: 0, limit: 20) else { return }
        for item in items where item.messageID == messageID {
            guard case .reaction(let emoji) = item.kind else { continue }
            let id = item.channelID
            guard channels[item.parentChannelID ?? id]?.isMuted != true else { return }
            // A thread has a mute of its own.
            if channels[id] == nil, (try? await client.threadSummary(id))?.quietIDs.contains(me.id) == true { return }
            guard !isStopped, !isInFront(id) else { return }
            // The time of the newest reaction: another one notifies again, the same one told twice does not.
            return notifier.post(
                .reaction, id: "reaction-\(messageID)-\(item.createdAt)", channelID: id,
                // A custom emoji has no text.
                title: "\(name(of: item.senderID)) reacted \(emoji)".trimmingCharacters(in: .whitespaces),
                body: item.preview
            )
        }
    }

    func forgetMention(_ messageID: String) {
        for id in mentions.keys where mentions[id]?.remove(messageID) != nil {
            if mentions[id]?.isEmpty == true { mentions[id] = nil }
        }
        notifier.remove(id: messageID)
    }

    // MARK: Reading

    /// The only way a message gets read. The transcript calls it for the newest message on screen.
    func didSee(_ message: Message) {
        let id = message.channelID
        // A late report from a conversation that has left the screen, or one I only look into.
        guard visibleIDs.contains(id), !mustJoin(id), !keptUnread.contains(id) else { return }
        guard isWindowActive else {
            visibleWhileInactive[id] = message
            return
        }
        guard let window = windows[id], !window.hasNewer, message.createdAt > (readUpTo[id] ?? ""),
              window.items.contains(where: { $0.message.id == message.id }) else { return }
        readUpTo[id] = message.createdAt
        setUnread(min(unread[id] ?? 0, ChatLogic.unread(after: message.createdAt, in: window.items, me: me.id)), for: id)
        if message.createdAt >= window.newestAt {
            // Older ones that were never loaded here stay unread for the browser.
            if let seen = mentions.removeValue(forKey: id) {
                markMentionsRead(seen.intersection(window.items.map(\.message.id)))
                markListedRead(seen)
            }
            if channels[id] == nil, unreadThreads.removeValue(forKey: id) != nil { unreadRevision += 1 }
            notifier.clear(channelID: id)
        }
        unsentReads[id] = message.createdAt
        unsentMarks[id] = nil
        if timers["reads"] == nil { later("reads", after: .seconds(1)) { self.flushReads() } }
    }

    func flushReads() {
        cancelTimer("reads")
        sendMentionReads()
        for (id, createdAt) in unsentReads {
            sendPosition(of: id) {
                // Confirmed, marked as unread, or read further since: then another flush has it.
                guard self.unsentReads[id] == createdAt else { return }
                // After an error it stays in `unsentReads` and goes out with the next flush.
                guard (try? await self.client.markRead(id, upTo: createdAt)) != nil else { return }
                if self.unsentReads[id] == createdAt { self.unsentReads[id] = nil }
                self.unreadRevision += 1
            }
        }
    }
}
