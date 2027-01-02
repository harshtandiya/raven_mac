import AppKit
import RavenKit

/// Saves and deletes on their way to the site. Nothing draws from it.
final class EditSync {
    /// By message id: saves the site has not answered, my edits whose live event has not come,
    /// and typed text of a refused save while another edit was open.
    var editSaves: [String: Session.EditSave] = [:]
    var sentEditHTML: [String: [String]] = [:]
    var unsavedEdits: [String: Session.Draft] = [:]
    var pendingDeletes: Set<String> = []
}

extension Session {
    /// A save the site has not answered yet.
    struct EditSave {
        /// What the site holds, as far as I know. A failed save goes back to this.
        var confirmed: Message
        /// Of the newest save. Older answers say nothing.
        var number: Int
        /// A live change came after the newest request went out, so its answer may be older than the row.
        var changedElsewhere = false
        var deletedElsewhere = false
        var task: Task<Void, Never>?
    }

    struct EditTarget: Equatable {
        var messageID: String
        var channelID: String
        /// True when the message also carries an image, file or voice note (emptying clears only the caption).
        var hasOtherContent: Bool
        /// Whole draft saved when editing began (text, replyTo, mentions, and future staged files).
        var originalDraft: Draft
        var originalText: String
        var originalMentions: [Mention]
        /// The message as the site holds it, as far as I know.
        var message: Message
        var changedRemotely = false
        var error: String?
    }

    // MARK: Permissions

    /// The site lets only members edit and delete. A thread has its own members.
    func canModifyMessages(in id: String) -> Bool {
        if let channel = channels[id] { return channel.isMember || channel.isDirectMessage }
        return threadSummaries[id]?.memberIDs.contains(me.id) == true
    }

    func canEditInline(_ message: Message) -> Bool {
        guard message.authorID == me.id, canModifyMessages(in: message.channelID) else { return false }
        return message.editableDraft != nil
    }

    func canDelete(_ message: Message) -> Bool {
        message.authorID == me.id && message.kind != .system && canModifyMessages(in: message.channelID)
    }

    // MARK: Opening & canceling an edit

    func beginEdit(_ message: Message) {
        let id = message.channelID
        // Asked again for the open one: what I typed stays.
        if edits[id]?.messageID == message.id { return focusComposer(id) }
        guard canEditInline(message), let editable = message.editableDraft else { return }
        let savedDraft = edits[id]?.originalDraft ?? drafts[id] ?? Draft()
        // What I changed in the other one waits for its next Edit.
        if let open = edits[id], let typed = drafts[id], typed.text != open.originalText { editSync.unsavedEdits[open.messageID] = typed }
        let unsaved = editSync.unsavedEdits.removeValue(forKey: message.id)
        edits[id] = EditTarget(
            messageID: message.id,
            channelID: id,
            hasOtherContent: message.kind != .text,
            originalDraft: savedDraft,
            originalText: editable.text,
            originalMentions: editable.mentions,
            message: message
        )
        editTokens[id, default: 0] += 1
        drafts[id] = unsaved ?? Draft(text: editable.text, mentions: editable.mentions)
        focusComposer(id)
    }

    func cancelEdit(in id: String) {
        guard let target = edits.removeValue(forKey: id) else { return }
        editTokens[id, default: 0] += 1
        drafts[id] = target.originalDraft.hasNoContent ? nil : target.originalDraft
        focusComposer(id)
    }

    /// ↑ in an empty composer edits my last message only if that message is editable (never falls back).
    /// `asking` only says whether it would.
    @discardableResult
    func editLastMessage(in id: String, asking: Bool = false) -> Bool {
        guard edits[id] == nil, canModifyMessages(in: id),
              (drafts[id]?.text ?? "").isEmpty, drafts[id]?.files.isEmpty != false, drafts[id]?.gif == nil,
              // A message still on its way is my newest one: never skip past it.
              outbox[id]?.isEmpty != false,
              // A slice of the history does not end with my last message.
              windows[id]?.hasNewer == false,
              let last = windows[id]?.items.last(where: { $0.message.authorID == me.id && $0.message.kind != .system }),
              canEditInline(last.message)
        else { return false }
        if !asking { beginEdit(last.message) }
        return true
    }

    func canSaveEdit(in id: String) -> Bool {
        edits[id] != nil && windows[id]?.isLoaded == true && canModifyMessages(in: id)
    }

    // MARK: Saving an edit

    func saveEdit(in id: String) {
        guard let target = edits[id], canSaveEdit(in: id) else { return }
        let typed = drafts[id] ?? Draft()
        let (text, mentions) = Mention.trimming(typed.text, mentions: typed.mentions)
        let messageID = target.messageID
        // The row, or what the edit opened with when a reload left the message out.
        let shown = loaded(messageID, in: id) ?? target.message

        // Emptying a plain text message asks to delete; emptying a caption clears it.
        if text.isEmpty && !target.hasOtherContent { return requestDelete(shown) }

        let html = text.isEmpty ? "" : MessageHTML.compose(text, mentions: mentions)
        // Unchanged text saves nothing and just closes.
        if (typed.text == target.originalText && typed.mentions == target.originalMentions) || Self.sameHTML(html, shown.html) {
            return cancelEdit(in: id)
        }
        cancelEdit(in: id)
        setText(of: messageID, in: id, html: html, plainText: text, isEdited: true)

        let previous = editSync.editSaves[messageID]
        let number = (previous?.number ?? 0) + 1
        editSync.editSaves[messageID] = EditSave(
            confirmed: previous?.confirmed ?? shown, number: number,
            deletedElsewhere: previous?.deletedElsewhere ?? false)
        editSync.sentEditHTML[messageID, default: []].append(html)
        editSync.editSaves[messageID]?.task = Task {
            // One at a time, so the site takes them in the order I saved them.
            await previous?.task?.value
            await sendEdit(html, number: number, target: target, typed: typed)
        }
    }

    private func sendEdit(_ html: String, number: Int, target: EditTarget, typed: Draft) async {
        let (id, messageID) = (target.channelID, target.messageID)
        guard !isStopped else { return }
        editSync.editSaves[messageID]?.changedElsewhere = false
        var answer: Message?
        var failure: (any Error)?
        do {
            answer = try await client.edit(messageID, channelID: id, html: html)
        } catch {
            failure = error
            // The answer may be lost although the site did the work: ask what it holds now.
            if let error = error as? RavenError, error == .offline || error == .badResponse {
                do {
                    answer = try await client.message(messageID, channelID: id)
                } catch RavenError.server(404, _) {
                    editSync.editSaves[messageID]?.deletedElsewhere = true
                } catch {}
            }
        }
        guard !isStopped, var save = editSync.editSaves[messageID] else { return }
        if let answer {
            let landed = failure == nil || Self.sameHTML(answer.html, html)
            // Something else than mine and than what was there: somebody changed it meanwhile.
            if !landed, !Self.sameHTML(answer.html, save.confirmed.html) { save.changedElsewhere = true }
            if !save.changedElsewhere || !landed { save.confirmed = answer }
            if landed { failure = nil }
        }
        editSync.editSaves[messageID] = save
        // A newer save follows and carries the text.
        guard save.number == number else { return }
        editSync.editSaves[messageID] = nil

        guard let failure else {
            // The answer, or what a live event brought after the request, which is newer.
            let now = save.confirmed
            setText(of: messageID, in: id, html: now.html, plainText: now.plainText, isEdited: now.isEdited)
            return
        }
        editSync.sentEditHTML[messageID] = nil
        var isGone = save.deletedElsewhere
        if case RavenError.server(404, _) = failure { isGone = true }
        if isGone {
            forget(messageID, in: id)
            keepTyped(typed, after: drafts[id] ?? Draft(), in: id)
            show(notice: "That message was deleted. Your edit is still in the composer.")
            return
        }
        let confirmed = save.confirmed
        setText(of: messageID, in: id, html: confirmed.html, plainText: confirmed.plainText, isEdited: confirmed.isEdited)
        reopen(target, on: confirmed, typed: typed, changedRemotely: save.changedElsewhere || target.changedRemotely, error: failure.userText)
    }

    /// The site refused. The edit comes back with what was typed and why.
    private func reopen(_ target: EditTarget, on confirmed: Message, typed: Draft, changedRemotely: Bool, error: String) {
        let (id, messageID) = (target.channelID, target.messageID)
        let original = confirmed.editableDraft
        var edit = target
        edit.message = confirmed
        edit.originalText = original?.text ?? ""
        edit.originalMentions = original?.mentions ?? []
        edit.changedRemotely = changedRemotely
        edit.error = error
        if let open = edits[id], open.messageID == messageID {
            // Open again already, and its text holds mine: only what it is compared with changes.
            edit.originalDraft = open.originalDraft
            edits[id] = edit
        } else if edits[id] == nil {
            // What was written in the meantime comes back after this edit.
            edit.originalDraft = drafts[id] ?? Draft()
            edits[id] = edit
            editTokens[id, default: 0] += 1
            drafts[id] = typed
        } else {
            editSync.unsavedEdits[messageID] = typed
            return show(notice: "Couldn't edit message. \(error) Edit it again to get your text back.")
        }
        show(notice: "Couldn't edit message. \(error)")
    }

    /// Text of an edit that has nowhere to go now. It joins what was in the composer before.
    private func keepTyped(_ typed: Draft, after before: Draft, in id: String) {
        var kept = before
        if kept.text.isEmpty {
            kept.text = typed.text
            kept.mentions = typed.mentions
        } else if !typed.text.isEmpty {
            let shift = kept.text.utf16.count + 1
            kept.text += "\n" + typed.text
            kept.mentions += typed.mentions.map {
                var mention = $0
                mention.range.location += shift
                return mention
            }
        }
        drafts[id] = kept.hasNoContent ? nil : kept
    }

    private func loaded(_ messageID: String, in id: String) -> Message? {
        windows[id]?.items.last { $0.message.id == messageID }?.message
    }

    /// Changes the text of a row and leaves its reactions and thread as they are.
    private func setText(of messageID: String, in id: String, html: String, plainText: String, isEdited: Bool) {
        guard let now = loaded(messageID, in: id) else { return }
        applyToWindow(.messageEdited(MessageEdit(
            channelID: id, messageID: messageID, html: html, plainText: plainText,
            isEdited: isEdited, isThread: now.isThread, reactions: now.reactions,
            // Or the card of a link that was just taken out would stay.
            links: LinkPreview.extractLinks(from: html)
        )), in: id)
    }

    /// The site rewrites attribute order and quotes, so compare what would be shown.
    private static func sameHTML(_ a: String, _ b: String) -> Bool {
        a == b || MessageHTML.parse(a) == MessageHTML.parse(b)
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
        guard canDelete(message), !editSync.pendingDeletes.contains(message.id) else { return }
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
        guard !isStopped, canDelete(message), editSync.pendingDeletes.insert(messageID).inserted else { return }
        // Saving an empty text ends here: the edit closes and the draft from before comes back.
        if edits[id]?.messageID == messageID { cancelEdit(in: id) }

        let snapshot = loaded(messageID, in: id) ?? message
        let closedThread = thread?.id == messageID ? thread : nil
        let closedRoot = unmadeThreads[messageID]
        let rows = windows[id]?.items ?? []
        let row = rows.firstIndex { $0.message.id == messageID }
        let neighbours = Set(row.map { row in [row - 1, row + 1].filter(rows.indices.contains).map { rows[$0].message.id } } ?? [])
        // Only the row and the thread go at once. Lists and counts follow the site's word.
        applyToWindow(.messageDeleted(channelID: id, messageID: messageID), in: id)
        if closedThread != nil { closeThread() }

        Task {
            defer { editSync.pendingDeletes.remove(messageID) }
            do {
                try await client.deleteMessages([messageID])
                guard !isStopped else { return }
                editSync.editSaves[messageID] = nil
                forget(messageID, in: id)
            } catch {
                // Gone from `pendingDeletes`: a live event said it is deleted.
                guard !isStopped, editSync.pendingDeletes.contains(messageID) else { return }
                if let error = error as? RavenError, error == .offline || error == .badResponse {
                    do {
                        _ = try await client.message(messageID, channelID: id)
                    } catch RavenError.server(404, _) {
                        return forget(messageID, in: id)
                    } catch {}
                    guard !isStopped, editSync.pendingDeletes.contains(messageID) else { return }
                }
                restoreRow(snapshot, beside: neighbours, in: id)
                if let closedThread, thread == nil {
                    if let closedRoot { holdUnmade(closedRoot) }
                    showThread(closedThread, focus: false)
                }
                show(notice: "Couldn't delete message. \(error.userText)")
            }
        }
    }

    /// Drops a deleted message from everything that shows it.
    private func forget(_ messageID: String, in id: String) {
        applyToWindow(.messageDeleted(channelID: id, messageID: messageID), in: id)
        forgetMention(messageID)
        forgetListed(messageID)
        VoicePlayer.shared.forget(messageID)
        polls[messageID] = nil
        pollNotices[messageID] = nil
        threadList.items.removeAll { $0.id == messageID }
        threadSummaries[messageID] = nil
        unreadThreads[messageID] = nil
        if unmadeThreads.removeValue(forKey: messageID) != nil { windows[messageID] = nil }
        editSync.unsavedEdits[messageID] = nil
        editSync.sentEditHTML[messageID] = nil
        if thread?.id == messageID { closeThread() }
    }

    // MARK: Realtime hooks

    func handleRemoteEdit(_ edit: MessageEdit) {
        let (id, messageID) = (edit.channelID, edit.messageID)
        if edit.isThread { noteThreadExists(messageID) }
        var shown = edit
        var sent = editSync.sentEditHTML[messageID] ?? []
        if let index = sent.firstIndex(where: { Self.sameHTML($0, edit.html) }) {
            // My own edit coming back.
            let isNewest = index == sent.count - 1
            sent.removeFirst(index + 1)
            editSync.sentEditHTML[messageID] = sent.isEmpty ? nil : sent
            editSync.editSaves[messageID]?.confirmed.html = edit.html
            editSync.editSaves[messageID]?.confirmed.plainText = edit.plainText
            editSync.editSaves[messageID]?.confirmed.isEdited = edit.isEdited
            // A newer text of mine is on screen.
            if !isNewest { return }
        } else if let save = editSync.editSaves[messageID], let newest = sent.last, Self.sameHTML(save.confirmed.html, edit.html),
                  let now = loaded(messageID, in: id) {
            // The old text again, with news about reactions or the like: my newer text stays.
            shown.html = newest
            shown.links = LinkPreview.extractLinks(from: newest)
            shown.plainText = now.plainText
            shown.isEdited = now.isEdited
        } else {
            editSync.editSaves[messageID]?.changedElsewhere = true
            editSync.editSaves[messageID]?.confirmed.html = edit.html
            editSync.editSaves[messageID]?.confirmed.plainText = edit.plainText
            editSync.editSaves[messageID]?.confirmed.isEdited = edit.isEdited
            if var active = edits[id], active.messageID == messageID, !Self.sameHTML(active.message.html, edit.html) {
                active.changedRemotely = true
                active.message.html = edit.html
                edits[id] = active
            }
        }
        applyToWindow(.messageEdited(shown), in: id)
    }

    func handleRemoteDelete(channelID: String, messageID: String) {
        editSync.pendingDeletes.remove(messageID)
        editSync.editSaves[messageID]?.deletedElsewhere = true
        if let edit = edits[channelID], edit.messageID == messageID {
            // Keep what was typed, so nothing is lost.
            let typed = drafts[channelID] ?? Draft()
            edits[channelID] = nil
            editTokens[channelID, default: 0] += 1
            keepTyped(typed, after: edit.originalDraft, in: channelID)
            show(notice: "That message was deleted. Your edit is still in the composer.")
        }
        forget(messageID, in: channelID)
    }

    /// Jumps to a quoted message in the same conversation without hanging when it has been deleted.
    func openQuote(_ quote: Message.Quote, in channelID: String) {
        scroll(to: quote.messageID, in: channelID)
    }
}

extension Session.Draft {
    var hasNoContent: Bool { text.isEmpty && replyTo == nil && mentions.isEmpty && files.isEmpty && gif == nil }
}
