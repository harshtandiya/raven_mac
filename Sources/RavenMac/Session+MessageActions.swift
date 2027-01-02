import AppKit
import RavenKit

/// What a sent message's menus offer besides replying and editing. The three places that list them (right click,
/// More, VoiceOver) all ask `TranscriptModel.commands(for:)`.
enum MessageCommand: CaseIterable {
    case copyLink, forward, pin, unpin, save, unsave, remind, markUnread, readers

    var title: String {
        switch self {
        case .copyLink: "Copy Message Link"
        case .forward: "Forward…"
        case .pin: "Pin"
        case .unpin: "Unpin"
        case .save: "Save"
        case .unsave: "Unsave"
        // Where there is a submenu, this is its last item's sheet.
        case .remind: "Remind Me…"
        case .markUnread: "Mark as Unread"
        case .readers: "Read By…"
        }
    }

    var symbol: String {
        switch self {
        case .copyLink: "link.circle"
        case .forward: "arrowshape.turn.up.right"
        case .pin: "pin"
        case .unpin: "pin.slash"
        case .save: "bookmark"
        case .unsave: "bookmark.slash"
        case .remind: "alarm"
        case .markUnread: "message.badge"
        case .readers: "eye"
        }
    }
}

/// What a conversation allows for its messages.
struct MessageRules: Equatable {
    var hasLinks = false
    var canMarkUnread = false
    var showsReaders = false
    /// Not in a thread, and only for members.
    var canPin = false
    var pinnedMessageIDs: Set<String> = []
}

extension TranscriptModel {
    func commands(for message: Message) -> [MessageCommand] {
        guard let rules, message.kind != .system else { return [] }
        var commands: [MessageCommand] = rules.hasLinks ? [.copyLink] : []
        // As on the web: a copy of a poll would have no poll.
        if message.kind != .poll { commands.append(.forward) }
        if rules.canPin { commands.append(rules.pinnedMessageIDs.contains(message.id) ? .unpin : .pin) }
        commands.append(message.isSaved(by: currentUserID) ? .unsave : .save)
        commands.append(.remind)
        // The server never counts my own as unread.
        if rules.canMarkUnread, message.authorID != currentUserID { commands.append(.markUnread) }
        // Readers and votes together would name voters. Until the poll is there, it may be an anonymous one.
        if rules.showsReaders, message.kind != .poll || polls[message.id]?.poll?.isAnonymous == false {
            commands.append(.readers)
        }
        return commands
    }

    func run(_ command: MessageCommand, on message: Message) {
        if command == .readers { showReaders(message) } else { actions?.perform(command, message) }
    }
}

extension Session {
    func messageRules(in id: String) -> MessageRules {
        let home = channels[id] ?? parentID(ofThread: id).flatMap { channels[$0] }
        let isDirect = home?.isDirectMessage == true
        return MessageRules(
            // A link into a DM opens for nobody else.
            hasLinks: !isDirect,
            canMarkUnread: channels[id] != nil && !mustJoin(id),
            // Who hides their own receipts sees none, and alone in a DM there is nobody to read.
            showsReaders: account.profile.sendsReadReceipts && !(isDirect && home?.peerID == me.id),
            canPin: channels[id]?.isMember == true,
            pinnedMessageIDs: Set(channels[id]?.pinnedMessageIDs ?? []))
    }

    func perform(_ command: MessageCommand, on message: Message) {
        switch command {
        case .copyLink:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(client.messageURL(message.id).absoluteString, forType: .string)
        case .forward: forwardForm = ForwardForm(message)
        case .pin: setPinned(true, message)
        case .unpin: setPinned(false, message)
        case .save: setSaved(true, message)
        case .unsave: setSaved(false, message)
        case .remind: laterState.timeForm = TimeForm(.remind(message))
        case .markUnread: markUnread(from: message)
        // The transcript shows them, over the row.
        case .readers: break
        }
    }

    // MARK: Saved

    private func savingKey(_ messageID: String) -> String { "save \(messageID)" }

    func setSaved(_ isSaved: Bool, _ message: Message) {
        let key = savingKey(message.id)
        guard busyIDs.insert(key).inserted else { return }
        showSaved(isSaved, message)
        Task {
            defer { busyIDs.remove(key) }
            do {
                try await client.setSaved(isSaved, messageID: message.id)
                // Again: a page asked for before the change may have come after it.
                if !isStopped { showSaved(isSaved, message) }
            } catch {
                guard !isStopped else { return }
                showSaved(!isSaved, message)
                show(notice: "Couldn't \(isSaved ? "save" : "unsave") the message. \(error.userText)")
            }
        }
    }

    /// Saved or unsaved here or on another device of mine.
    func receiveSaved(_ messageID: String, in channelID: String, by userIDs: Set<String>) {
        later("saved", after: .milliseconds(500)) { if self.area == .saved { self.savedList.reload() } }
        // My own request runs, and its answer decides.
        guard !busyIDs.contains(savingKey(messageID)) else { return }
        if let message = windows[channelID]?.items.last(where: { $0.message.id == messageID })?.message {
            showSaved(userIDs.contains(me.id), message)
        } else if !userIDs.contains(me.id) {
            savedList.items.removeAll { $0.id == messageID }
        }
    }

    /// On the row and in the Saved list.
    private func showSaved(_ isSaved: Bool, _ message: Message) {
        var message = message
        if isSaved { message.savedBy.insert(me.id) } else { message.savedBy.remove(me.id) }
        let id = message.channelID
        windows[id]?.apply(.messageSaved(channelID: id, messageID: message.id, userIDs: message.savedBy))
        guard isSaved else { return savedList.items.removeAll { $0.id == message.id } }
        guard savedList.isLoaded, !savedList.items.contains(where: { $0.id == message.id }) else { return }
        let index = savedList.items.firstIndex { $0.message.createdAt < message.createdAt } ?? savedList.items.count
        // Further down than what is loaded: it comes with its page.
        guard index < savedList.items.count || !savedList.hasMore else { return }
        // As in the server's list, which does not say this.
        message.isThread = false
        savedList.items.insert(
            SavedItem(message: message, parentChannelID: channels[id] == nil ? parentID(ofThread: id) : nil), at: index)
    }

    // MARK: Mark as unread

    /// The message and all after it become unread, at once, and stay so while the channel is on screen: see `keptUnread`.
    func markUnread(from message: Message) {
        let id = message.channelID
        guard channels[id] != nil, unsentMarks[id] != message.id else { return }
        let before = (unread: unread[id], divider: firstUnreadIDs[id], readUpTo: readUpTo[id], unsent: unsentReads[id])
        let items = windows[id]?.items ?? []
        let lastRead = items.last { $0.message.createdAt < message.createdAt }?.message.createdAt ?? ""
        keptUnread.insert(id)
        unsentMarks[id] = message.id
        unsentReads[id] = nil
        readUpTo[id] = lastRead
        firstUnreadIDs[id] = message.id
        dividerCanMove.remove(id)
        unreadRevision += 1
        setUnread(max(1, ChatLogic.unread(after: lastRead, in: items, me: me.id)), for: id)
        sendPosition(of: id) {
            // Read again, or marked from another message, before this one's turn.
            guard self.unsentMarks[id] == message.id else { return }
            do {
                let answer = try await self.client.markUnread(from: message.id, in: id)
                guard !self.isStopped, self.unsentMarks[id] == message.id else { return }
                self.unsentMarks[id] = nil
                self.readUpTo[id] = answer.lastVisit
                // Counts fetched before the answer do not know it.
                self.unreadRevision += 1
                self.setUnread(max(1, answer.count), for: id)
            } catch {
                guard !self.isStopped, self.unsentMarks[id] == message.id else { return }
                self.unsentMarks[id] = nil
                self.keptUnread.remove(id)
                self.readUpTo[id] = before.readUpTo
                self.firstUnreadIDs[id] = before.divider
                self.setUnread(before.unread ?? 0, for: id)
                if let unsent = before.unsent {
                    self.unsentReads[id] = unsent
                    self.later("reads", after: .seconds(1)) { self.flushReads() }
                }
                self.refetchUnread()
                self.show(notice: "Couldn't mark it as unread. \(error.userText)")
            }
        }
    }

    /// One request about a channel's read position at a time. A read still on its way would otherwise reach the server
    /// after the mark and undo it, or the other way round.
    func sendPosition(of id: String, _ work: @escaping () async -> Void) {
        let previous = positionWork[id]
        positionWork[id] = Task {
            await previous?.value
            await work()
        }
    }
}
