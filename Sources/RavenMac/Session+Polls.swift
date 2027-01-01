import AppKit
import Foundation
import RavenKit

/// The live state of a poll message, shared by every view showing that message.
enum PollState: Sendable, Hashable {
    case loading
    case loaded(Poll)
    case failed(String)

    var poll: Poll? {
        if case .loaded(let poll) = self { poll } else { nil }
    }
}

/// Which polls wait, load or are out of date. Nothing draws from it.
final class PollQueue {
    var pollRevisions: [String: Int] = [:]
    var pollLoadQueue: [String] = []
    var activePollLoads: Set<String> = []
    var pendingPollRefreshes: Set<String> = []
    var stalePollIDs: Set<String> = []
    var pendingPollExpectations: [String: (Poll) -> Bool] = [:]
}

extension Session {
    private static let maxConcurrentPollLoads = 3

    // MARK: Loading & caching

    /// Called when a poll row enters the screen. Loads once, and refetches if stale or previously failed.
    func pollAppeared(_ messageID: String) {
        if case .loaded = polls[messageID], !pollQueue.stalePollIDs.contains(messageID) { return }
        if pollQueue.activePollLoads.contains(messageID) || pollQueue.pollLoadQueue.contains(messageID) { return }
        if polls[messageID] == nil || polls[messageID]?.poll == nil { polls[messageID] = .loading }
        pollQueue.pollLoadQueue.append(messageID)
        pumpPollLoads()
    }

    /// Re-fetches a poll (on visible `poll_update`, reconnect, retry, or after a vote/retract/close settles).
    func refreshPoll(_ messageID: String, force: Bool = false) {
        pollQueue.stalePollIDs.insert(messageID)
        if !force, busyPollIDs.contains(messageID) {
            pollQueue.pendingPollRefreshes.insert(messageID)
            return
        }
        if pollQueue.activePollLoads.contains(messageID) {
            pollQueue.pendingPollRefreshes.insert(messageID)
            return
        }
        pollQueue.pollLoadQueue.removeAll { $0 == messageID }
        pollQueue.pollLoadQueue.insert(messageID, at: 0)
        if polls[messageID] == nil { polls[messageID] = .loading }
        pumpPollLoads()
    }

    func retryPoll(_ messageID: String) {
        pollNotices[messageID] = nil
        polls[messageID] = .loading
        refreshPoll(messageID, force: true)
    }

    private func isPollVisible(_ messageID: String, in channelID: String? = nil) -> Bool {
        if let channelID, visibleIDs.contains(channelID) { return true }
        for visible in visibleIDs {
            if windows[visible]?.items.contains(where: { $0.message.id == messageID }) == true { return true }
        }
        return thread?.id == messageID
    }

    /// Marks every cached poll stale on reconnect and refetches only the ones currently visible.
    func refreshVisiblePolls() {
        pollQueue.stalePollIDs.formUnion(polls.keys)
        var visible: Set<String> = []
        for channelID in visibleIDs {
            for item in windows[channelID]?.items ?? [] where item.message.kind == .poll {
                visible.insert(item.message.id)
            }
        }
        if let thread, let root = rootMessage(of: thread), root.kind == .poll {
            visible.insert(root.id)
        }
        for id in visible { refreshPoll(id) }
    }

    /// Marks cached polls belonging to an evicted channel stale so reopening refetches them.
    func markChannelPollsStale(_ channelID: String) {
        guard let window = windows[channelID] else { return }
        for item in window.items where item.message.kind == .poll {
            if polls[item.message.id] != nil { pollQueue.stalePollIDs.insert(item.message.id) }
        }
    }

    func receivePollUpdate(channelID: String, messageID: String) {
        guard polls[messageID] != nil || pollQueue.activePollLoads.contains(messageID) || pollQueue.pollLoadQueue.contains(messageID) else {
            return
        }
        if isPollVisible(messageID, in: channelID) {
            refreshPoll(messageID)
        } else {
            pollQueue.stalePollIDs.insert(messageID)
        }
    }

    private func nextPollRevision(for messageID: String) -> Int {
        let next = pollQueue.pollRevisions[messageID, default: 0] + 1
        pollQueue.pollRevisions[messageID] = next
        return next
    }

    private func pumpPollLoads() {
        while !isStopped, pollQueue.activePollLoads.count < Self.maxConcurrentPollLoads, !pollQueue.pollLoadQueue.isEmpty {
            let messageID = pollQueue.pollLoadQueue.removeFirst()
            guard !pollQueue.activePollLoads.contains(messageID) else { continue }
            if busyPollIDs.contains(messageID) {
                pollQueue.pendingPollRefreshes.insert(messageID)
                continue
            }
            pollQueue.activePollLoads.insert(messageID)
            // Cleared as the fetch goes out, so that an update which comes while it is out marks it again.
            pollQueue.stalePollIDs.remove(messageID)
            let revision = nextPollRevision(for: messageID)
            Task { await finishPollLoad(messageID, revision: revision) }
        }
    }

    private func finishPollLoad(_ messageID: String, revision: Int) async {
        defer {
            pollQueue.activePollLoads.remove(messageID)
            if !isStopped, pollQueue.pendingPollRefreshes.remove(messageID) != nil {
                if busyPollIDs.contains(messageID) {
                    pollQueue.pendingPollRefreshes.insert(messageID)
                } else {
                    pollQueue.pollLoadQueue.removeAll { $0 == messageID }
                    pollQueue.pollLoadQueue.insert(messageID, at: 0)
                }
            }
            pumpPollLoads()
        }
        do {
            let poll = try await client.poll(messageID: messageID)
            guard !isStopped, pollQueue.pollRevisions[messageID] == revision else { return }
            polls[messageID] = .loaded(poll)
            // If a lost mutation actually landed on the server, drop its stale error notice.
            if let matches = pollQueue.pendingPollExpectations.removeValue(forKey: messageID), matches(poll) {
                pollNotices[messageID] = nil
            }
        } catch {
            guard !isStopped, pollQueue.pollRevisions[messageID] == revision else { return }
            pollQueue.pendingPollExpectations.removeValue(forKey: messageID)
            // Keep showing a loaded poll if a background refresh fails.
            if case .loaded = polls[messageID] {
                pollQueue.stalePollIDs.insert(messageID)
                return
            }
            polls[messageID] = .failed(error.userText)
        }
    }

    func clearPolls() {
        pollQueue.pollLoadQueue = []
        pollQueue.activePollLoads = []
        pollQueue.pendingPollRefreshes = []
        pollQueue.stalePollIDs = []
        pollQueue.pendingPollExpectations = [:]
        polls = [:]
        pollNotices = [:]
        busyPollIDs = []
        pollQueue.pollRevisions = [:]
    }

    // MARK: Permissions & menu decisions

    func canVoteOnPoll(in channelID: String) -> Bool { !mustJoin(channelID) }

    func canRetractVote(on message: Message) -> Bool {
        guard message.kind == .poll, canVoteOnPoll(in: message.channelID),
              let poll = polls[message.id]?.poll
        else { return false }
        return poll.hasVoted && !poll.isClosed
    }

    func canClosePoll(_ message: Message) -> Bool {
        guard message.kind == .poll, let poll = polls[message.id]?.poll else { return false }
        return poll.ownerID == me.id && !poll.isClosed
    }

    func dismissPollNotice(_ messageID: String) {
        pollNotices[messageID] = nil
    }

    // MARK: Mutations (optimistic with rollback & truth refresh)

    private func mutatePoll(
        _ messageID: String,
        allow: (Poll) -> Bool,
        optimistic: (Poll) -> Poll,
        expected: @escaping (Poll) -> Bool,
        request: @escaping (Poll) async throws -> Void
    ) {
        guard case .loaded(let previous) = polls[messageID],
              allow(previous),
              busyPollIDs.insert(messageID).inserted
        else { return }

        pollNotices[messageID] = nil
        pollQueue.pendingPollExpectations[messageID] = nil
        let revision = nextPollRevision(for: messageID)
        polls[messageID] = .loaded(optimistic(previous))

        Task {
            do {
                try await request(previous)
                busyPollIDs.remove(messageID)
                guard !isStopped else { return }
                pollQueue.pendingPollRefreshes.remove(messageID)
                refreshPoll(messageID, force: true)
            } catch {
                busyPollIDs.remove(messageID)
                guard !isStopped else { return }
                if pollQueue.pollRevisions[messageID] == revision { polls[messageID] = .loaded(previous) }
                pollNotices[messageID] = error.userText
                pollQueue.pendingPollExpectations[messageID] = expected
                pollQueue.pendingPollRefreshes.remove(messageID)
                refreshPoll(messageID, force: true)
            }
        }
    }

    func vote(onPoll messageID: String, optionIDs: [String]) {
        guard case .loaded(let current) = polls[messageID] else { return }
        let validIDs = Set(current.options.map(\.id))
        var seen: Set<String> = []
        var chosen = optionIDs.filter { validIDs.contains($0) && seen.insert($0).inserted }
        if !current.isMultiChoice { chosen = Array(chosen.prefix(1)) }
        guard !chosen.isEmpty else { return }
        if let limit = current.maxChoices, chosen.count > limit { return }
        let expectedIDs = Set(chosen)
        mutatePoll(
            messageID,
            allow: { !$0.isClosed && !$0.hasVoted },
            optimistic: { Self.applyingVote(chosen, by: me.id, to: $0) },
            expected: { $0.myVoteIDs == expectedIDs },
            request: { try await self.client.vote(messageID: messageID, optionIDs: chosen, isMultiChoice: $0.isMultiChoice) }
        )
    }

    func retractVote(onPoll messageID: String) {
        mutatePoll(
            messageID,
            allow: { $0.hasVoted && !$0.isClosed },
            optimistic: { Self.removingVote(by: me.id, from: $0) },
            expected: { !$0.hasVoted },
            request: { try await self.client.retractVote(pollID: $0.id) }
        )
    }

    static func makeClosePollAlert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Close this poll?"
        alert.informativeText = "People will no longer be able to vote or retract their vote."
        let close = alert.addButton(withTitle: "Close Poll")
        close.hasDestructiveAction = true
        // Return must never close the poll by accident.
        close.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\u{1b}"
        return alert
    }

    func confirmClosePoll(_ message: Message) {
        guard canClosePoll(message) else { return }
        if Self.makeClosePollAlert().runModal() == .alertFirstButtonReturn {
            closePoll(messageID: message.id)
        }
    }

    func closePoll(messageID: String) {
        mutatePoll(
            messageID,
            allow: { $0.ownerID == me.id && !$0.isClosed },
            optimistic: { var next = $0; next.isClosed = true; return next },
            expected: { $0.isClosed },
            request: { try await self.client.closePoll(pollID: $0.id) }
        )
    }

    static func applyingVote(_ optionIDs: [String], by userID: String, to poll: Poll) -> Poll {
        var next = poll
        let chosen = Set(optionIDs)
        next.myVoteIDs = chosen
        next.totalVotes = poll.totalVotes + 1
        for index in next.options.indices where chosen.contains(next.options[index].id) {
            next.options[index].votes += 1
        }
        if !next.isAnonymous {
            for optionID in chosen {
                var voters = next.votesByOption[optionID] ?? []
                if !voters.contains(userID) { voters.append(userID) }
                next.votesByOption[optionID] = voters
            }
        }
        return next
    }

    static func removingVote(by userID: String, from poll: Poll) -> Poll {
        var next = poll
        let removed = poll.myVoteIDs
        next.myVoteIDs = []
        next.totalVotes = max(0, poll.totalVotes - 1)
        for index in next.options.indices where removed.contains(next.options[index].id) {
            next.options[index].votes = max(0, next.options[index].votes - 1)
        }
        if !next.isAnonymous {
            for optionID in removed {
                let remaining = (next.votesByOption[optionID] ?? []).filter { $0 != userID }
                next.votesByOption[optionID] = remaining.isEmpty ? nil : remaining
            }
        }
        return next
    }
}
