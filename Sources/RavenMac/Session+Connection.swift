import RavenKit

/// The live connection and what each of its events does.
extension Session {
    func reconnectNow() { tellConnection { await $0.reconnectNow() } }

    /// Tries again after the server refused the connection, or was not there.
    func retryConnection() {
        rejection = nil
        missingServer = nil
        noteDisconnected()
        tellConnection {
            // The first does nothing while it still tries, the second ends the wait between two tries.
            await $0.start()
            await $0.reconnectNow()
        }
    }

    func connect() {
        let connection = RealtimeConnection(credentials: credentials, siteName: site.siteName)
        self.connection = connection
        eventsTask = Task { [weak self] in
            for await event in connection.events { self?.handle(event) }
        }
        noteDisconnected()
        tellConnection { await $0.start() }
    }

    /// Runs one after another: a subscribe must not overtake an unsubscribe.
    func tellConnection(_ work: @escaping (RealtimeConnection) async -> Void) {
        guard let connection else { return }
        connectionWork = Task { [connectionWork] in
            await connectionWork?.value
            await work(connection)
        }
    }

    private func noteDisconnected() {
        guard timers["offline"] == nil else { return }
        later("offline", after: .seconds(2)) { self.isOffline = true }
    }

    func handle(_ event: RealtimeEvent) {
        guard !isStopped else { return }
        switch event {
        case .connected:
            // Also after the first connect: events between the first fetch and now went nowhere.
            cancelTimer("offline")
            isOffline = false
            missingServer = nil
            for id in warmIDs where !visibleIDs.contains(id) { evict(id) }
            visibleIDs.forEach {
                if windows[$0]?.hasNewer == true { refreshSlice($0) } else { load($0) }
            }
            if case .connected(true) = event {
                previewQueue.failedPreviewURLs = []
                refreshExtras(includeAccount: true)
                refreshVisiblePolls()
            }
            // A report that did not get through while offline goes out now.
            if isWindowActive, lastReport == nil { notePresence() }
            // Channels first: a mention in a channel joined while away counts only when the channel is known.
            Task {
                await refreshChannels()
                refetchUnread(after: .zero)
            }
            flushReads()
            fetchGifConfig()
        case .disconnected:
            noteDisconnected()
            forgetTyping()
        case .unreachable(let address):
            missingServer = address
        case .rejected(let reason):
            missingServer = nil
            cancelTimer("offline")
            isOffline = false
            rejection = reason
        case .messageCreated(let message):
            receive(message)
        case .messageEdited(let edit):
            handleRemoteEdit(edit)
        case .reactionsChanged(let channelID, let messageID, _):
            windows[channelID]?.apply(event)
            // Older servers do not send `raven_reaction_notification`, so this refreshes the list for them.
            if windows[channelID]?.items.contains(where: { $0.message.id == messageID && $0.message.authorID == me.id }) == true {
                refreshNotifications()
            }
        case .remindersUpdated:
            reloadRemindersSoon()
        case .scheduledUpdated:
            reloadScheduledSoon()
        case .messageSaved(let channelID, let messageID, let userIDs):
            receiveSaved(messageID, in: channelID, by: userIDs)
        case .messageDeleted(let channelID, let messageID):
            handleRemoteDelete(channelID: channelID, messageID: messageID)
        case .reactionNotification(let messageID, let removed):
            refreshNotifications()
            if !removed { Task { await notifyOfReaction(to: messageID) } }
        case .mentionRemoved(let messageID):
            forgetMention(messageID)
        case .channelActivity(let activity):
            receive(activity)
        case .mentioned(let channelID, let messageID):
            refreshNotifications()
            Task { await receiveMention(messageID, in: channelID) }
        case .channelListChanged:
            unknownIDs = []
            refetchChannels(after: .milliseconds(500))
        case .threadReply(let threadID, _, let replyCount, let lastReplyAt):
            receiveReply(in: threadID, count: replyCount, at: lastReplyAt)
        case .unreadThread(let threadID, let senderID, let at):
            receiveUnreadThread(threadID, from: senderID, at: at)
        case .presenceChanged(let userID, let isActive):
            setOnline(userID, isActive)
        case .typersChanged(let channelID, let userIDs):
            setTypers(userIDs, in: channelID)
        case .pollUpdated(let channelID, let messageID, _):
            receivePollUpdate(channelID: channelID, messageID: messageID)
        case .linkPreviewsUpdated(let channelID, let previews):
            applyPreviewsUpdated(channelID: channelID, previews: previews)
        }
    }
}
