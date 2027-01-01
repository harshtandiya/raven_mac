import Foundation
import RavenKit

/// The message windows: loading, paging and historical slices.
extension Session {
    func items(in channelID: String) -> [TranscriptItem] {
        (windows[channelID]?.items ?? []) + (outbox[channelID] ?? []).map(\.item)
    }

    func evict(_ id: String) {
        markChannelPollsStale(id)
        warmIDs.removeAll { $0 == id }
        windows[id] = nil
        tellConnection { await $0.unsubscribe(from: id) }
    }

    /// Fetches the latest messages, and older pages until they meet what is already there.
    @discardableResult func load(_ id: String, isJump: Bool = false) -> Task<Void, Never> {
        // A thread the server does not have yet: its window is empty and stays so.
        guard unmadeThreads[id] == nil else { return Task {} }
        let isFirstLoad = windows[id]?.isLoaded != true || windows[id]?.hasNewer == true
        let loadID = windows[id, default: ChannelWindow()].beginLoad()
        // ponytail: with more than 90 unread the divider sits at the oldest loaded message.
        let limit = isFirstLoad ? min(max(30, unreadCount(of: id) + 10), 100) : 50
        let task = Task {
            // Subscribe first, or a message that comes in between is missed.
            await connectionWork?.value
            do {
                let page = try await latestPages(in: id, limit: limit) { messages in
                    guard let window = windows[id], window.loadID == loadID else { return true }
                    return window.overlaps(messages)
                }
                guard windows[id]?.loadID == loadID else { return }
                seedPreviews(page.previews)
                windows[id]?.finishLoad(page.messages, hasOlder: page.hasOlder)
                if isJump { jumpToLatestCounts[id, default: 0] += 1 }
                settleSends(in: id, with: page.messages)
                noteAuthors(page.messages)
                requestPreviews(for: page.messages)
                if isFirstLoad { placeDivider(id) }
                // The event that says so may have been missed.
                for message in page.messages where message.isThread { noteThreadExists(message.id) }
            } catch {
                guard windows[id]?.loadID == loadID else { return }
                windows[id]?.failLoad(error.userText)
                if isJump {
                    show(notice: "Couldn't jump to latest. \(error.userText)")
                } else if !isFirstLoad {
                    later("load \(id)", after: .seconds(5)) { if self.visibleIDs.contains(id) { self.load(id) } }
                }
            }
        }
        loadTasks[id] = task
        return task
    }

    /// Refreshes edits, reactions and deletions inside a kept historical slice after reconnect.
    /// All of it or nothing: a part would cut the slice short under the reader.
    func refreshSlice(_ id: String) {
        guard let window = windows[id], window.isLoaded, window.hasNewer,
              let oldest = window.items.first?.message.id,
              let newestPosition = window.items.last?.message.position
        else { return }
        let anchors = window.items.map(\.message.id)
        Task {
            do {
                // Nothing comes from a message the server no longer has: try the next one.
                var page = MessagePage(messages: [], hasOlder: false)
                for anchor in anchors {
                    page = try await client.messages(in: id, after: anchor, includeFrom: true, limit: 100)
                    if !page.messages.isEmpty || isStopped { break }
                }
                var messages = page.messages
                var previews = page.previews
                while page.hasNewer, let last = messages.last, last.position < newestPosition {
                    page = try await client.messages(in: id, after: last.id, limit: 100)
                    guard !page.messages.isEmpty else { return }
                    messages += page.messages
                    previews.merge(page.previews) { current, incoming in current ?? incoming }
                }
                guard !isStopped, windows[id]?.hasNewer == true else { return }
                seedPreviews(previews)
                windows[id]?.applyRefreshedSlice(
                    MessagePage(messages: messages, hasOlder: false), oldestID: oldest, newestPosition: newestPosition)
                noteAuthors(messages)
                requestPreviews(for: messages)
            } catch {
                // Keep the slice on screen; the next reconnect or scroll will retry.
            }
        }
    }

    /// Returns when the latest load of the conversation is done.
    func waitForLoad(_ id: String) async { await loadTasks[id]?.value }

    func latestPages(in id: String, limit: Int, until isEnough: ([Message]) -> Bool) async throws -> MessagePage {
        var page = try await client.messages(in: id, limit: limit)
        var previews = page.previews
        for _ in 1..<Self.pageLimit {
            guard page.hasOlder, let oldest = page.messages.first, !isEnough(page.messages) else { break }
            let older = try await client.messages(in: id, before: oldest.id, limit: limit)
            guard !older.messages.isEmpty else { break }
            previews.merge(older.previews) { current, incoming in current ?? incoming }
            page = MessagePage(messages: older.messages + page.messages, hasOlder: older.hasOlder, previews: previews)
        }
        return page
    }

    /// Returns the running load, or nil when there is nothing older to fetch.
    @discardableResult func loadOlder(in id: String) -> Task<Void, Never>? {
        guard let window = windows[id], window.isLoaded, window.hasOlder else { return nil }
        if window.isLoadingOlder { return olderTasks[id] }
        guard var anchor = window.items.first?.message.id else { return nil }
        windows[id]?.isLoadingOlder = true
        let task = Task {
            do {
                var page = try await client.messages(in: id, before: anchor, limit: 50)
                // Also empty when the anchor was deleted while we were offline. Then its neighbour does not find it either.
                while page.messages.isEmpty, let next = windows[id]?.items.dropFirst().first?.message.id {
                    page = try await client.messages(in: id, before: next, limit: 50)
                    if page.messages.contains(where: { $0.id == anchor }) {
                        page = MessagePage(messages: [], hasOlder: false)
                        break
                    }
                    windows[id]?.apply(.messageDeleted(channelID: id, messageID: anchor))
                    anchor = next
                }
                seedPreviews(page.previews)
                windows[id]?.prepend(page, before: anchor)
                noteAuthors(page.messages)
                requestPreviews(for: page.messages)
            } catch {
                // Still near the top, the transcript would ask again at once.
                try? await Task.sleep(for: .seconds(3))
            }
            windows[id]?.isLoadingOlder = false
        }
        olderTasks[id] = task
        return task
    }

    /// Returns the running load, or nil when there is nothing newer to fetch.
    @discardableResult func loadNewer(in id: String) -> Task<Void, Never>? {
        guard let window = windows[id], window.isLoaded, window.hasNewer else { return nil }
        if window.isLoadingNewer { return newerTasks[id] }
        guard var anchor = window.items.last?.message.id else { return nil }
        windows[id]?.isLoadingNewer = true
        let task = Task {
            do {
                var page = try await client.messages(in: id, after: anchor, limit: 50)
                // Also empty when the anchor was deleted, or when the server's tie check reported has_new_messages on the last row.
                while page.messages.isEmpty, let previous = windows[id]?.items.dropLast().last?.message.id {
                    let check = try await client.messages(in: id, after: previous, limit: 50)
                    if check.messages.contains(where: { $0.id == anchor }) {
                        page = MessagePage(messages: [], hasOlder: false, hasNewer: false)
                        break
                    }
                    windows[id]?.apply(.messageDeleted(channelID: id, messageID: anchor))
                    anchor = previous
                    page = check
                }
                seedPreviews(page.previews)
                windows[id]?.append(page, after: anchor)
                noteAuthors(page.messages)
                requestPreviews(for: page.messages)
            } catch {
                // Still near the bottom, the transcript would ask again at once.
                try? await Task.sleep(for: .seconds(3))
            }
            windows[id]?.isLoadingNewer = false
        }
        newerTasks[id] = task
        return task
    }

    /// Leaves a historical slice and jumps back to the present.
    func jumpToLatest(in id: String) {
        reveal = nil
        wantedReveal = nil
        if windows[id]?.hasNewer == true {
            load(id, isJump: true)
        } else {
            jumpToLatestCounts[id, default: 0] += 1
        }
    }

    /// Replaces the channel window with a historical slice centered on an older message.
    func replaceWindow(_ page: MessagePage, in id: String) {
        if windows[id] == nil { windows[id] = ChannelWindow() }
        seedPreviews(page.previews)
        windows[id]?.replaceAround(page)
        noteAuthors(page.messages)
        requestPreviews(for: page.messages)
    }

    /// A subscription takes a moment to start and has no confirmation, so a live message can be missed.
    func catchUp(_ id: String, to createdAt: String) {
        guard warmIDs.contains(id) else { return }
        later("catch up \(id)", after: .seconds(2)) {
            guard let window = self.windows[id], window.isLoaded, !window.hasNewer, window.newestAt < createdAt else { return }
            let now = ContinuousClock.now
            if let last = self.lastCatchUp[id], now - last < .seconds(10) { return }
            self.lastCatchUp[id] = now
            self.tellConnection {
                await $0.unsubscribe(from: id)
                await $0.subscribe(to: id)
            }
            self.load(id)
        }
    }

    func receive(_ message: Message) {
        let id = message.channelID
        noteAuthors([message])
        if message.authorID == me.id, sendingIDs.contains(id) {
            heldEchoes[id, default: []].append(message)
            return
        }
        guard windows[id] != nil else { return }
        windows[id]?.apply(.messageCreated(message))
        requestPreviews(for: [message])
        if message.authorID == me.id {
            settleSends(in: id, with: [message])
        } else if visibleIDs.contains(id), !isWindowActive, dividerCanMove.remove(id) != nil {
            firstUnreadIDs[id] = message.id
        }
    }

    /// A colleague who joined after the start.
    private func noteAuthors(_ messages: [Message]) {
        let missing = Set(messages.map(\.authorID)).filter { users[$0] == nil }.subtracting(unknownIDs)
        guard !missing.isEmpty else { return }
        unknownIDs.formUnion(missing)
        Task {
            guard let list = try? await client.users(), !isStopped else { return }
            users = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            // Refreshes the names of DMs.
            setChannels(Array(channels.values))
        }
    }
}
