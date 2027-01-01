import RavenKit

/// Notifications, saved messages, and going to one message.
extension Session {
    func refreshNotifications() {
        later("notifications", after: .seconds(1)) { self.notificationList.reload() }
    }

    func open(_ item: NotificationItem, focus: Bool = true) {
        markListedRead([item.messageID])
        markMentionsRead([item.messageID])
        forgetMention(item.messageID)
        openConversation(item.channelID, parent: item.parentChannelID, at: item.messageID, focus: focus)
        openedRow = item.id
    }

    func open(_ item: SavedItem, focus: Bool = true) {
        openConversation(item.message.channelID, parent: item.parentChannelID, at: item.message.id, focus: focus)
        openedRow = item.id
    }

    func markAllNotificationsRead() {
        Task {
            do {
                try await client.markAllNotificationsRead()
                guard !isStopped else { return }
                markListedRead(Set(notificationList.items.map(\.messageID)))
                mentions = [:]
                notificationList.reload()
            } catch {
                show(notice: "Couldn't mark them as read. \(error.userText)")
            }
        }
    }

    func markListedRead(_ messageIDs: Set<String>) {
        for index in notificationList.items.indices where messageIDs.contains(notificationList.items[index].messageID) {
            notificationList.items[index].isRead = true
        }
    }

    /// A deleted message leaves the lists too.
    func forgetListed(_ messageID: String) {
        notificationList.items.removeAll { $0.messageID == messageID }
        savedList.items.removeAll { $0.id == messageID }
    }

    /// Shows the conversation in column 3, the area unchanged, and scrolls to the message.
    func openConversation(_ id: String, parent: String?, at messageID: String, focus: Bool) {
        let parent = channels[id] == nil ? parent ?? parentID(ofThread: id) : nil
        if channels[id] != nil {
            // A thread beside it has nothing to do with this message, unless it hangs on it.
            if thread?.id != messageID { closeThread() }
            select(id, focus: focus)
        } else if let parent, channels[parent] != nil {
            select(parent, focus: false)
            showThread(OpenThread(id: id, parentID: parent), focus: focus)
        } else {
            selectedConversationGivesWay()
            showThread(OpenThread(id: id, parentID: parent), focus: focus)
        }
        scroll(to: messageID, in: id)
    }

    /// Loads older pages until the message is there, up to the page limit; for messages further back, loads around it.
    func scroll(to messageID: String, in id: String) {
        wantedReveal = messageID
        reveal = nil
        keepSlice(id)
        let isLoaded = { self.windows[id]?.items.contains { $0.message.id == messageID } == true }
        let showIt = {
            self.revealCount += 1
            self.reveal = (messageID, self.revealCount)
        }
        // Loaded already: at once, or the newest message shows first and counts as read.
        if isLoaded() { return showIt() }
        Task {
            await waitForLoad(id)
            guard !isStopped, wantedReveal == messageID, visibleIDs.contains(id) else { return }
            if isLoaded() { return showIt() }
            do {
                let page = try await client.messages(in: id, around: messageID, limit: 50)
                guard !isStopped, wantedReveal == messageID, visibleIDs.contains(id) else { return }
                guard page.messages.contains(where: { $0.id == messageID }) else {
                    let channel = channels[id] ?? parentID(ofThread: id).flatMap { channels[$0] }
                    let url = channel.map { client.webURL(channel: $0, messageID: channels[id] == nil ? id : messageID) }
                    return show(notice: "That message was deleted or isn't available.", url: url)
                }
                replaceWindow(page, in: id)
                showIt()
            } catch {
                guard !isStopped, wantedReveal == messageID, visibleIDs.contains(id) else { return }
                let channel = channels[id] ?? parentID(ofThread: id).flatMap { channels[$0] }
                let url = channel.map { client.webURL(channel: $0, messageID: channels[id] == nil ? id : messageID) }
                show(notice: "Couldn't load that message. \(error.userText)", url: url)
            }
        }
    }
}
