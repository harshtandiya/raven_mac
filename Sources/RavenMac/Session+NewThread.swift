import RavenKit

/// A thread opened on a message that has none. It is only here until the first send to it, and until then the server
/// is neither asked nor told anything about its id.
extension Session {
    /// "Reply in Thread" and a double click: the thread of the message, made or not.
    func replyInThread(on message: Message) {
        guard canCreateThread(in: message.channelID) else { return }
        // On screen already: it stays as it is.
        if !message.isThread, thread?.id != message.id { holdUnmade(message) }
        openThread(message)
    }

    /// An empty, loaded window for a thread that is still to be made.
    func holdUnmade(_ root: Message) {
        let id = root.id
        if unmadeThreads[id] == nil {
            // Whatever is left of an earlier thread on this message is gone with it.
            evict(id)
            threadSummaries[id] = nil
            requestedSummaries.remove(id)
            unmadeThreads[id] = root
        }
        if windows[id] == nil {
            var window = ChannelWindow()
            _ = window.beginLoad()
            window.finishLoad([], hasOlder: false)
            windows[id] = window
        }
    }

    /// Left, with nothing on its way or waiting: as if it had never been opened. The draft stays.
    func dropUnmade(_ id: String) {
        guard thread?.id != id, threadMakers[id] == nil, outbox[id]?.isEmpty != false,
              unmadeThreads.removeValue(forKey: id) != nil else { return }
        windows[id] = nil
    }

    /// Makes the thread on the server, if it is still only here. A second caller waits for the first one's answer.
    func makeThread(_ id: String) async throws {
        guard let root = unmadeThreads[id] else { return }
        if let running = threadMakers[id] { return try await running.value }
        let task = Task {
            defer {
                threadMakers[id] = nil
                dropUnmade(id)
            }
            do {
                _ = try await client.createThread(on: id)
                // I am in it: no Join bar while the server's list is on its way.
                threadSummaries[id] = ThreadSummary(memberIDs: [me.id], replyCount: 0)
            } catch {
                // Someone else was first, or the answer to an earlier try got lost. A channel answers 417 and a DM 409,
                // so the message is asked.
                guard (try? await client.message(id, channelID: root.channelID))?.isThread == true else { throw error }
                try await client.join(id)
            }
            guard !isStopped else { throw CancellationError() }
            becomeThread(id)
        }
        threadMakers[id] = task
        try await task.value
    }

    /// Someone else made it. A send of mine on its way finds that out by itself, and joins.
    func noteThreadExists(_ id: String) {
        guard unmadeThreads[id] != nil, threadMakers[id] == nil,
              outbox[id]?.contains(where: { $0.item.state == .sending }) != true else { return }
        becomeThread(id)
        load(id)
    }

    /// It is on the server now, and goes on like any other thread. The caller loads it.
    private func becomeThread(_ id: String) {
        guard let root = unmadeThreads.removeValue(forKey: id) else { return }
        markThread(id, in: root.channelID)
        if thread?.id == id { thread?.root?.isThread = true }
        loadSummary(id)
        keepWarm(id)
        tellConnection { await $0.subscribe(to: id) }
        viewChanged()
    }

    /// Without the thread, nothing that waits for it can go. False when the failure was another one.
    func failUnmade(_ id: String, _ reason: String) -> Bool {
        guard unmadeThreads[id] != nil else { return false }
        outbox[id] = outbox[id]?.map { pending in
            var pending = pending
            if pending.item.state == .sending { pending.item.state = .failed(reason) }
            return pending
        }
        return true
    }
}
