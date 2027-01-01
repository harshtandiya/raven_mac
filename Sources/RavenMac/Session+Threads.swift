import AppKit
import RavenKit

extension Session {
    // MARK: Lines under messages

    /// A row with a thread came on screen, which it does again and again.
    func threadAppeared(_ id: String) {
        if !requestedSummaries.contains(id) { loadSummary(id) }
    }

    func loadSummary(_ id: String) {
        requestedSummaries.insert(id)
        let revision = summaryRevisions[id, default: 0] + 1
        summaryRevisions[id] = revision
        Task {
            let summary = try? await client.threadSummary(id)
            guard !isStopped, summaryRevisions[id] == revision else { return }
            guard let summary else {
                requestedSummaries.remove(id)
                return
            }
            threadSummaries[id] = summary
        }
    }

    /// In a channel or DM I am in. A thread is neither, so a thread's own messages get none.
    func canCreateThread(in id: String) -> Bool {
        channels[id].map { $0.isMember || $0.isDirectMessage || $0.kind == .open } ?? false
    }

    func createThread(on message: Message) {
        guard canCreateThread(in: message.channelID), busyIDs.insert(message.id).inserted else { return }
        // Read now: the server answers after other events.
        let byMouse = Motion.isClick(NSApp.currentEvent?.type)
        Task {
            defer { busyIDs.remove(message.id) }
            do {
                let id = try await client.createThread(on: message.id)
                guard !isStopped else { return }
                markThread(message.id, in: message.channelID)
                requestedSummaries.insert(id)
                threadSummaries[id] = ThreadSummary(memberIDs: [me.id], replyCount: 0)
                // The server adds the author of the message too.
                loadSummary(id)
                // The user may have moved on while the server made it.
                guard selectedID == message.channelID else { return }
                var root = message
                root.isThread = true
                openThread(root)
                isThreadOpenedByMouse = byMouse
            } catch {
                show(notice: "Couldn't create the thread. \(error.userText)")
            }
        }
    }

    // MARK: Thread panel and page

    /// A thread known only by its id: beside its conversation when that is known, else on its own page.
    func openThread(id: String, parent: String? = nil, focus: Bool = true) {
        openedRow = nil
        if let parent = parent ?? parentID(ofThread: id), channels[parent] != nil {
            if let channel = channels[parent] { area = areaOf(channel) }
            select(parent, focus: false)
            showThread(OpenThread(id: id, parentID: parent), focus: focus)
        } else {
            area = .threads
            closeConversation()
            if !threadList.isLoaded, !threadList.isLoading { threadList.reload() }
            showThread(OpenThread(id: id, parentID: parent), focus: focus)
        }
    }

    /// The conversation a thread hangs in, from whatever knows it.
    func parentID(ofThread id: String) -> String? {
        if thread?.id == id, let parent = thread?.parentID { return parent }
        return windows.first { $0.value.items.contains { $0.message.id == id } }?.key
            ?? threadList.items.first { $0.id == id }?.root.channelID
            ?? notificationList.items.first { $0.channelID == id }?.parentChannelID
            ?? savedList.items.first { $0.message.channelID == id }?.parentChannelID
    }

    /// The first message, as new as this app has it.
    func rootMessage(of thread: OpenThread) -> Message? {
        let loaded = parentID(ofThread: thread.id).flatMap { windows[$0]?.items.last { $0.message.id == thread.id }?.message }
        return loaded ?? thread.root ?? threadList.items.first { $0.id == thread.id }?.root
    }

    /// A row of the Threads list: its thread goes to column 3.
    func openFromList(_ item: ThreadItem, focus: Bool = true) {
        area = .threads
        selectedConversationGivesWay()
        showThread(OpenThread(id: item.id, root: item.root, parentID: item.root.channelID), focus: focus)
    }

    func openThreadInBrowser() {
        guard let thread, let parent = parentID(ofThread: thread.id).flatMap({ channels[$0] }) else {
            return show(notice: "Couldn't open it. The thread's channel isn't known here.")
        }
        openInBrowser(url: client.webURL(channel: parent, messageID: thread.id))
    }

    // MARK: Unread threads and replies

    func receiveReply(in id: String, count: Int?, at lastReplyAt: String?) {
        if let count, let known = threadSummaries[id], known.replyCount != count {
            threadSummaries[id]?.replyCount = count
            // For the faces.
            loadSummary(id)
        } else if threadSummaries[id] == nil, requestedSummaries.contains(id) {
            // The answer on its way may be from before this reply.
            loadSummary(id)
        }
        if let index = threadList.items.firstIndex(where: { $0.id == id }) {
            var item = threadList.items[index]
            item.replyCount = count ?? item.replyCount
            item.lastReplyAt = lastReplyAt ?? item.lastReplyAt
            if let lastReplyAt, lastReplyAt > (threadList.items.first?.lastReplyAt ?? "") {
                threadList.items.remove(at: index)
                threadList.items.insert(item, at: 0)
            } else {
                threadList.items[index] = item
            }
        }
        // A reply was deleted, which can take an unread one away.
        if lastReplyAt == nil { refetchUnreadThreads() }
    }

    /// Only for threads I am in.
    func receiveUnreadThread(_ id: String, from senderID: String?, at: String?) {
        if area == .threads, !threadList.items.contains(where: { $0.id == id }) {
            later("threads", after: .seconds(1)) { self.threadList.reload() }
        }
        guard senderID != me.id else { return }
        // In front, the transcript reads it first.
        refetchUnreadThreads(after: isInFront(id) ? .seconds(2) : .milliseconds(500))
        if let at { Task { await notifyOfReply(in: id, at: at) } }
    }

    private func notifyOfReply(in id: String, at: String) async {
        if isInFront(id) { try? await Task.sleep(for: Self.timeToSee) }
        func isUnread() -> Bool { !isStopped && at > (readUpTo[id] ?? "") }
        guard isUnread() else { return }
        async let details = try? client.threadSummary(id)
        let message = (try? await client.messages(in: id))?.messages.last { $0.createdAt == at }
        let summary = await details ?? threadSummaries[id]
        // Read in the meantime, deleted, or a line like "Bob joined".
        guard isUnread(), let message, message.kind != .system, summary?.quietIDs.contains(me.id) != true else { return }
        // The id of the message, as for a mention: a reply that mentions me notifies once.
        notifier.post(
            id: message.id, channelID: id, title: "\(name(of: message.authorID)) in a thread",
            body: message.plainText.isEmpty ? "New message" : message.plainText
        )
    }

    func refetchUnreadThreads(after delay: Duration = .milliseconds(500)) {
        later("unread threads", after: delay) {
            Task {
                let revision = self.unreadRevision
                guard let counts = try? await self.client.unreadThreads(), !self.isStopped else { return }
                guard revision == self.unreadRevision else { return self.refetchUnreadThreads() }
                // The server is behind for threads whose read position is still on its way.
                var merged = counts.filter { self.unsentReads[$0.key] == nil && $0.value > 0 }
                for id in self.unsentReads.keys { merged[id] = self.unreadThreads[id] }
                // Read on another device.
                for id in self.unreadThreads.keys where merged[id] == nil { self.notifier.clear(channelID: id) }
                self.unreadThreads = merged
            }
        }
    }
}
