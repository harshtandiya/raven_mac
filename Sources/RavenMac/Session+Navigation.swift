import AppKit
import RavenKit

/// Which conversation and thread are on screen.
extension Session {
    /// From the search field, a notification or a mention: the conversation and the area it belongs to.
    /// An id that is no known channel is a thread.
    func open(_ id: String) {
        if channels[id] != nil { go(to: id) } else { openThread(id: id) }
    }

    func openMentionedChannel(_ id: String) {
        if channels[id] != nil { go(to: id) } else { show(notice: "You don't have access to this channel.") }
    }

    /// Shows a channel or DM in column 3 and leaves the area as it is.
    /// `focus: false` when the list is being walked with the keyboard, which would lose the focus otherwise.
    func select(_ id: String, focus: Bool = true) {
        reveal = nil
        if let channel = channels[id] { lastSelected[areaOf(channel)] = id }
        guard id != selectedID else { return ask(toFocus: id, focus) }
        flushReads()
        thread = nil
        selectedID = id
        if !isTestRun { UserDefaults.standard.set(id, forKey: Self.lastChannelKey) }
        show(id, focus: focus)
    }

    /// A thread is about to take column 3 for itself. The channel is remembered for its area.
    func selectedConversationGivesWay() {
        guard selectedID != nil else { return }
        flushReads()
        selectedID = nil
        thread = nil
    }

    func keepSlice(_ id: String) { windows[id]?.keepSlice() }
    func restoreRow(_ message: Message, beside ids: Set<String>, in id: String) { windows[id]?.restore(message, beside: ids) }

    func markThread(_ messageID: String, in id: String) { windows[id]?.markThread(messageID) }
    /// Puts an event into the rows. An edit also reaches the head of an open thread and the link previews.
    func applyToWindow(_ event: RealtimeEvent, in id: String) {
        windows[id]?.apply(event)
        guard case .messageEdited(let edit) = event else { return }
        if let message = windows[id]?.items.last(where: { $0.message.id == edit.messageID })?.message {
            requestPreviews(for: [message])
        }
        if thread?.root?.id == edit.messageID {
            thread?.root?.html = edit.html
            thread?.root?.plainText = edit.plainText
            if let links = edit.links { thread?.root?.links = links }
            if let hide = edit.hideLinkPreview { thread?.root?.hideLinkPreview = hide }
            if let root = thread?.root { requestPreviews(for: [root]) }
        }
    }

    func setWindowLinkPreviewHidden(_ hidden: Bool, on messageID: String, in id: String) {
        windows[id]?.setLinkPreviewHidden(hidden, on: messageID)
    }

    /// Moves the read position without the transcript.
    func advanceReadPosition(_ id: String, to createdAt: String) {
        keptUnread.remove(id)
        unsentMarks[id] = nil
        readUpTo[id] = createdAt
        firstUnreadIDs[id] = nil
        setUnread(0, for: id)
        unsentReads[id] = createdAt
        flushReads()
    }

    func openInBrowser(url: URL) { NSWorkspace.shared.open(url) }

    /// Empties column 3.
    func closeConversation() {
        reveal = nil
        flushReads()
        selectedID = nil
        thread = nil
    }

    func openThread(_ root: Message) { showThread(OpenThread(id: root.id, root: root, parentID: root.channelID)) }

    func closeThread() {
        guard thread != nil else { return }
        flushReads()
        reveal = nil
        thread = nil
        focusComposer(selectedID)
    }

    func showThread(_ thread: OpenThread, focus: Bool = true) {
        reveal = nil
        if thread.root?.isThread == true { noteThreadExists(thread.id) }
        guard thread.id != self.thread?.id else { return ask(toFocus: thread.id, focus) }
        flushReads()
        isThreadOpenedByMouse = Motion.isClick(NSApp.currentEvent?.type)
        self.thread = thread
        // Says whether I am in it, so the composer or the Join bar shows.
        loadSummary(thread.id)
        if let root = rootMessage(of: thread) { requestPreviews(for: [root]) }
        show(thread.id, focus: focus)
    }

    /// Starts a conversation that has just come on screen.
    private func show(_ id: String, focus: Bool) {
        quickSearch.visit(id)
        if unreadCount(of: id) == 0 { dividerCanMove.insert(id) } else { dividerCanMove.remove(id) }
        firstUnreadIDs[id] = nil
        visibleWhileInactive[id] = nil
        keptUnread.remove(id)
        // Another device may have marked it as unread since.
        readUpTo[id] = unsentReads[id]
        ask(toFocus: id, focus)
        // A thread the server does not have yet: nothing to load, and nothing to hear.
        guard unmadeThreads[id] == nil else { return }
        loadMembers(id)
        keepWarm(id)
        if let window = windows[id], window.error == nil {
            if window.hasNewer { load(id, isJump: true) }
            else if window.isLoaded { placeDivider(id) }
        } else {
            tellConnection { await $0.subscribe(to: id) }
            load(id)
        }
    }

    /// First among the conversations with live updates. The oldest ones over the limit go.
    func keepWarm(_ id: String) {
        warmIDs.removeAll { $0 == id }
        warmIDs.insert(id, at: 0)
        for old in warmIDs.dropFirst(Self.warmLimit) where !visibleIDs.contains(old) { evict(old) }
    }

    func placeDivider(_ id: String) {
        guard visibleIDs.contains(id), let items = windows[id]?.items else { return }
        firstUnreadIDs[id] = ChatLogic.firstUnread(in: items, count: unreadCount(of: id), me: me.id)
    }

    func unreadCount(of id: String) -> Int { unread[id] ?? unreadThreads[id] ?? 0 }
}
