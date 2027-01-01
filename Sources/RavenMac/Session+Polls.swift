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

extension Session {
    private static let maxConcurrentPollLoads = 3

    // MARK: Loading & caching

    /// Called when a poll row enters the screen. Loads once, with a small concurrency cap.
    func pollAppeared(_ messageID: String) {
        if case .loaded = polls[messageID] { return }
        if case .failed = polls[messageID] { return }
        if activePollLoads.contains(messageID) || pollLoadQueue.contains(messageID) { return }
        polls[messageID] = .loading
        pollLoadQueue.append(messageID)
        pumpPollLoads()
    }

    /// Re-fetches a poll (on `poll_update`, reconnect, retry, or after a vote/retract/close settles).
    func refreshPoll(_ messageID: String, force: Bool = false) {
        if !force, busyPollIDs.contains(messageID) {
            pendingPollRefreshes.insert(messageID)
            return
        }
        if activePollLoads.contains(messageID) {
            pendingPollRefreshes.insert(messageID)
            return
        }
        pollLoadQueue.removeAll { $0 == messageID }
        pollLoadQueue.insert(messageID, at: 0)
        if polls[messageID] == nil { polls[messageID] = .loading }
        pumpPollLoads()
    }

    func retryPoll(_ messageID: String) {
        pollNotices[messageID] = nil
        polls[messageID] = .loading
        refreshPoll(messageID, force: true)
    }

    /// Re-fetches polls currently on screen after a socket reconnect.
    func refreshVisiblePolls() {
        var ids: Set<String> = []
        for channelID in visibleIDs {
            for item in windows[channelID]?.items ?? [] where item.message.kind == .poll {
                ids.insert(item.message.id)
            }
        }
        if let thread, let root = rootMessage(of: thread), root.kind == .poll {
            ids.insert(root.id)
        }
        for id in ids { refreshPoll(id) }
    }

    func receivePollUpdate(messageID: String) {
        guard polls[messageID] != nil || activePollLoads.contains(messageID) || pollLoadQueue.contains(messageID) else {
            return
        }
        refreshPoll(messageID)
    }

    private func nextPollRevision(for messageID: String) -> Int {
        let next = pollRevisions[messageID, default: 0] + 1
        pollRevisions[messageID] = next
        return next
    }

    private func pumpPollLoads() {
        while !isStopped, activePollLoads.count < Self.maxConcurrentPollLoads, !pollLoadQueue.isEmpty {
            let messageID = pollLoadQueue.removeFirst()
            guard !activePollLoads.contains(messageID) else { continue }
            if busyPollIDs.contains(messageID) {
                pendingPollRefreshes.insert(messageID)
                continue
            }
            activePollLoads.insert(messageID)
            let revision = nextPollRevision(for: messageID)
            Task { await finishPollLoad(messageID, revision: revision) }
        }
    }

    private func finishPollLoad(_ messageID: String, revision: Int) async {
        defer {
            activePollLoads.remove(messageID)
            if !isStopped, pendingPollRefreshes.remove(messageID) != nil {
                if busyPollIDs.contains(messageID) {
                    pendingPollRefreshes.insert(messageID)
                } else {
                    pollLoadQueue.removeAll { $0 == messageID }
                    pollLoadQueue.insert(messageID, at: 0)
                }
            }
            pumpPollLoads()
        }
        do {
            let poll = try await client.poll(messageID: messageID)
            guard !isStopped, pollRevisions[messageID] == revision else { return }
            polls[messageID] = .loaded(poll)
        } catch {
            guard !isStopped, pollRevisions[messageID] == revision else { return }
            // Keep showing a loaded poll if a background refresh fails.
            if case .loaded = polls[messageID] { return }
            polls[messageID] = .failed(error.userText)
        }
    }

    func clearPolls() {
        pollLoadQueue = []
        activePollLoads = []
        pendingPollRefreshes = []
        polls = [:]
        pollNotices = [:]
        busyPollIDs = []
        pollRevisions = [:]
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

    func vote(onPoll messageID: String, optionIDs: [String]) {
        guard case .loaded(let previous) = polls[messageID],
              !previous.isClosed, !previous.hasVoted
        else { return }
        let validIDs = Set(previous.options.map(\.id))
        var seen: Set<String> = []
        var chosen = optionIDs.filter { validIDs.contains($0) && seen.insert($0).inserted }
        if !previous.isMultiChoice { chosen = Array(chosen.prefix(1)) }
        guard !chosen.isEmpty else { return }
        if let limit = previous.maxChoices, chosen.count > limit { return }
        guard busyPollIDs.insert(messageID).inserted else { return }

        pollNotices[messageID] = nil
        let revision = nextPollRevision(for: messageID)
        polls[messageID] = .loaded(Self.applyingVote(chosen, by: me.id, to: previous))

        Task {
            do {
                try await client.vote(messageID: messageID, optionIDs: chosen, isMultiChoice: previous.isMultiChoice)
                busyPollIDs.remove(messageID)
                guard !isStopped else { return }
                pendingPollRefreshes.remove(messageID)
                refreshPoll(messageID, force: true)
            } catch {
                busyPollIDs.remove(messageID)
                guard !isStopped else { return }
                if pollRevisions[messageID] == revision { polls[messageID] = .loaded(previous) }
                pollNotices[messageID] = error.userText
                pendingPollRefreshes.remove(messageID)
                refreshPoll(messageID, force: true)
            }
        }
    }

    func retractVote(onPoll messageID: String) {
        guard case .loaded(let previous) = polls[messageID],
              previous.hasVoted, !previous.isClosed,
              busyPollIDs.insert(messageID).inserted
        else { return }

        pollNotices[messageID] = nil
        let revision = nextPollRevision(for: messageID)
        polls[messageID] = .loaded(Self.removingVote(by: me.id, from: previous))

        Task {
            do {
                try await client.retractVote(pollID: previous.id)
                busyPollIDs.remove(messageID)
                guard !isStopped else { return }
                pendingPollRefreshes.remove(messageID)
                refreshPoll(messageID, force: true)
            } catch {
                busyPollIDs.remove(messageID)
                guard !isStopped else { return }
                if pollRevisions[messageID] == revision { polls[messageID] = .loaded(previous) }
                pollNotices[messageID] = error.userText
                pendingPollRefreshes.remove(messageID)
                refreshPoll(messageID, force: true)
            }
        }
    }

    func confirmClosePoll(_ message: Message) {
        guard canClosePoll(message) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Close this poll?"
        alert.informativeText = "People will no longer be able to vote or retract their vote."
        alert.addButton(withTitle: "Close Poll").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            closePoll(messageID: message.id)
        }
    }

    func closePoll(messageID: String) {
        guard case .loaded(let previous) = polls[messageID],
              previous.ownerID == me.id, !previous.isClosed,
              busyPollIDs.insert(messageID).inserted
        else { return }

        pollNotices[messageID] = nil
        let revision = nextPollRevision(for: messageID)
        var optimistic = previous
        optimistic.isClosed = true
        polls[messageID] = .loaded(optimistic)

        Task {
            do {
                try await client.closePoll(pollID: previous.id)
                busyPollIDs.remove(messageID)
                guard !isStopped else { return }
                pendingPollRefreshes.remove(messageID)
                refreshPoll(messageID, force: true)
            } catch {
                busyPollIDs.remove(messageID)
                guard !isStopped else { return }
                if pollRevisions[messageID] == revision { polls[messageID] = .loaded(previous) }
                pollNotices[messageID] = error.userText
                pendingPollRefreshes.remove(messageID)
                refreshPoll(messageID, force: true)
            }
        }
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
