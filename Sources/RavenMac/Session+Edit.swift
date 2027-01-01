import AppKit
import RavenKit

extension Session {
    struct EditTarget: Equatable {
        var messageID: String
        var channelID: String
        /// True when the message also carries an image, file or voice note (emptying clears only the caption).
        var hasOtherContent: Bool
        /// Whole draft saved when editing began (text, replyTo, mentions, and future staged files).
        var originalDraft: Draft
        var originalText: String
        var originalMentions: [Mention]
        var originalHTML: String
        var changedRemotely = false
        var error: String?
    }

    // MARK: Permissions

    /// Editing and deleting require membership in the channel/thread (and DMs are always mine).
    func canModifyMessages(in id: String) -> Bool {
        if let channel = channels[id] { return channel.isMember || channel.isDirectMessage }
        if let summary = threadSummaries[id] { return summary.memberIDs.contains(me.id) }
        return false
    }

    func canEditInline(_ message: Message, state: TranscriptItem.SendState = .sent) -> Bool {
        guard state == .sent, message.authorID == me.id, canModifyMessages(in: message.channelID) else { return false }
        if case .editable = message.editInspection { return true }
        return false
    }

    func canEditOnWeb(_ message: Message, state: TranscriptItem.SendState = .sent) -> Bool {
        guard state == .sent, message.authorID == me.id, canModifyMessages(in: message.channelID) else { return false }
        if case .webOnly = message.editInspection { return true }
        return false
    }

    func canDelete(_ message: Message, state: TranscriptItem.SendState = .sent) -> Bool {
        state == .sent && message.authorID == me.id && message.kind != .system && canModifyMessages(in: message.channelID)
    }

    // MARK: Opening & canceling an edit

    func beginEdit(_ message: Message) {
        let id = message.channelID
        guard message.authorID == me.id, canModifyMessages(in: id),
              let editable = message.editableDraft
        else { return }
        let savedDraft = edits[id]?.originalDraft ?? drafts[id] ?? Draft()
        edits[id] = EditTarget(
            messageID: message.id,
            channelID: id,
            hasOtherContent: message.kind != .text,
            originalDraft: savedDraft,
            originalText: editable.text,
            originalMentions: editable.mentions,
            originalHTML: message.html
        )
        editTokens[id, default: 0] += 1
        drafts[id] = Draft(text: editable.text, replyTo: nil, mentions: editable.mentions)
        focusComposer(id)
    }

    func cancelEdit(in id: String) {
        guard let target = edits.removeValue(forKey: id) else { return }
        editTokens[id, default: 0] += 1
        drafts[id] = target.originalDraft.hasNoContent ? nil : target.originalDraft
        focusComposer(id)
    }

    /// ↑ in an empty composer edits my last message only if that message is editable (never falls back).
    @discardableResult
    func editLastMessage(in id: String) -> Bool {
        guard edits[id] == nil, canModifyMessages(in: id),
              (drafts[id]?.text ?? "").isEmpty,
              let window = windows[id]
        else { return false }
        // A pending/failed send at the end is my newest message: never skip past it.
        if outbox[id]?.isEmpty == false { return false }
        for item in window.items.reversed() {
            if item.message.kind == .system { continue }
            guard item.message.authorID == me.id else { continue }
            guard item.state == .sent else { return false }
            if case .editable = item.message.editInspection {
                beginEdit(item.message)
                return true
            }
            return false
        }
        return false
    }

    func canSaveEdit(in id: String) -> Bool {
        guard let target = edits[id], windows[id]?.isLoaded == true, canModifyMessages(in: id) else { return false }
        // Emptying a plain text message asks to delete; emptying a caption clears it.
        _ = target
        return true
    }

    // MARK: Saving an edit

    func saveEdit(in id: String) {
        guard let target = edits[id], let window = windows[id] else { return }
        let typed = drafts[id] ?? Draft()
        let (trimmedText, trimmedMentions) = Mention.trimming(typed.text, mentions: typed.mentions)

        if trimmedText.isEmpty && !target.hasOtherContent {
            guard let message = window.items.last(where: { $0.message.id == target.messageID })?.message else {
                cancelEdit(in: id)
                return
            }
            requestDelete(message)
            return
        }

        // Unchanged text saves nothing and just closes.
        if typed.text == target.originalText && typed.mentions == target.originalMentions {
            cancelEdit(in: id)
            return
        }

        guard let oldMessage = window.items.last(where: { $0.message.id == target.messageID })?.message else {
            // Message vanished locally; leave edit without losing typed text.
            edits[id] = nil
            editTokens[id, default: 0] += 1
            show(notice: "That message was deleted. Your edit is still in the composer.")
            return
        }

        let newHTML = trimmedText.isEmpty ? "" : MessageHTML.compose(trimmedText, mentions: trimmedMentions)
        if newHTML == target.originalHTML || (!newHTML.isEmpty && MessageHTML.parse(newHTML) == MessageHTML.parse(target.originalHTML)) {
            cancelEdit(in: id)
            return
        }
        let messageID = target.messageID
        edits.removeValue(forKey: id)
        editTokens[id, default: 0] += 1
        drafts[id] = target.originalDraft.hasNoContent ? nil : target.originalDraft

        let revision = editRevisions[messageID, default: 0] + 1
        editRevisions[messageID] = revision
        inFlightEditHTML[messageID] = newHTML

        applyToWindow(.messageEdited(MessageEdit(
            channelID: id,
            messageID: messageID,
            html: newHTML,
            plainText: trimmedText,
            isEdited: true,
            isThread: oldMessage.isThread,
            reactions: oldMessage.reactions
        )), in: id)

        Task {
            do {
                let updated = try await client.edit(messageID, channelID: id, html: newHTML)
                guard !isStopped else { return }
                if inFlightEditHTML[messageID] == newHTML { inFlightEditHTML[messageID] = nil }
                guard editRevisions[messageID] == revision else { return }
                applyToWindow(.messageEdited(MessageEdit(
                    channelID: id,
                    messageID: messageID,
                    html: updated.html,
                    plainText: updated.plainText,
                    isEdited: updated.isEdited,
                    isThread: updated.isThread,
                    reactions: updated.reactions
                )), in: id)
            } catch {
                guard !isStopped else { return }
                if inFlightEditHTML[messageID] == newHTML { inFlightEditHTML[messageID] = nil }
                await handleEditFailure(
                    error, messageID: messageID, channelID: id, revision: revision,
                    newHTML: newHTML, oldMessage: oldMessage, target: target, typed: typed
                )
            }
        }
    }

    private func handleEditFailure(
        _ error: any Error,
        messageID: String,
        channelID id: String,
        revision: Int,
        newHTML: String,
        oldMessage: Message,
        target: EditTarget,
        typed: Draft
    ) async {
        // On a lost answer or network hiccup, check whether the server actually applied the edit.
        if let ravenError = error as? RavenError, ravenError == .offline || ravenError == .badResponse {
            if let serverMessage = try? await client.message(messageID, channelID: id) {
                guard !isStopped, editRevisions[messageID] == revision else { return }
                if serverMessage.html == newHTML || MessageHTML.parse(serverMessage.html) == MessageHTML.parse(newHTML) {
                    applyToWindow(.messageEdited(MessageEdit(
                        channelID: id,
                        messageID: messageID,
                        html: serverMessage.html,
                        plainText: serverMessage.plainText,
                        isEdited: serverMessage.isEdited,
                        isThread: serverMessage.isThread,
                        reactions: serverMessage.reactions
                    )), in: id)
                    return
                }
                // Server has a different version than both old and new: keep server truth and flag conflict.
                if serverMessage.html != oldMessage.html {
                    applyToWindow(.messageEdited(MessageEdit(
                        channelID: id,
                        messageID: messageID,
                        html: serverMessage.html,
                        plainText: serverMessage.plainText,
                        isEdited: serverMessage.isEdited,
                        isThread: serverMessage.isThread,
                        reactions: serverMessage.reactions
                    )), in: id)
                    reopenEdit(target: target, typed: typed, originalHTML: serverMessage.html, changedRemotely: true, error: error.userText)
                    return
                }
            }
        }

        guard !isStopped, editRevisions[messageID] == revision else { return }
        applyToWindow(.messageEdited(MessageEdit(
            channelID: id,
            messageID: messageID,
            html: oldMessage.html,
            plainText: oldMessage.plainText,
            isEdited: oldMessage.isEdited,
            isThread: oldMessage.isThread,
            reactions: oldMessage.reactions
        )), in: id)
        reopenEdit(target: target, typed: typed, originalHTML: oldMessage.html, changedRemotely: target.changedRemotely, error: error.userText)
    }

    private func reopenEdit(target: EditTarget, typed: Draft, originalHTML: String, changedRemotely: Bool, error: String) {
        let id = target.channelID
        if edits[id] == nil {
            // Preserve anything newly typed in the composer while the save was failing.
            let currentDraft = drafts[id] ?? Draft()
            let savedDraft = currentDraft.hasNoContent ? target.originalDraft : currentDraft
            edits[id] = EditTarget(
                messageID: target.messageID,
                channelID: id,
                hasOtherContent: target.hasOtherContent,
                originalDraft: savedDraft,
                originalText: target.originalText,
                originalMentions: target.originalMentions,
                originalHTML: originalHTML,
                changedRemotely: changedRemotely,
                error: error
            )
            editTokens[id, default: 0] += 1
            drafts[id] = typed
        }
        show(notice: "Couldn't edit message. \(error)")
    }

    // MARK: Deleting

    static func makeDeleteAlert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete message?"
        alert.informativeText = "It will be removed for everyone. This can't be undone."
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        delete.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\u{1b}"
        return alert
    }

    func requestDelete(_ message: Message) {
        guard canDelete(message), !pendingDeletes.contains(message.id) else { return }
        if let confirmDelete {
            confirmDelete(message)
            return
        }
        let alert = Self.makeDeleteAlert()
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn { self?.deleteMessage(message) }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            deleteMessage(message)
        }
    }

    func deleteMessage(_ message: Message) {
        let id = message.channelID
        let messageID = message.id
        guard canDelete(message), pendingDeletes.insert(messageID).inserted else { return }

        // Close an edit of this message (e.g. triggered by saving empty text).
        if let edit = edits[id], edit.messageID == messageID {
            edits.removeValue(forKey: id)
            editTokens[id, default: 0] += 1
            drafts[id] = edit.originalDraft.hasNoContent ? nil : edit.originalDraft
        }

        let snapshot = windows[id]?.items.last(where: { $0.message.id == messageID })?.message ?? message
        let closedThread = thread?.id == messageID ? thread : nil
        let savedSummary = threadSummaries[messageID]

        editRevisions[messageID, default: 0] += 1
        inFlightEditHTML[messageID] = nil

        applyToWindow(.messageDeleted(channelID: id, messageID: messageID), in: id)
        forgetMention(messageID)
        forgetListed(messageID)
        if closedThread != nil {
            threadSummaries[messageID] = nil
            unreadThreads[messageID] = nil
            threadList.items.removeAll { $0.id == messageID }
            closeThread()
        }

        Task {
            defer { pendingDeletes.remove(messageID) }
            do {
                try await client.deleteMessages([messageID])
                guard !isStopped else { return }
                threadList.items.removeAll { $0.id == messageID }
                threadSummaries[messageID] = nil
                unreadThreads[messageID] = nil
            } catch {
                guard !isStopped else { return }
                applyToWindow(.messageCreated(snapshot), in: id)
                if let savedSummary { threadSummaries[messageID] = savedSummary }
                if let closedThread, thread == nil {
                    showThread(closedThread, focus: false)
                }
                show(notice: "Couldn't delete message. \(error.userText)")
            }
        }
    }

    // MARK: Realtime hooks

    func handleRemoteEdit(_ edit: MessageEdit) {
        editRevisions[edit.messageID, default: 0] += 1
        let isOwnEcho = inFlightEditHTML[edit.messageID].map {
            $0 == edit.html || MessageHTML.parse($0) == MessageHTML.parse(edit.html)
        } ?? false
        if isOwnEcho { inFlightEditHTML[edit.messageID] = nil }
        if !isOwnEcho, var active = edits[edit.channelID], active.messageID == edit.messageID, active.originalHTML != edit.html {
            active.changedRemotely = true
            active.originalHTML = edit.html
            edits[edit.channelID] = active
        }
        applyToWindow(.messageEdited(edit), in: edit.channelID)
    }

    func handleRemoteDelete(channelID: String, messageID: String) {
        editRevisions[messageID, default: 0] += 1
        inFlightEditHTML[messageID] = nil
        if edits[channelID]?.messageID == messageID {
            // Keep what the user typed in the composer so nothing is lost.
            edits.removeValue(forKey: channelID)
            editTokens[channelID, default: 0] += 1
            show(notice: "That message was deleted. Your edit is still in the composer.")
        }
        applyToWindow(.messageDeleted(channelID: channelID, messageID: messageID), in: channelID)
        forgetMention(messageID)
        forgetListed(messageID)
        threadList.items.removeAll { $0.id == messageID }
        threadSummaries[messageID] = nil
        unreadThreads[messageID] = nil
        if thread?.id == messageID {
            closeThread()
        }
    }

    /// Jumps to a quoted message in the same conversation without hanging when it has been deleted.
    func openQuote(_ quote: Message.Quote, in channelID: String) {
        scroll(to: quote.messageID, in: channelID)
    }
}

extension Session.Draft {
    var hasNoContent: Bool { text.isEmpty && replyTo == nil && mentions.isEmpty }
}
