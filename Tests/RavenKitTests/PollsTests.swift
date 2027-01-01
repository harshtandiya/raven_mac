import Foundation
import Testing
@testable import RavenKit

struct PollsTests {
    private func client(_ host: String, _ handler: @escaping StubProtocol.Handler) -> RavenClient {
        StubProtocol.answer(host, handler)
        let credentials = Credentials(siteURL: URL(string: "https://\(host)")!, apiKey: "key", apiSecret: "s")
        return RavenClient(credentials: credentials, session: StubProtocol.session)
    }

    private func replying(_ host: String, _ message: String, status: Int = 200) -> RavenClient {
        client(host) { _ in .init(status: status, body: #"{"message": \#(message)}"#) }
    }

    private func calls(_ host: String) -> [(method: String, query: [String: String], body: NSDictionary?)] {
        StubProtocol.seen(host).map { seen in
            let url = URLComponents(string: seen.url)!
            let query = Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            let body = try? JSONSerialization.jsonObject(with: Data(seen.body.utf8)) as? NSDictionary
            return (url.path.replacingOccurrences(of: "/api/method/", with: ""), query, body)
        }
    }

    @Test func decodingPollSortsOptionsAndStripsAnonymousVoters() async throws {
        let client = replying("poll-decode.test", #"""
            {
              "poll": {
                "name": "p1", "owner": "alice@example.com", "question": "Lunch?",
                "is_anonymous": 0, "is_multi_choice": 1, "max_choices": 2,
                "is_disabled": 0, "end_date": "2027-02-01 12:00:00", "total_votes": 2,
                "options": [
                  {"name": "o2", "option": "Alpha", "votes": 1, "idx": 2},
                  {"name": "o1", "option": "Alpha", "votes": 2, "idx": 1},
                  {"name": "o3", "option": "Beta", "votes": -5, "idx": 3}
                ]
              },
              "current_user_votes": [{"option": "o1", "name": "vs1"}],
              "votes": {"o1": ["alice@example.com", "bob@example.com"], "o2": ["bob@example.com"], "o3": [123, ""]}
            }
            """#)
        let poll = try await client.poll(messageID: "m+1")
        #expect(calls("poll-decode.test")[0].query == ["message_id": "m+1"])
        #expect(poll.id == "p1")
        #expect(poll.ownerID == "alice@example.com")
        #expect(poll.question == "Lunch?")
        #expect(!poll.isAnonymous && poll.isMultiChoice && poll.maxChoices == 2 && !poll.isClosed)
        #expect(poll.endDate == "2027-02-01 12:00:00")
        #expect(poll.totalVotes == 2)
        #expect(poll.options.map(\.id) == ["o1", "o2", "o3"])
        #expect(poll.options.map(\.text) == ["Alpha", "Alpha", "Beta"])
        #expect(poll.options.map(\.votes) == [2, 1, 0])
        #expect(poll.myVoteIDs == ["o1"])
        #expect(poll.voters(for: "o1") == ["alice@example.com", "bob@example.com"])
        #expect(poll.voters(for: "o3").isEmpty)

        // Even if a hostile or broken server sends votes on an anonymous poll, drop them.
        let anonClient = replying("poll-anon.test", #"""
            {
              "poll": {
                "name": "p2", "owner": "alice@example.com", "question": "Secret?",
                "is_anonymous": 1, "is_multi_choice": 0, "max_choices": 0,
                "is_disabled": 1, "end_date": null, "total_votes": 1,
                "options": [{"name": "a", "option": "Yes", "votes": 1, "idx": 1}, {"name": "b", "option": "No", "votes": 0, "idx": 2}]
              },
              "current_user_votes": [],
              "votes": {"a": ["leaked@example.com"]}
            }
            """#)
        let anon = try await anonClient.poll(messageID: "m2")
        #expect(anon.isAnonymous && anon.isClosed && anon.maxChoices == nil)
        #expect(anon.votesByOption.isEmpty)
        #expect(anon.voters(for: "a").isEmpty)
        #expect(anon.endDate == nil)
    }

    @Test func decodingHostileOrMalformedPollFailsCleanly() async throws {
        for (index, payload) in [
            "{}",
            #"{"poll": {"name": "p1", "options": []}}"#,
            #"{"poll": {"options": [{"name": "o1", "option": "A"}]}}"#,
            "null",
        ].enumerated() {
            let client = replying("poll-bad-\(index).test", payload)
            await #expect(throws: RavenError.badResponse) {
                try await client.poll(messageID: "m1")
            }
        }
    }

    @Test func pollRequestsSendExpectedBodies() async throws {
        let create = replying("poll-create.test", #""poll-99""#)
        let id = try await create.createPoll(
            channelID: "ch1", question: "  Lunch?  ", options: ["  Pizza ", "", "Tacos"],
            isMultiChoice: true, isAnonymous: true)
        #expect(id == "poll-99")
        let createCall = try #require(calls("poll-create.test").first)
        #expect(createCall.method == "raven.api.raven_poll.create_poll")
        #expect(createCall.body?["channel_id"] as? String == "ch1")
        #expect(createCall.body?["question"] as? String == "Lunch?")
        #expect(createCall.body?["is_multi_choice"] as? Bool == true)
        #expect(createCall.body?["is_anonymous"] as? Bool == true)
        let opts = createCall.body?["options"] as? [[String: String]]
        #expect(opts == [["option": "Pizza"], ["option": "Tacos"]])

        let singleVote = replying("poll-vote-single.test", #""Vote added successfully.""#)
        try await singleVote.vote(messageID: "m1", optionIDs: ["o1", "o2"], isMultiChoice: false)
        #expect(calls("poll-vote-single.test")[0].method == "raven.api.raven_poll.add_vote")
        #expect(calls("poll-vote-single.test")[0].body?["option_id"] as? String == "o1")

        let multiVote = replying("poll-vote-multi.test", #""Vote added successfully.""#)
        try await multiVote.vote(messageID: "m1", optionIDs: ["o1", "o2"], isMultiChoice: true)
        #expect(calls("poll-vote-multi.test")[0].body?["option_id"] as? [String] == ["o1", "o2"])

        let retract = replying("poll-retract.test", "null")
        try await retract.retractVote(pollID: "p1")
        #expect(calls("poll-retract.test")[0].method == "raven.api.raven_poll.retract_vote")
        #expect(calls("poll-retract.test")[0].body == ["poll_id": "p1"])

        let close = replying("poll-close.test", #""Poll closed successfully.""#)
        try await close.closePoll(pollID: "p1")
        #expect(calls("poll-close.test")[0].method == "raven.api.raven_poll.close_poll")
        #expect(calls("poll-close.test")[0].body == ["poll_id": "p1"])
    }

    @Test func sharesHandleZeroOneMultiThousandAndOverflow() {
        let zero = Poll(id: "p", ownerID: "a", question: "Q", totalVotes: 0, options: [PollOption(id: "1", text: "A", votes: 0)])
        #expect(zero.share(of: zero.options[0]) == 0 && zero.percent(of: zero.options[0]) == 0)
        #expect(!zero.share(of: zero.options[0]).isNaN)

        let one = Poll(id: "p", ownerID: "a", question: "Q", totalVotes: 1, options: [
            PollOption(id: "1", text: "A", votes: 1), PollOption(id: "2", text: "B", votes: 0),
        ])
        #expect(one.percent(of: one.options[0]) == 100 && one.percent(of: one.options[1]) == 0)

        // Multi-choice: 3 unique voters, choices sum to 7 -> shares add up to >100%, each option <= 100%.
        let multi = Poll(id: "p", ownerID: "a", question: "Q", isMultiChoice: true, totalVotes: 3, options: [
            PollOption(id: "1", text: "A", votes: 3),
            PollOption(id: "2", text: "B", votes: 2),
            PollOption(id: "3", text: "C", votes: 2),
        ])
        #expect(multi.options.map { multi.percent(of: $0) } == [100, 67, 67])
        #expect(multi.options.allSatisfy { multi.percent(of: $0) <= 100 })

        let thousand = Poll(id: "p", ownerID: "a", question: "Q", totalVotes: 1000, options: [
            PollOption(id: "1", text: "A", votes: 1000), PollOption(id: "2", text: "B", votes: 333),
        ])
        #expect(thousand.percent(of: thousand.options[0]) == 100 && thousand.percent(of: thousand.options[1]) == 33)

        // Even inconsistent data (option votes > total_votes) clamps at 100%, never 101%.
        let overflow = Poll(id: "p", ownerID: "a", question: "Q", totalVotes: 2, options: [
            PollOption(id: "1", text: "A", votes: 5),
        ])
        #expect(overflow.percent(of: overflow.options[0]) == 100)
    }

    @Test func contentParsingAndPreviews() {
        let parsed = Poll.parseContent("Lunch?\n1. Pizza\n2. 2027 plan\n3. Tacos\n")
        #expect(parsed.question == "Lunch?")
        #expect(parsed.options == ["Pizza", "2027 plan", "Tacos"])
        #expect(Poll.preview(from: "Lunch?\n1. Pizza\n2. Tacos\n") == "Poll: Lunch?")
        #expect(Poll.preview(from: "  \n  ") == "Poll")
        #expect(Poll.preview(from: nil) == "Poll")

        // Message.preview uses Poll: <question> for quotes, channel lists, and notifications.
        let quoteRow = WireObject([
            "name": "m2", "channel_id": "c1", "owner": "alice", "creation": "2027-01-01 10:00:00",
            "linked_message": "m1",
            "replied_message_details": [
                "owner": "bob", "message_type": "Poll", "content": "Lunch?\n1. Pizza\n2. Tacos\n",
            ],
        ])!
        let message = Message(quoteRow)
        #expect(message?.quote?.preview == "Poll: Lunch?")

        let notifRow = WireObject([
            "name": "n1", "notification_type": "mention", "message_id": "m1", "channel_id": "c1",
            "owner": "bob", "creation": "2027-01-01 10:00:00", "message_type": "Poll",
            "content": "Sprint?\n1. Yes\n2. No\n",
        ])!
        #expect(NotificationItem(notifRow)?.preview == "Poll: Sprint?")

        let pollRow = WireObject([
            "name": "m1", "channel_id": "c1", "owner": "bob", "creation": "2027-01-01 10:00:00",
            "message_type": "Poll", "poll_id": "p99", "content": "Sprint?\n1. Yes\n2. No\n",
        ])!
        #expect(Message(pollRow)?.pollID == "p99")
    }

    @Test func formValidation() {
        #expect(Poll.formIssue(question: "", options: ["A", "B"]) == .emptyQuestion)
        #expect(Poll.formIssue(question: "   \n\t ", options: ["A", "B"]) == .emptyQuestion)
        #expect(Poll.formIssue(question: "Q?", options: ["A"]) == .tooFewOptions)
        #expect(Poll.formIssue(question: "Q?", options: ["A", "   "]) == .tooFewOptions)
        #expect(Poll.formIssue(question: "Q?", options: ["A", "a"]) == .duplicateOptions)
        #expect(Poll.formIssue(question: "Q?", options: [" A ", "A"]) == .duplicateOptions)
        #expect(Poll.formIssue(question: String(repeating: "a", count: 500), options: (1...12).map { "Option \($0)" }) == nil)
        #expect(Poll.formIssue(question: "दोपहर का खाना? 🍕", options: ["पिज़्ज़ा 🍕", "दाल 🍛"]) == nil)
    }

    @Test func realtimePollUpdateDecodesAndRejectsIncomplete() {
        let valid = WireObject(["poll_id": "p1", "message_id": "m1", "channel_id": "c1"])
        let event = RealtimeEvent(name: "poll_update", payload: valid)
        if case .pollUpdated(let channelID, let messageID, let pollID) = event {
            #expect(channelID == "c1" && messageID == "m1" && pollID == "p1")
        } else {
            Issue.record("Expected pollUpdated event")
        }
        #expect(RealtimeEvent(name: "poll_update", payload: WireObject(["message_id": "m1", "channel_id": "c1"])) == nil)
        #expect(RealtimeEvent(name: "poll_update", payload: WireObject(["poll_id": "p1", "channel_id": "c1"])) == nil)
        #expect(RealtimeEvent(name: "poll_update", payload: WireObject(["poll_id": "p1", "message_id": "m1"])) == nil)
    }
}
