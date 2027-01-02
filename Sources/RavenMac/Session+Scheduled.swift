import Foundation
import RavenKit

/// Send Later: a draft that the site keeps and sends.
extension Session {
    func loadScheduled() async {
        laterState.scheduledRequest += 1
        let request = laterState.scheduledRequest
        do {
            let found = try await client.scheduledMessages()
            guard !isStopped, request == laterState.scheduledRequest else { return }
            laterState.scheduled = found
            laterState.scheduledLoaded = true
            laterState.scheduledError = nil
        } catch {
            guard !isStopped, request == laterState.scheduledRequest else { return }
            laterState.scheduledError = error.userText
        }
    }

    func scheduled(in channelID: String) -> [ScheduledMessage] { laterState.scheduled.filter { $0.channelID == channelID } }

    /// When Send would work, its files are on the site, and the conversation is there.
    func canSchedule(in id: String) -> Bool {
        canSend(in: id) && unmadeThreads[id] == nil && drafts[id]?.files.allSatisfy { $0.uploaded != nil } == true
    }

    /// The composer's draft, as `send` would send it. It stays when the site refuses.
    func schedule(in id: String, at date: Date, silently: Bool = false) async throws {
        // Said, or the sheet would close as if it had worked.
        guard canSchedule(in: id), let draft = drafts[id] else {
            throw RavenError.server(status: 0, message: "The message can't be sent from here now.")
        }
        stopTyping()
        let (text, mentions) = Mention.trimming(draft.text, mentions: draft.mentions)
        let files = draft.files.compactMap { file in
            file.uploaded.map {
                ScheduledFile(
                    fileURL: $0.fileURL, fileSize: Int64($0.fileSize),
                    width: file.orientedSize.map { Int($0.width) }, height: file.orientedSize.map { Int($0.height) })
            }
        }
        laterState.busyConversations.insert(id)
        defer { laterState.busyConversations.remove(id) }
        try await client.schedule(
            html: Self.messageHTML(text, mentions: mentions, gif: draft.gif), files: files, to: id,
            at: ServerTime.wire(date, in: site.timeZone), replyingTo: draft.replyTo?.id, silently: silently)
        guard !isStopped else { return }
        registerShare(of: draft.gif)
        // Something typed meanwhile is not lost.
        if drafts[id] == draft {
            drafts[id] = nil
            for file in draft.files {
                releaseScopedFile(file.id)
                removeTempFile(file.id)
            }
        }
        show(notice: "Scheduled for \(laterText(date)).")
        await loadScheduled()
    }

    /// A slot of the menu, which may have been open since before it passed.
    func schedule(in id: String, slot date: Date) {
        guard date > .now else { return show(notice: "That time has passed. Choose another one.") }
        Task {
            do {
                try await schedule(in: id, at: date)
            } catch {
                if !isStopped { show(notice: "Couldn't schedule the message. \(error.userText)") }
            }
        }
    }

    func sendNow(_ item: ScheduledMessage) {
        changeScheduled(item, "Couldn't send the message.") { try await self.client.sendScheduledNow(item.id) }
    }

    func deleteScheduled(_ item: ScheduledMessage) {
        changeScheduled(item, "Couldn't delete the message.") { try await self.client.deleteScheduled(item.id) }
    }

    /// One change at a time for each, then the list as the server has it.
    private func changeScheduled(_ item: ScheduledMessage, _ failure: String, _ request: @escaping () async throws -> Void) {
        guard busyIDs.insert(item.id).inserted else { return }
        Task {
            defer { busyIDs.remove(item.id) }
            do {
                try await request()
            } catch {
                if !isStopped { show(notice: "\(failure) \(error.userText)") }
            }
            await loadScheduled()
        }
    }

    /// What a composer can take back without losing anything: words, mentions and the reply. Not files or a GIF.
    private func draftAgain(_ item: ScheduledMessage) -> Draft? {
        guard item.fileNames.isEmpty, item.replyID == nil || item.reply != nil,
              case .editable(let editable) = MessageHTML.inspectForEdit(item.html)
        else { return nil }
        return Draft(text: editable.text, replyTo: item.reply, mentions: editable.mentions)
    }

    /// Edit Text: only into an empty composer of a conversation that can be shown.
    func canEditText(_ item: ScheduledMessage) -> Bool {
        let id = item.channelID
        let draft = drafts[id]
        return (channels[id] != nil || item.parentChannelID.flatMap { channels[$0] } != nil)
            && draft?.isEmpty != false && draft?.replyTo == nil && edits[id] == nil && !mustJoin(id)
            && !laterState.busyConversations.contains(id) && draftAgain(item) != nil
    }

    /// Back into the composer, and off the schedule.
    func editText(_ item: ScheduledMessage) {
        let id = item.channelID
        guard canEditText(item), let draft = draftAgain(item) else { return }
        drafts[id] = draft
        // Until it is off the schedule, or it could go out twice.
        laterState.busyConversations.insert(id)
        open(item)
        Task {
            defer { laterState.busyConversations.remove(id) }
            do {
                // One that went out meanwhile can be deleted too, and must not come back as a draft.
                // ponytail: the server has no "delete if still waiting", so the moment between the two calls stays.
                guard try await client.scheduledMessages().contains(where: { $0.id == item.id }) else {
                    throw RavenError.server(status: 404, message: "It has been sent already.")
                }
                try await client.deleteScheduled(item.id)
                if !isStopped, item.isSilent {
                    show(notice: "It was to go out without notification. Choose that again when you send it.")
                }
            } catch {
                guard !isStopped else { return }
                if drafts[id] == draft { drafts[id] = nil }
                show(notice: "Couldn't take the message back. \(error.userText)")
            }
            await loadScheduled()
        }
    }

    /// The conversation it is going to.
    func open(_ item: ScheduledMessage, focus: Bool = true) {
        let id = item.channelID
        if channels[id] != nil {
            closeThread()
            select(id, focus: focus)
        } else if let parent = item.parentChannelID, channels[parent] != nil {
            select(parent, focus: false)
            showThread(OpenThread(id: id, parentID: parent), focus: focus)
        } else {
            return show(notice: "You don't have access to this channel.")
        }
        openedRow = item.id
    }
}
