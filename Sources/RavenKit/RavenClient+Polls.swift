import Foundation

extension RavenClient {
    /// Creates a poll in a channel, DM, or thread and returns its poll id.
    public func createPoll(
        channelID: String,
        question: String,
        options: [String],
        isMultiChoice: Bool = false,
        isAnonymous: Bool = false
    ) async throws -> String {
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let validOptions = Poll.normalizedOptions(options)
        let body: [String: Any] = [
            "channel_id": channelID,
            "question": trimmedQuestion,
            "options": validOptions.map { ["option": $0] },
            "is_multi_choice": isMultiChoice,
            "is_anonymous": isAnonymous,
        ]
        guard let pollID = try await http.post("raven.api.raven_poll.create_poll", body) as? String, !pollID.isEmpty else {
            throw RavenError.badResponse
        }
        return pollID
    }

    public func poll(messageID: String) async throws -> Poll {
        let reply = try await http.get("raven.api.raven_poll.get_poll", [("message_id", messageID)])
        return try decoded(reply, Poll.init)
    }

    /// Sends one option id for a single-choice poll, or an array for a multi-choice poll.
    public func vote(messageID: String, optionIDs: [String], isMultiChoice: Bool) async throws {
        guard !optionIDs.isEmpty else { return }
        let optionValue: Any = isMultiChoice ? optionIDs : optionIDs[0]
        try await http.post("raven.api.raven_poll.add_vote", ["message_id": messageID, "option_id": optionValue])
    }

    public func retractVote(pollID: String) async throws {
        try await http.post("raven.api.raven_poll.retract_vote", ["poll_id": pollID])
    }

    public func closePoll(pollID: String) async throws {
        try await http.post("raven.api.raven_poll.close_poll", ["poll_id": pollID])
    }
}
