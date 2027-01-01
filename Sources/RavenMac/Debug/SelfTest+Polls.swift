#if DEBUG
import AppKit
import os
@testable import RavenKit
import SwiftUI

extension SelfTest {
    // MARK: Sample polls for scenes and checks

    static func samplePollMessage(
        id: String = "poll-msg-1",
        channelID: String = "general",
        authorID: String = "u0",
        question: String = "Where should we have the offsite?",
        options: [String] = ["Goa", "Coorg", "Stay in office"],
        isThread: Bool = false
    ) -> Message {
        let lines = [question] + options.enumerated().map { "\($0.offset + 1). \($0.element)" }
        let content = lines.joined(separator: "\n") + "\n"
        return Message(
            id: id, channelID: channelID, authorID: authorID, kind: .poll,
            html: "", plainText: content, createdAt: "2026-12-31 10:15:00.000000",
            isThread: isThread, pollID: "poll-\(id)"
        )
    }

    static func samplePoll(
        id: String = "poll-1",
        ownerID: String = "u0",
        question: String = "Where should we have the offsite?",
        options: [PollOption] = [
            PollOption(id: "o1", text: "Goa", votes: 1, index: 1),
            PollOption(id: "o2", text: "Coorg", votes: 1, index: 2),
            PollOption(id: "o3", text: "Stay in office", votes: 0, index: 3),
        ],
        isAnonymous: Bool = false,
        isMultiChoice: Bool = false,
        maxChoices: Int? = nil,
        isClosed: Bool = false,
        endDate: String? = nil,
        totalVotes: Int = 2,
        myVoteIDs: Set<String> = ["o1"],
        votesByOption: [String: [String]] = ["o1": ["u0"], "o2": ["u1"]]
    ) -> Poll {
        Poll(
            id: id, ownerID: ownerID, question: question, isAnonymous: isAnonymous,
            isMultiChoice: isMultiChoice, maxChoices: maxChoices, isClosed: isClosed,
            endDate: endDate, totalVotes: totalVotes, options: options,
            myVoteIDs: myVoteIDs, votesByOption: votesByOption
        )
    }

    static func pollSceneView(
        message: Message = samplePollMessage(),
        state: PollState?,
        notice: String? = nil,
        canVote: Bool = true
    ) -> AnyView {
        let session = syntheticSession()
        return AnyView(PollCard(
            message: message, state: state, notice: notice, isBusy: false, canVote: canVote,
            users: session.users, timeZone: session.site.timeZone,
            load: { _ in throw CancellationError() },
            onVote: { _ in }, onRetry: {}, onDismissNotice: {}
        )
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.card))
    }

    static func createPollSceneView(
        question: String = "",
        options: [String] = ["", ""],
        isMultiChoice: Bool = false,
        isAnonymous: Bool = false,
        failure: String? = nil
    ) -> AnyView {
        let form = CreatePollForm()
        form.question = question
        form.options = options.map { text in
            var entry = CreatePollForm.OptionEntry()
            entry.text = text
            return entry
        }
        form.isMultiChoice = isMultiChoice
        form.isAnonymous = isAnonymous
        form.failure = failure
        return AnyView(CreatePollView(session: syntheticSession(), channelID: "general", form: form) {})
    }

    // MARK: JSON helper

    private static func pollJSON(
        id: String = "p1",
        owner: String = "u0",
        question: String = "Lunch?",
        options: [(id: String, text: String, votes: Int)] = [("o1", "Pizza", 0), ("o2", "Tacos", 0)],
        totalVotes: Int = 0,
        isAnonymous: Bool = false,
        isMultiChoice: Bool = false,
        maxChoices: Int = 0,
        isDisabled: Bool = false,
        myVotes: [String] = [],
        votes: [String: [String]] = [:]
    ) -> String {
        let opts = options.enumerated().map { idx, opt in
            #"{"name":"\#(opt.id)","option":"\#(opt.text)","votes":\#(opt.votes),"idx":\#(idx + 1)}"#
        }.joined(separator: ",")
        let cur = myVotes.map { #"{"option":"\#($0)"}"# }.joined(separator: ",")
        let votesJSON = votes.map { key, users in
            let list = users.map { #""\#($0)""# }.joined(separator: ",")
            return #""\#(key)":[\#(list)]"#
        }.joined(separator: ",")
        return #"""
            {"poll":{"name":"\#(id)","owner":"\#(owner)","question":"\#(question)","is_anonymous":\#(isAnonymous ? 1 : 0),"is_multi_choice":\#(isMultiChoice ? 1 : 0),"max_choices":\#(maxChoices),"is_disabled":\#(isDisabled ? 1 : 0),"end_date":null,"total_votes":\#(totalVotes),"options":[\#(opts)]},"current_user_votes":[\#(cur)],"votes":{\#(votesJSON)}}
            """#
    }

    // MARK: Unit / State Checks (FakeSite URLProtocol)

    static func checkPolls() async {
        await checkPollQueueAndCache()
        await checkPollOptimisticAndRaces()
        await checkPollFailuresAndPermissions()
        await checkPollForm()
        await checkPollRowHeightAndLabels()
        await checkPollReviewPoints()
    }

    private static func checkPollQueueAndCache() async {
        let session = syntheticSession(client: FakeSite.client())
        FakeSite.hold("get_poll")
        for i in 1...8 { session.pollAppeared("pm\(i)") }
        await wait("polls: queue caps concurrent fetches at 3") { FakeSite.count("get_poll") == 3 }
        try? await Task.sleep(for: .milliseconds(80))
        check("polls: does not burst beyond 3 requests", FakeSite.count("get_poll") == 3)
        // Release the first 8 one by one.
        for i in 0..<8 {
            FakeSite.release("get_poll", pollJSON(id: "p\(i + 1)", question: "Q\(i + 1)"))
            try? await Task.sleep(for: .milliseconds(25))
        }
        await wait("polls: all 8 load through the queue") { (1...8).allSatisfy { session.polls["pm\($0)"]?.poll != nil } }
        let before = FakeSite.count("get_poll")
        session.pollAppeared("pm1")
        try? await Task.sleep(for: .milliseconds(40))
        check("polls: already-loaded poll is not fetched again on reappear", FakeSite.count("get_poll") == before)

        // Shared cache + reconnect refreshes visible polls.
        let m1 = samplePollMessage(id: "pm1", channelID: "general")
        session.seed([m1], in: "general")
        session.select("general")
        session.handle(.connected(isReconnect: true))
        await wait("polls: reconnect refreshes visible polls") { FakeSite.count("get_poll") > before }
        FakeSite.release("get_poll", pollJSON(id: "p1", question: "Q1 updated"))
        await wait("polls: refreshed poll replaces cached value") { session.polls["pm1"]?.poll?.question == "Q1 updated" }

        // Stop (logout) clears cache.
        session.stop()
        check("polls: stop clears cache and queues", session.polls.isEmpty && session.pollQueue.pollLoadQueue.isEmpty && session.pollQueue.activePollLoads.isEmpty)
    }

    private static func checkPollOptimisticAndRaces() async {
        let session = syntheticSession(client: FakeSite.client())
        let id = "pm-race"
        let msg = samplePollMessage(id: id, channelID: "general", options: ["Alpha", "Alpha", "Beta"])
        session.seed([msg], in: "general")
        session.select("general")

        // Load poll with duplicate option texts ("Alpha" and "Alpha").
        FakeSite.answer("get_poll", pollJSON(
            id: "p-race", owner: "u0", question: "Pick?",
            options: [("opt-a1", "Alpha", 0), ("opt-a2", "Alpha", 0), ("opt-b", "Beta", 0)]
        ))
        session.pollAppeared(id)
        await wait("polls: loaded duplicate-text poll") { session.polls[id]?.poll?.options.count == 3 }

        // Vote for the SECOND "Alpha" while holding add_vote and simulating poll_update in between.
        FakeSite.hold("add_vote")
        FakeSite.hold("get_poll")
        session.vote(onPoll: id, optionIDs: ["opt-a2"])
        check("polls: vote shows at once optimistically",
              session.polls[id]?.poll?.myVoteIDs == ["opt-a2"] && session.polls[id]?.poll?.options[1].votes == 1
                  && session.polls[id]?.poll?.options[0].votes == 0)

        // Double click while in flight votes only once.
        session.vote(onPoll: id, optionIDs: ["opt-a2"])
        await wait("polls: one add_vote request leaves") { FakeSite.count("add_vote") == 1 }
        try? await Task.sleep(for: .milliseconds(40))
        check("polls: double click does not send a second vote", FakeSite.count("add_vote") == 1)

        // poll_update arrives mid-vote: MUST NOT undo the optimistic vote or fire a stale overwrite.
        session.handle(.pollUpdated(channelID: "general", messageID: id, pollID: "p-race"))
        try? await Task.sleep(for: .milliseconds(40))
        check("polls: poll_update during vote keeps optimistic state",
              session.polls[id]?.poll?.myVoteIDs == ["opt-a2"] && session.polls[id]?.poll?.totalVotes == 1)

        // Server accepts vote, then refreshes with server truth.
        FakeSite.release("add_vote", #""Vote added successfully.""#)
        await wait("polls: refreshes after vote succeeds") { FakeSite.count("get_poll") == 2 }
        FakeSite.release("get_poll", pollJSON(
            id: "p-race", owner: "u0", question: "Pick?",
            options: [("opt-a1", "Alpha", 0), ("opt-a2", "Alpha", 1), ("opt-b", "Beta", 0)],
            totalVotes: 1, myVotes: ["opt-a2"], votes: ["opt-a2": ["u0"]]
        ))
        await wait("polls: settled vote matches server") { session.polls[id]?.poll?.voters(for: "opt-a2") == ["u0"] }

        // Out-of-order get_poll answers: older answer after newer must be ignored.
        session.refreshPoll(id, force: true)
        await wait("polls: first refresh leaves") { FakeSite.count("get_poll") == 3 }
        session.refreshPoll(id, force: true) // marks pendingRefresh
        FakeSite.release("get_poll", pollJSON(
            id: "p-race", owner: "u0", question: "Pick?",
            options: [("opt-a1", "Alpha", 0), ("opt-a2", "Alpha", 1), ("opt-b", "Beta", 0)],
            totalVotes: 1, myVotes: ["opt-a2"], votes: ["opt-a2": ["u0"]]
        ))
        await wait("polls: second newer refresh leaves") { FakeSite.count("get_poll") == 4 }
        FakeSite.release("get_poll", pollJSON(
            id: "p-race", owner: "u0", question: "Pick?",
            options: [("opt-a1", "Alpha", 0), ("opt-a2", "Alpha", 2), ("opt-b", "Beta", 0)],
            totalVotes: 2, myVotes: ["opt-a2"], votes: ["opt-a2": ["u0", "u1"]]
        ))
        await wait("polls: newer answer wins") { session.polls[id]?.poll?.totalVotes == 2 }
        session.stop()
    }

    private static func checkPollFailuresAndPermissions() async {
        // Non-member channel is read-only.
        let session = syntheticSession(client: FakeSite.client())
        check("polls: non-member cannot vote", !session.canVoteOnPoll(in: "news") && session.canVoteOnPoll(in: "general"))

        // Initial fetch failure shows failed state, Try Again recovers.
        let id = "pm-fail"
        FakeSite.answer("get_poll", nil)
        session.pollAppeared(id)
        await wait("polls: failed fetch sets failed state") {
            if case .failed = session.polls[id] { true } else { false }
        }
        FakeSite.answer("get_poll", pollJSON(id: "p-fail", owner: "u1", question: "Recovered?"))
        session.retryPoll(id)
        await wait("polls: retry recovers poll") { session.polls[id]?.poll?.question == "Recovered?" }

        // Menu permissions: owner vs non-owner, voted vs unvoted, open vs closed.
        let msg = samplePollMessage(id: id, channelID: "general", authorID: "u1")
        check("polls: non-owner cannot close, unvoted cannot retract", !session.canClosePoll(msg) && !session.canRetractVote(on: msg))

        // Refused vote (server returns error): rolls back, sets notice, fetches server truth!
        FakeSite.answer("add_vote", nil)
        FakeSite.answer("get_poll", pollJSON(
            id: "p-fail", owner: "u1", question: "Recovered?",
            options: [("o1", "Pizza", 0), ("o2", "Tacos", 1)],
            totalVotes: 1, myVotes: ["o2"], votes: ["o2": ["u0"]]
        ))
        session.vote(onPoll: id, optionIDs: ["o1"])
        await wait("polls: refused vote shows reason and fetches truth") {
            session.pollNotices[id] != nil && session.polls[id]?.poll?.myVoteIDs == ["o2"]
        }
        check("polls: retract allowed when voted and open", session.canRetractVote(on: msg))

        // Anonymous poll: never keeps or exposes voters even if server sends them.
        let anonID = "pm-anon"
        FakeSite.answer("get_poll", pollJSON(
            id: "p-anon", owner: "u0", question: "Secret?",
            options: [("a", "Yes", 1), ("b", "No", 0)],
            totalVotes: 1, isAnonymous: true, myVotes: ["a"], votes: ["a": ["u0"]]
        ))
        session.pollAppeared(anonID)
        await wait("polls: anonymous poll loads without voters") {
            session.polls[anonID]?.poll?.isAnonymous == true
        }
        check("polls: anonymous poll hides all voters", session.polls[anonID]?.poll?.voters(for: "a").isEmpty == true)

        // Close allowed only for owner while open.
        let ownMsg = samplePollMessage(id: anonID, channelID: "general", authorID: "u0")
        check("polls: owner can close open poll", session.canClosePoll(ownMsg))
        FakeSite.answer("close_poll", #""Poll closed successfully.""#)
        FakeSite.answer("get_poll", pollJSON(
            id: "p-anon", owner: "u0", question: "Secret?",
            options: [("a", "Yes", 1), ("b", "No", 0)],
            totalVotes: 1, isAnonymous: true, isDisabled: true, myVotes: ["a"]
        ))
        session.closePoll(messageID: anonID)
        await wait("polls: closed poll updates state") { session.polls[anonID]?.poll?.isClosed == true }
        check("polls: closed poll cannot be closed or retracted again",
              !session.canClosePoll(ownMsg) && !session.canRetractVote(on: ownMsg))
        session.stop()
    }

    private static func checkPollForm() async {
        let session = syntheticSession(client: FakeSite.client())
        let form = CreatePollForm()
        check("poll form: empty cannot create", !form.canCreate && form.issue == .emptyQuestion)
        form.question = "   "
        form.options[0].text = "A"
        form.options[1].text = "B"
        check("poll form: spaces-only question cannot create", !form.canCreate)
        form.question = "Lunch?"
        form.options[1].text = "   "
        check("poll form: fewer than 2 non-empty options cannot create", !form.canCreate && form.issue == .tooFewOptions)
        form.options[1].text = "a"
        check("poll form: duplicate options cannot create", !form.canCreate && form.issue == .duplicateOptions)

        // 12 options, 500 letters, Hindi, emoji -> valid.
        form.question = String(repeating: "अ", count: 498) + "🍕?"
        form.options = (1...12).map { index in
            var entry = CreatePollForm.OptionEntry()
            entry.text = "विकल्प \(index) 🎉"
            return entry
        }
        check("poll form: 500 chars, Hindi, emoji, 12 options are valid", form.canCreate)
        // Past the sixth option the list scrolls: a new one must not arrive out of sight.
        let long = CreatePollForm()
        let window = offscreenWindow(CreatePollView(session: session, channelID: "general", form: long) {}, width: 340, height: 600)
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFrontRegardless()
        for _ in 0..<10 {
            long.addOption()
            try? await Task.sleep(for: .milliseconds(60))
        }
        try? await Task.sleep(for: .milliseconds(200))
        // The question is a scroll view too: the option list is the tall one.
        let list = views(NSScrollView.self, in: window.contentView!).max { $0.frame.height < $1.frame.height }
        let shown = list?.documentVisibleRect.maxY ?? 0
        let all = list?.documentView?.frame.height ?? -1
        check("poll form: the option just added is in sight (\(Int(shown)) of \(Int(all)))", all > 300 && abs(shown - all) <= 2)
        window.orderOut(nil)
        window.contentView = nil

        // Failure keeps everything typed.
        FakeSite.answer("create_poll", nil)
        var closed = 0
        await form.create(in: "general", of: session) { closed += 1 }
        check("poll form: refusal keeps typed text and shows error",
              closed == 0 && form.failure != nil && form.options.count == 12 && form.question.contains("🍕"))

        // Success closes once.
        FakeSite.answer("create_poll", #""new-poll-1""#)
        await form.create(in: "general", of: session) { closed += 1 }
        check("poll form: success closes form once", closed == 1 && form.failure == nil)
        session.stop()
    }

    private static func checkPollRowHeightAndLabels() async {
        let pollMsg = samplePollMessage(id: "ph1", question: "Lunch?", options: ["Pizza", "Tacos", "Sushi"])
        check("polls: preview reads Poll: Lunch?", previewText(pollMsg) == "Poll: Lunch?")

        let opt = PollOption(id: "o1", text: "A", votes: 2, index: 1)
        check("polls: VoiceOver label matches spec",
              PollCard.resultAccessibilityLabel(option: opt, percent: 50, isMine: true) == "A, 2 votes, 50 percent, your vote")
        check("polls: vote word formats 0, 1, 1000",
              PollCard.voteWord(0) == "0 votes" && PollCard.voteWord(1) == "1 vote" && PollCard.voteWord(1000) == "1,000 votes")

        let items = [TranscriptItem(message: pollMsg, id: pollMsg.id)]
        let users = ["u0": User(id: "u0", fullName: "Alice"), "u1": User(id: "u1", fullName: "Bob")]
        let actions = TranscriptActions(
            loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in },
            react: { _, _ in }, openThread: { _ in }, openChannel: { _ in }, openInBrowser: { _ in },
            loadData: { _ in throw CancellationError() }, replyInThread: { _ in }, threadAppeared: { _ in }
        )
        let host = NSHostingController(rootView: PollCard(
            message: pollMsg, state: .loading, notice: nil, isBusy: false, canVote: true,
            users: users, timeZone: .gmt, load: { _ in throw CancellationError() },
            onVote: { _ in }, onRetry: {}, onDismissNotice: {}
        ))
        let hLoading = host.sizeThatFits(in: NSSize(width: 420, height: CGFloat.greatestFiniteMagnitude)).height.rounded(.up)
        let unvoted = samplePoll(
            question: "Lunch?",
            options: [PollOption(id: "o1", text: "Pizza", votes: 0), PollOption(id: "o2", text: "Tacos", votes: 0), PollOption(id: "o3", text: "Sushi", votes: 0)],
            totalVotes: 0, myVoteIDs: [], votesByOption: [:]
        )
        host.rootView = PollCard(
            message: pollMsg, state: .loaded(unvoted), notice: nil, isBusy: false, canVote: true,
            users: users, timeZone: .gmt, load: { _ in throw CancellationError() },
            onVote: { _ in }, onRetry: {}, onDismissNotice: {}
        )
        let hUnvoted = host.sizeThatFits(in: NSSize(width: 420, height: CGFloat.greatestFiniteMagnitude)).height.rounded(.up)
        let voted = samplePoll(
            question: "Lunch?",
            options: [PollOption(id: "o1", text: "Pizza", votes: 1), PollOption(id: "o2", text: "Tacos", votes: 0), PollOption(id: "o3", text: "Sushi", votes: 0)],
            totalVotes: 1, myVoteIDs: ["o1"], votesByOption: ["o1": ["u0"]]
        )
        host.rootView = PollCard(
            message: pollMsg, state: .loaded(voted), notice: nil, isBusy: false, canVote: true,
            users: users, timeZone: .gmt, load: { _ in throw CancellationError() },
            onVote: { _ in }, onRetry: {}, onDismissNotice: {}
        )
        let hVoted = host.sizeThatFits(in: NSSize(width: 420, height: CGFloat.greatestFiniteMagnitude)).height.rounded(.up)
        print("      poll heights: loading=\(Int(hLoading)) unvoted=\(Int(hUnvoted)) voted=\(Int(hVoted))")
        check("polls: loading and voted heights match closely", abs(hLoading - hVoted) <= 4 && abs(hUnvoted - hVoted) <= 24)
        _ = items
        _ = actions

        // Also verify TranscriptController measured vs drawn height and scroll stability across loading -> unvoted -> voted.
        let model = TranscriptModel()
        let controller = TranscriptController(model: model)
        let win = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 520, height: 480), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = controller.scrollView
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 520, height: 480)
        let beforeMsg = message(1, by: "u1", "Before poll")
        let afterMsg = message(3, by: "u1", "After poll")
        let pollItems = [TranscriptItem(message: beforeMsg, id: beforeMsg.id), TranscriptItem(message: pollMsg, id: pollMsg.id), TranscriptItem(message: afterMsg, id: afterMsg.id)]
        func push(_ state: PollState) {
            let tv = TranscriptView(
                channelID: "general", items: pollItems, users: users, channelNames: [:],
                currentUserID: "u0", timeZone: .gmt, hasOlder: false, isLoadingOlder: false,
                firstUnreadID: nil, threads: [:], polls: [pollMsg.id: state], canVoteOnPolls: true,
                onlineIDs: [], canCreateThread: false, actions: actions
            )
            controller.update(tv)
            win.contentView?.layoutSubtreeIfNeeded()
        }
        push(.loading)
        try? await Task.sleep(for: .milliseconds(30))
        let rowLoading = controller.rows.firstIndex { $0.item?.id == pollMsg.id }!
        let rLoading = controller.table.rect(ofRow: rowLoading).height
        push(.loaded(unvoted))
        try? await Task.sleep(for: .milliseconds(30))
        let rUnvoted = controller.table.rect(ofRow: rowLoading).height
        push(.loaded(voted))
        try? await Task.sleep(for: .milliseconds(30))
        let rVoted = controller.table.rect(ofRow: rowLoading).height
        print("      transcript row heights: loading=\(Int(rLoading)) unvoted=\(Int(rUnvoted)) voted=\(Int(rVoted)) corrections=\(controller.corrections)")
        check("polls: transcript measured matches drawn height", controller.corrections == 0 && rLoading == rUnvoted && rLoading == rVoted)
        win.contentView = nil
        controller.stop()
    }

    // MARK: Review reproduction checks (points 1–8)

    private static func checkPollReviewPoints() async {
        // Point 1: Stale cache on reconnect, eviction, failed reappear, and off-screen poll_update.
        do {
            let session = syntheticSession(client: FakeSite.client())
            let mCold = samplePollMessage(id: "p-cold", channelID: "design")
            let mVis = samplePollMessage(id: "p-vis", channelID: "general")
            session.seed([mCold], in: "design")
            session.seed([mVis], in: "general")
            session.select("general")
            FakeSite.answer("get_poll", pollJSON(id: "cold", question: "Cold v1"))
            session.pollAppeared("p-cold")
            session.pollAppeared("p-vis")
            await wait("p1: both polls loaded") {
                session.polls["p-cold"]?.poll != nil && session.polls["p-vis"]?.poll != nil
            }
            let afterInitial = FakeSite.count("get_poll")

            // Off-screen poll_update should mark stale without firing an immediate fetch.
            session.handle(.pollUpdated(channelID: "design", messageID: "p-cold", pollID: "cold"))
            try? await Task.sleep(for: .milliseconds(80))
            check("p1: off-screen poll_update does not fetch immediately", FakeSite.count("get_poll") == afterInitial)
            // When the row re-appears, it keeps showing old data while fetching fresh.
            FakeSite.answer("get_poll", pollJSON(id: "cold", question: "Cold v2"))
            session.pollAppeared("p-cold")
            await wait("p1: stale off-screen poll refetches on reappear") {
                session.polls["p-cold"]?.poll?.question == "Cold v2"
            }

            // Reconnect marks non-visible cached polls stale without bursting them.
            let beforeReconnect = FakeSite.count("get_poll")
            FakeSite.answer("get_poll", pollJSON(id: "cold", question: "Cold v3"))
            session.handle(.connected(isReconnect: true))
            try? await Task.sleep(for: .milliseconds(80))
            check("p1: reconnect refetches visible poll only", FakeSite.count("get_poll") == beforeReconnect + 1)
            session.pollAppeared("p-cold")
            await wait("p1: poll stale from reconnect refetches on reappear") {
                session.polls["p-cold"]?.poll?.question == "Cold v3"
            }

            // Failed poll retries automatically when it re-appears.
            FakeSite.answer("get_poll", nil)
            session.pollAppeared("p-err")
            await wait("p1: failed poll enters failed state") {
                if case .failed = session.polls["p-err"] { true } else { false }
            }
            FakeSite.answer("get_poll", pollJSON(id: "err", question: "Err fixed"))
            session.pollAppeared("p-err")
            await wait("p1: failed poll retries on reappear") {
                session.polls["p-err"]?.poll?.question == "Err fixed"
            }
            session.stop()
        }

        // Point 1, more: a channel that was evicted, and an update that comes while a fetch is out.
        do {
            let session = syntheticSession(client: FakeSite.client())
            session.seed([samplePollMessage(id: "p-ev", channelID: "design")], in: "design")
            session.select("design")
            FakeSite.answer("get_poll", pollJSON(id: "ev", question: "Ev v1"))
            session.pollAppeared("p-ev")
            await wait("p1: poll loaded before eviction") { session.polls["p-ev"]?.poll != nil }
            session.select("general")
            // The first connect drops every channel that is not on screen.
            session.handle(.connected(isReconnect: false))
            FakeSite.answer("get_poll", pollJSON(id: "ev", question: "Ev v2"))
            session.pollAppeared("p-ev")
            await wait("p1: poll of an evicted channel refetches on reappear") {
                session.polls["p-ev"]?.poll?.question == "Ev v2"
            }

            FakeSite.hold("get_poll")
            let before = FakeSite.count("get_poll")
            session.pollAppeared("p-flight")
            await wait("p1: fetch is out") { FakeSite.count("get_poll") == before + 1 }
            session.handle(.pollUpdated(channelID: "design", messageID: "p-flight", pollID: "f"))
            FakeSite.release("get_poll", pollJSON(id: "f", question: "Old"))
            await wait("p1: old answer arrives") { session.polls["p-flight"]?.poll?.question == "Old" }
            session.pollAppeared("p-flight")
            try? await Task.sleep(for: .milliseconds(80))
            check("p1: an update during a fetch is not lost", FakeSite.count("get_poll") == before + 2)
            FakeSite.release("get_poll", pollJSON(id: "f", question: "New"))
            session.stop()
        }

        // Point 2: the form belongs to the conversation it was opened in and closes when that one leaves.
        do {
            let session = syntheticSession(client: FakeSite.client())
            session.select("general")
            session.pollFormChannelID = "general"
            session.select("general")
            check("p2: the form stays on the same conversation", session.pollFormChannelID == "general")
            session.select("design")
            check("p2: a channel switch closes the form", session.pollFormChannelID == nil)
            let root = message(1, by: "u1")
            session.seed([root], in: "design")
            session.openThread(root)
            session.pollFormChannelID = "design"
            session.closeThread()
            check("p2: closing a thread leaves the channel's form", session.pollFormChannelID == "design")
            session.openThread(root)
            session.pollFormChannelID = root.id
            session.closeThread()
            check("p2: closing a thread closes its form", session.pollFormChannelID == nil)
            session.stop()
        }

        // Point 3: First mouse click hits hosting view on poll rows only, NOT text rows.
        do {
            let model = TranscriptModel()
            let controller = TranscriptController(model: model)
            let win = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 520, height: 480), styleMask: [.borderless], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.contentView = controller.scrollView
            controller.scrollView.frame = NSRect(x: 0, y: 0, width: 520, height: 480)
            let textMsg = message(1, by: "u1", "Plain message with https://example.com")
            let pollMsg = samplePollMessage(id: "p-hit", question: "Pick?", options: ["One", "Two"])
            let items = [TranscriptItem(message: textMsg, id: textMsg.id), TranscriptItem(message: pollMsg, id: pollMsg.id)]
            let actions = TranscriptActions(
                loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in },
                react: { _, _ in }, openThread: { _ in }, openChannel: { _ in }, openInBrowser: { _ in },
                loadData: { _ in throw CancellationError() }, replyInThread: { _ in }, threadAppeared: { _ in }
            )
            let unvoted = samplePoll(
                id: "p-hit", question: "Pick?",
                options: [PollOption(id: "o1", text: "One"), PollOption(id: "o2", text: "Two")],
                totalVotes: 0, myVoteIDs: [], votesByOption: [:]
            )
            controller.update(TranscriptView(
                channelID: "general", items: items, users: ["u1": User(id: "u1", fullName: "Bob")],
                channelNames: [:], currentUserID: "u0", timeZone: .gmt, hasOlder: false, isLoadingOlder: false,
                firstUnreadID: nil, threads: [:], polls: ["p-hit": .loaded(unvoted)], canVoteOnPolls: true,
                onlineIDs: [], canCreateThread: false, actions: actions
            ))
            win.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(50))
            let textIdx = controller.rows.firstIndex { $0.item?.id == textMsg.id }!
            let pollIdx = controller.rows.firstIndex { $0.item?.id == pollMsg.id }!
            let textCell = controller.table.view(atColumn: 0, row: textIdx, makeIfNecessary: true) as! RowCell
            let pollCell = controller.table.view(atColumn: 0, row: pollIdx, makeIfNecessary: true) as! RowCell
            let textHit = textCell.hitTest(NSPoint(x: 100, y: textCell.bounds.midY))
            let pollHit = pollCell.hitTest(NSPoint(x: 100, y: pollCell.bounds.midY))
            let fakeMouse = NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            let textFirst = textHit?.acceptsFirstMouse(for: fakeMouse) ?? false
            let pollFirst = pollHit?.acceptsFirstMouse(for: fakeMouse) ?? false
            let textClass = textHit.map { NSStringFromClass(type(of: $0)) } ?? "nil"
            let pollClass = pollHit.map { NSStringFromClass(type(of: $0)) } ?? "nil"
            print("      p3 hitTest: text=\(textClass)(\(textFirst)) poll=\(pollClass)(\(pollFirst))")
            check("p3: non-poll row does not accept first mouse", !textFirst)
            check("p3: poll row hit view accepts first mouse", pollFirst)
            // On each radio itself: SwiftUI's views there could answer for themselves.
            func radios(_ view: NSView) -> [NSView] {
                (NSStringFromClass(type(of: view)).contains("FocusRingView") ? [view] : []) + view.subviews.flatMap(radios)
            }
            let onRadios = radios(pollCell).map { ring in
                pollCell.hitTest(ring.convert(NSPoint(x: 8, y: ring.bounds.midY), to: pollCell.superview))?
                    .acceptsFirstMouse(for: fakeMouse) ?? false
            }
            check("p3: a click on a radio is taken with the window behind (\(onRadios.count) spots)",
                  onRadios.count >= 2 && !onRadios.contains(false))
            win.contentView = nil
            controller.stop()
        }

        // Point 4: Close Poll alert must NOT bind Return to Close Poll.
        do {
            let alert = Session.makeClosePollAlert()
            let closeKey = alert.buttons[0].keyEquivalent
            let cancelKey = alert.buttons[1].keyEquivalent
            print("      p4 NSAlert keys: close=\(closeKey.debugDescription) cancel=\(cancelKey.debugDescription)")
            check("p4: Close Poll button does not take Return", closeKey != "\r" && cancelKey == "\u{1b}")
        }

        // Point 5: Lost vote that actually landed clears the error notice (wait for actual post-failure refetch!).
        do {
            let session = syntheticSession(client: FakeSite.client())
            let id = "p-lost"
            FakeSite.answer("get_poll", pollJSON(
                id: "lost", owner: "u1", question: "Pick?",
                options: [("o1", "A", 0), ("o2", "B", 0)],
                isMultiChoice: true
            ))
            session.pollAppeared(id)
            await wait("p5: loaded multi poll") { session.polls[id]?.poll != nil }
            let before = FakeSite.count("get_poll")

            // Network error after server actually recorded ["o1", "o2"].
            FakeSite.answer("add_vote", nil)
            FakeSite.answer("get_poll", pollJSON(
                id: "lost", owner: "u1", question: "Pick?",
                options: [("o1", "A", 1), ("o2", "B", 1)],
                totalVotes: 1, isMultiChoice: true, myVotes: ["o1", "o2"],
                votes: ["o1": ["u0"], "o2": ["u0"]]
            ))
            session.vote(onPoll: id, optionIDs: ["o1", "o2"])
            await wait("p5: post-failure refetch ran") { FakeSite.count("get_poll") > before }
            try? await Task.sleep(for: .milliseconds(50))
            check("p5: lost answer whose vote landed clears error notice",
                  session.polls[id]?.poll?.myVoteIDs == ["o1", "o2"] && session.pollNotices[id] == nil)
            session.stop()
        }

        // Point 6: Off-screen poll height update recalculates before scrolling into view.
        do {
            let model = TranscriptModel()
            let controller = TranscriptController(model: model)
            let win = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 520, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.contentView = controller.scrollView
            controller.scrollView.frame = NSRect(x: 0, y: 0, width: 520, height: 300)
            let pollMsg = samplePollMessage(id: "p-off", question: "Offscreen?", options: ["One", "Two"])
            var list: [TranscriptItem] = (1...3).map { let m = message($0, by: "u1"); return TranscriptItem(message: m, id: m.id) }
            list.append(TranscriptItem(message: pollMsg, id: pollMsg.id))
            list.append(contentsOf: (5...35).map { let m = message($0, by: "u1"); return TranscriptItem(message: m, id: m.id) })
            let actions = TranscriptActions(
                loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in },
                react: { _, _ in }, openThread: { _ in }, openChannel: { _ in }, openInBrowser: { _ in },
                loadData: { _ in throw CancellationError() }, replyInThread: { _ in }, threadAppeared: { _ in }
            )
            func push(_ state: PollState, notice: String? = nil) {
                controller.update(TranscriptView(
                    channelID: "general", items: list, users: ["u1": User(id: "u1", fullName: "Bob")],
                    channelNames: [:], currentUserID: "u0", timeZone: .gmt, hasOlder: false, isLoadingOlder: false,
                    firstUnreadID: nil, threads: [:], polls: ["p-off": state],
                    pollNotices: notice.map { ["p-off": $0] } ?? [:], canVoteOnPolls: true,
                    onlineIDs: [], canCreateThread: false, actions: actions
                ))
            }
            push(.loading)
            for _ in 0..<8 { win.contentView?.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(20)) }
            let rowIdx = controller.rows.firstIndex { $0.item?.id == "p-off" }!
            let hBefore = controller.table.rect(ofRow: rowIdx).height
            // Change off-screen poll to a failed state with a long multi-line error (different height).
            push(.failed("A much longer error explanation that wraps across multiple lines in the card when it fails to load."))
            for _ in 0..<8 { win.contentView?.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(20)) }
            let hAfterOffscreen = controller.table.rect(ofRow: rowIdx).height
            let correctionsBeforeScroll = controller.corrections
            controller.table.scrollRowToVisible(rowIdx)
            for _ in 0..<5 { win.contentView?.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(20)) }
            let hDrawn = controller.table.rect(ofRow: rowIdx).height
            let row = controller.rows[rowIdx]
            let width = controller.table.tableColumns[0].width
            print("      p6 sizes: reused=\(controller.measureForChecks(row, width: width, fresh: false)) fresh=\(controller.measureForChecks(row, width: width, fresh: true)) width=\(width)")
            print("      p6 offscreen: before=\(Int(hBefore)) after=\(Int(hAfterOffscreen)) drawn=\(Int(hDrawn)) corrections=\(controller.corrections - correctionsBeforeScroll)")
            check("p6: off-screen poll height updates before scroll-in", hAfterOffscreen != hBefore && abs(hAfterOffscreen - hDrawn) <= 1)
            // The change a person meets: a refusal under the card, which arrives while the row is away.
            controller.table.scrollRowToVisible(controller.rows.count - 1)
            for _ in 0..<5 { win.contentView?.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(20)) }
            let voted = PollState.loaded(samplePoll(id: "p-off", question: "Offscreen?"))
            push(voted, notice: "You have already voted in this poll. " + String(repeating: "Try again later. ", count: 5))
            for _ in 0..<12 { win.contentView?.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(20)) }
            let hAway = controller.table.rect(ofRow: rowIdx).height
            let seen = controller.corrections
            controller.table.scrollRowToVisible(rowIdx)
            for _ in 0..<8 { win.contentView?.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(20)) }
            let hShown = controller.table.rect(ofRow: rowIdx).height
            check("p6: a refusal off screen is measured before scroll-in (\(Int(hAway)) \(Int(hShown)), \(controller.corrections - seen) corrections)",
                  hAway == hShown && controller.corrections == seen)
            win.contentView = nil
            controller.stop()
        }

        // Point 8: Real radio & checkbox controls via Accessibility tree + arrow keys.
        do {
            func offscreenAXWindow(_ view: some View, width: CGFloat, height: CGFloat) -> OffscreenWindow {
                let win = OffscreenWindow(
                    contentRect: NSRect(x: -30000, y: -30000, width: width, height: height),
                    styleMask: [.titled], backing: .buffered, defer: false
                )
                win.isReleasedWhenClosed = false
                win.looksKey = true
                let host = NSHostingView(rootView: view.frame(width: width, height: height))
                win.contentView = host
                win.setFrameOrigin(NSPoint(x: -30000, y: -30000))
                win.orderFrontRegardless()
                win.displayIfNeeded()
                return win
            }
            func findFocusViews(_ view: NSView) -> [NSView] {
                let name = NSStringFromClass(type(of: view))
                let mine = name.contains("FocusRingView") ? [view] : []
                return mine + view.subviews.flatMap(findFocusViews)
            }
            func click(_ view: NSView, in win: OffscreenWindow, leftEdge: Bool = false, count: Int = 1) {
                let pt = view.convert(NSPoint(x: leftEdge ? 8 : view.bounds.midX, y: view.bounds.midY), to: nil)
                let now = ProcessInfo.processInfo.systemUptime
                for (offset, type) in [NSEvent.EventType.leftMouseDown, .leftMouseUp].enumerated() {
                    if let event = NSEvent.mouseEvent(
                        with: type, location: pt, modifierFlags: [], timestamp: now + Double(offset) * 0.01,
                        windowNumber: win.windowNumber, context: nil, eventNumber: offset + 1, clickCount: count, pressure: 1
                    ) {
                        win.sendEvent(event)
                    }
                }
            }
            func pressKey(_ chars: String, keyCode: UInt16, in win: OffscreenWindow) {
                if let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: win.windowNumber, context: nil, characters: chars,
                    charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode
                ) {
                    win.sendEvent(event)
                }
            }

            var votes: [[String]] = []
            let msg = samplePollMessage(id: "p-ax", question: "Pick?", options: ["Alpha", "Beta", "Gamma"])
            let multi = samplePoll(
                id: "p-ax", question: "Pick?",
                options: [PollOption(id: "o1", text: "Alpha"), PollOption(id: "o2", text: "Beta"), PollOption(id: "o3", text: "Gamma")],
                isMultiChoice: true, maxChoices: 2, totalVotes: 0, myVoteIDs: [], votesByOption: [:]
            )
            let users = ["u0": User(id: "u0", fullName: "Alice")]
            let card = PollCard(
                message: msg, state: .loaded(multi), notice: nil, isBusy: false, canVote: true,
                users: users, timeZone: .gmt, load: { _ in throw CancellationError() },
                onVote: { votes.append($0) }, onRetry: {}, onDismissNotice: {}
            )
            let win = offscreenAXWindow(card, width: 420, height: 240)
            try? await Task.sleep(for: .milliseconds(150))
            // Focus rings appear in top-to-bottom order: 3 checkboxes, then Vote button (or check frames).
            let rings = findFocusViews(win.contentView!).sorted { $0.frame.midY > $1.frame.midY }
            print("      p8 multi rings=\(rings.map { "(\(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height)))" })")
            // Sort top-to-bottom in window coords (flipped or not: check y converted to contentView).
            let ordered = findFocusViews(win.contentView!).sorted { a, b in
                let ay = a.convert(NSPoint(x: 0, y: a.bounds.midY), to: win.contentView).y
                let by = b.convert(NSPoint(x: 0, y: b.bounds.midY), to: win.contentView).y
                return win.contentView!.isFlipped ? ay < by : ay > by
            }
            if ordered.count >= 4 {
                // Click checkbox 0, checkbox 1, try checkbox 2 (must be ignored at max_choices 2), then Vote.
                click(ordered[0], in: win, leftEdge: true)
                try? await Task.sleep(for: .milliseconds(50))
                click(ordered[1], in: win, leftEdge: true)
                try? await Task.sleep(for: .milliseconds(50))
                click(ordered[2], in: win, leftEdge: true)
                try? await Task.sleep(for: .milliseconds(50))
                click(ordered[3], in: win)
                try? await Task.sleep(for: .milliseconds(80))
                print("      p8 multi after clicks: votes=\(votes)")
                check("p8: max_choices ignores 3rd checkbox and Vote sends both ids", votes == [["o1", "o2"]])
            } else {
                check("p8: found 3 checkboxes and Vote button", false)
            }
            win.orderOut(nil)
            win.contentView = nil

            // Ticks: kept after a refusal, not carried to another poll.
            let live = LiveCard.Model(message: msg, state: .loaded(multi))
            let tWin = offscreenAXWindow(LiveCard(model: live), width: 420, height: 300)
            func rows() -> [NSView] {
                findFocusViews(tWin.contentView!).sorted { a, b in
                    let ay = a.convert(NSPoint(x: 0, y: a.bounds.midY), to: tWin.contentView).y
                    let by = b.convert(NSPoint(x: 0, y: b.bounds.midY), to: tWin.contentView).y
                    return tWin.contentView!.isFlipped ? ay < by : ay > by
                }
            }
            func press(_ index: Int) async {
                let all = rows()
                if all.indices.contains(index) { click(all[index], in: tWin, leftEdge: index < 3) }
                try? await Task.sleep(for: .milliseconds(80))
            }
            try? await Task.sleep(for: .milliseconds(150))
            for index in [0, 1, 3] { await press(index) }
            // As the session does it: shown as voted at once, then taken back with the reason.
            live.isBusy = true
            live.state = .loaded(Session.applyingVote(["o1", "o2"], by: "u0", to: multi))
            try? await Task.sleep(for: .milliseconds(80))
            live.isBusy = false
            live.state = .loaded(multi)
            live.notice = "Refused."
            try? await Task.sleep(for: .milliseconds(150))
            await press(3)
            check("p5: a refused vote keeps its ticks (\(live.votes))", live.votes == [["o1", "o2"], ["o1", "o2"]])
            live.votes = []
            live.notice = nil
            var other = multi
            other.id = "p-other"
            live.message = samplePollMessage(id: "p-other", question: "Other?", options: ["Alpha", "Beta", "Gamma"])
            live.state = .loaded(other)
            try? await Task.sleep(for: .milliseconds(150))
            await press(3)
            check("p6: ticks are not carried to another poll (\(live.votes))", live.votes.isEmpty)
            await press(0)
            await press(3)
            check("p6: and the other poll can be ticked (\(live.votes))", live.votes == [["o1"]])
            tWin.orderOut(nil)
            tWin.contentView = nil

            // Single-choice radio group: click, double-click, and check arrow-key behavior.
            var singleVotes: [[String]] = []
            let single = samplePoll(
                id: "p-ax-s", question: "Pick?",
                options: [PollOption(id: "o1", text: "Alpha"), PollOption(id: "o2", text: "Beta")],
                isMultiChoice: false, totalVotes: 0, myVoteIDs: [], votesByOption: [:]
            )
            let sCard = PollCard(
                message: msg, state: .loaded(single), notice: nil, isBusy: false, canVote: true,
                users: users, timeZone: .gmt, load: { _ in throw CancellationError() },
                onVote: { singleVotes.append($0) }, onRetry: {}, onDismissNotice: {}
            )
            let sWin = offscreenAXWindow(sCard, width: 420, height: 220)
            try? await Task.sleep(for: .milliseconds(150))
            let sOrdered = findFocusViews(sWin.contentView!).sorted { a, b in
                let ay = a.convert(NSPoint(x: 0, y: a.bounds.midY), to: sWin.contentView).y
                let by = b.convert(NSPoint(x: 0, y: b.bounds.midY), to: sWin.contentView).y
                return sWin.contentView!.isFlipped ? ay < by : ay > by
            }
            print("      p8 radio rings=\(sOrdered.map { "(\(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height)))" }) firstResponder=\(String(describing: sWin.firstResponder))")
            if let first = sOrdered.first {
                click(first, in: sWin, leftEdge: true, count: 1)
                click(first, in: sWin, leftEdge: true, count: 2)
                try? await Task.sleep(for: .milliseconds(60))
                print("      p8 radio double-click votes: \(singleVotes)")
                check("p8: radio click votes once even on double click", singleVotes == [["o1"]])
                // Also test pressing down-arrow on a fresh radio card with focus on its KeyViewProxy.
                var arrowVotes: [[String]] = []
                let aCard = PollCard(
                    message: msg, state: .loaded(single), notice: nil, isBusy: false, canVote: true,
                    users: users, timeZone: .gmt, load: { _ in throw CancellationError() },
                    onVote: { arrowVotes.append($0) }, onRetry: {}, onDismissNotice: {}
                )
                let aWin = offscreenAXWindow(aCard, width: 420, height: 220)
                try? await Task.sleep(for: .milliseconds(100))
                func findKeyProxies(_ v: NSView) -> [NSView] {
                    let mine = NSStringFromClass(type(of: v)).contains("KeyViewProxy") ? [v] : []
                    return mine + v.subviews.flatMap(findKeyProxies)
                }
                if let proxy = findKeyProxies(aWin.contentView!).first {
                    _ = aWin.makeFirstResponder(proxy)
                    pressKey("\u{F701}", keyCode: 125, in: aWin) // down arrow
                    try? await Task.sleep(for: .milliseconds(60))
                }
                print("      p8 radio focused down-arrow votes: \(arrowVotes) proxies=\(findKeyProxies(aWin.contentView!).count)")
                aWin.orderOut(nil)
                aWin.contentView = nil
            } else {
                check("p8: found radio buttons", false)
            }
            sWin.orderOut(nil)
            sWin.contentView = nil
        }

        // Point 7: Exact height equality across loading, unvoted single, unvoted multi, voted (1-line options).
        do {
            let msg = samplePollMessage(id: "ph-eq", question: "Lunch?", options: ["Pizza", "Tacos", "Sushi"])
            let users = ["u0": User(id: "u0", fullName: "Alice")]
            func height(_ state: PollState) -> CGFloat {
                let host = NSHostingController(rootView: PollCard(
                    message: msg, state: state, notice: nil, isBusy: false, canVote: true,
                    users: users, timeZone: .gmt, load: { _ in throw CancellationError() },
                    onVote: { _ in }, onRetry: {}, onDismissNotice: {}
                ))
                return host.sizeThatFits(in: NSSize(width: 420, height: CGFloat.greatestFiniteMagnitude)).height.rounded(.up)
            }
            let opts = [PollOption(id: "o1", text: "Pizza"), PollOption(id: "o2", text: "Tacos"), PollOption(id: "o3", text: "Sushi")]
            let hLoad = height(.loading)
            let hSingle = height(.loaded(samplePoll(question: "Lunch?", options: opts, isMultiChoice: false, totalVotes: 0, myVoteIDs: [], votesByOption: [:])))
            let hMulti = height(.loaded(samplePoll(question: "Lunch?", options: opts, isMultiChoice: true, totalVotes: 0, myVoteIDs: [], votesByOption: [:])))
            let hVoted = height(.loaded(samplePoll(
                question: "Lunch?",
                options: [PollOption(id: "o1", text: "Pizza", votes: 1), PollOption(id: "o2", text: "Tacos"), PollOption(id: "o3", text: "Sushi")],
                totalVotes: 1, myVoteIDs: ["o1"], votesByOption: ["o1": ["u0"]]
            )))
            print("      p7 heights: loading=\(Int(hLoad)) single=\(Int(hSingle)) multi=\(Int(hMulti)) voted=\(Int(hVoted))")
            check("p7: loading, single, multi, voted heights are equal",
                  hLoad == hSingle && hLoad == hMulti && hLoad == hVoted)
        }
    }

    // MARK: Live server check (Alice & Bob)

    private static func deleteLiveMessages(_ ids: [String], as client: RavenClient) async {
        for id in ids {
            _ = try? await client.http.post("raven.api.raven_message.delete_messages", ["message_ids": [id]])
        }
    }

    private static func sweepPollTestLeftovers(alice: Session, dm: String) async {
        // Delete any leftover dedicated poll-test channels from an interrupted run.
        if let all = try? await alice.client.channels() {
            for ch in all where ch.name.hasPrefix("selftest-polls-") {
                _ = try? await alice.client.http.post("frappe.client.delete", ["doctype": "Raven Channel", "name": ch.id])
            }
        }
        // Delete any leftover poll-test messages in the shared DM.
        if let page = try? await alice.client.messages(in: dm, limit: 50) {
            let stale = page.messages.filter { $0.plainText.contains("Live DM Multi ") }.map(\.id)
            await deleteLiveMessages(stale, as: alice.client)
        }
    }

    static func checkPollsLive(_ aliceLogin: Credentials, _ bobLogin: Credentials) async {
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier()),
              let dm = alice.channels.values.first(where: { $0.isDirectMessage && $0.peerID == bob.me.id })?.id
        else { return check("polls live: both sessions open and share a DM", false) }

        await sweepPollTestLeftovers(alice: alice, dm: dm)

        let tag = UUID().uuidString.prefix(8).lowercased()
        let channelName = "selftest-polls-\(tag)"
        guard let roomChannel = try? await alice.client.createChannel(channelName, kind: .public, about: "Temporary poll self-test", in: "Acme") else {
            alice.stop(); bob.stop()
            return check("polls live: creates temporary channel", false)
        }
        let room = roomChannel.id
        try? await bob.client.join(room)
        alice.channels[room] = roomChannel
        var bobRoom = roomChannel
        bobRoom.isMember = true
        bob.channels[room] = bobRoom

        var threadPollMsgID: String?
        var roomMsgIDs: [String] = []
        var dmMsgIDs: [String] = []

        func cleanup() async {
            if let threadPollMsgID { await deleteLiveMessages([threadPollMsgID], as: alice.client) }
            await deleteLiveMessages(roomMsgIDs.reversed(), as: alice.client)
            await deleteLiveMessages(dmMsgIDs, as: alice.client)
            _ = try? await alice.client.http.post("frappe.client.delete", ["doctype": "Raven Channel", "name": room])
            alice.stop()
            bob.stop()
        }

        alice.start()
        bob.start()
        alice.select(room)
        bob.select(room)
        await wait("polls live: room loads for both") { alice.windows[room]?.isLoaded == true && bob.windows[room]?.isLoaded == true }
        try? await Task.sleep(for: .seconds(2))

        // 1. Single-choice poll in channel: create -> Bob votes -> Alice sees live -> Bob retracts -> Alice closes -> Bob cannot vote.
        let q1 = "Live Single \(tag)?"
        let pollID1 = try? await alice.client.createPoll(
            channelID: room, question: q1, options: ["Alpha", "Beta"], isMultiChoice: false, isAnonymous: false)
        check("polls live: Alice creates single-choice poll in channel", pollID1 != nil)
        await wait("polls live: Alice and Bob receive poll message") {
            alice.items(in: room).contains { $0.message.pollID == pollID1 }
                && bob.items(in: room).contains { $0.message.pollID == pollID1 }
        }
        if let msg1 = alice.items(in: room).first(where: { $0.message.pollID == pollID1 })?.message {
            roomMsgIDs.append(msg1.id)
            alice.pollAppeared(msg1.id)
            bob.pollAppeared(msg1.id)
            await wait("polls live: both load single poll") {
                alice.polls[msg1.id]?.poll != nil && bob.polls[msg1.id]?.poll != nil
            }
            if let optA = bob.polls[msg1.id]?.poll?.options.first?.id {
                bob.vote(onPoll: msg1.id, optionIDs: [optA])
                await wait("polls live: Alice sees Bob's vote without reload") {
                    alice.polls[msg1.id]?.poll?.totalVotes == 1 && alice.polls[msg1.id]?.poll?.voters(for: optA).contains(bob.me.id) == true
                }
                bob.retractVote(onPoll: msg1.id)
                await wait("polls live: Alice sees Bob's retraction live") {
                    alice.polls[msg1.id]?.poll?.totalVotes == 0
                }
                // Non-owner cannot close.
                var bobRefusedClose = false
                do { try await bob.client.closePoll(pollID: pollID1!) } catch RavenError.server(403, _) { bobRefusedClose = true } catch {}
                check("polls live: Bob refused close with 403", bobRefusedClose)

                alice.closePoll(messageID: msg1.id)
                await wait("polls live: Bob sees poll closed live") {
                    bob.polls[msg1.id]?.poll?.isClosed == true
                }
                bob.vote(onPoll: msg1.id, optionIDs: [optA])
                try? await Task.sleep(for: .milliseconds(200))
                check("polls live: Bob can no longer vote after close", bob.polls[msg1.id]?.poll?.hasVoted == false)
            }
        }

        // 2. Anonymous poll: nothing reveals voters.
        let qAnon = "Live Anon \(tag)?"
        let anonPollID = try? await alice.client.createPoll(
            channelID: room, question: qAnon, options: ["One", "Two"], isMultiChoice: false, isAnonymous: true)
        await wait("polls live: anonymous poll arrives") {
            alice.items(in: room).contains { $0.message.pollID == anonPollID }
                && bob.items(in: room).contains { $0.message.pollID == anonPollID }
        }
        if let msgAnon = alice.items(in: room).first(where: { $0.message.pollID == anonPollID })?.message {
            roomMsgIDs.append(msgAnon.id)
            alice.pollAppeared(msgAnon.id)
            bob.pollAppeared(msgAnon.id)
            await wait("polls live: anonymous poll loaded") {
                alice.polls[msgAnon.id]?.poll != nil && bob.polls[msgAnon.id]?.poll != nil
            }
            if let opt = bob.polls[msgAnon.id]?.poll?.options.first?.id {
                bob.vote(onPoll: msgAnon.id, optionIDs: [opt])
                await wait("polls live: Alice sees anon count without voters") {
                    alice.polls[msgAnon.id]?.poll?.totalVotes == 1
                        && alice.polls[msgAnon.id]?.poll?.voters(for: opt).isEmpty == true
                        && alice.polls[msgAnon.id]?.poll?.votesByOption.isEmpty == true
                }
            }
        }

        // 3. Multi-choice poll in DM.
        alice.select(dm)
        bob.select(dm)
        await wait("polls live: DM loads") { alice.windows[dm]?.isLoaded == true && bob.windows[dm]?.isLoaded == true }
        try? await Task.sleep(for: .seconds(1))
        let dmPollID = try? await alice.client.createPoll(
            channelID: dm, question: "Live DM Multi \(tag)?", options: ["X", "Y", "Z"], isMultiChoice: true, isAnonymous: false)
        await wait("polls live: DM poll arrives") {
            alice.items(in: dm).contains { $0.message.pollID == dmPollID }
                && bob.items(in: dm).contains { $0.message.pollID == dmPollID }
        }
        if let msgDM = alice.items(in: dm).first(where: { $0.message.pollID == dmPollID })?.message {
            dmMsgIDs.append(msgDM.id)
            alice.pollAppeared(msgDM.id)
            bob.pollAppeared(msgDM.id)
            await wait("polls live: DM poll loaded") {
                alice.polls[msgDM.id]?.poll != nil && bob.polls[msgDM.id]?.poll != nil
            }
            let ids = bob.polls[msgDM.id]?.poll?.options.prefix(2).map(\.id) ?? []
            bob.vote(onPoll: msgDM.id, optionIDs: ids)
            await wait("polls live: Alice sees Bob's multi vote in DM") {
                alice.polls[msgDM.id]?.poll?.totalVotes == 1
                    && alice.polls[msgDM.id]?.poll?.options.prefix(2).allSatisfy { $0.votes == 1 } == true
            }
        }

        // 4. Poll in a thread inside the temporary channel.
        if let rootMsg = try? await alice.client.send(html: "<p>Poll thread root \(tag)</p>", to: room) {
            roomMsgIDs.append(rootMsg.id)
            if let threadID = try? await alice.client.createThread(on: rootMsg.id) {
                try? await bob.client.join(threadID)
                alice.showThread(Session.OpenThread(id: threadID, root: rootMsg, parentID: room))
                bob.showThread(Session.OpenThread(id: threadID, root: rootMsg, parentID: room))
                await wait("polls live: thread loads") {
                    alice.windows[threadID]?.isLoaded == true && bob.windows[threadID]?.isLoaded == true
                }
                try? await Task.sleep(for: .seconds(1))
                let tPollID = try? await alice.client.createPoll(
                    channelID: threadID, question: "Live Thread \(tag)?", options: ["Yes", "No"], isMultiChoice: false, isAnonymous: false)
                await wait("polls live: thread poll arrives") {
                    alice.items(in: threadID).contains { $0.message.pollID == tPollID }
                        && bob.items(in: threadID).contains { $0.message.pollID == tPollID }
                }
                if let msgT = alice.items(in: threadID).first(where: { $0.message.pollID == tPollID })?.message {
                    threadPollMsgID = msgT.id
                    alice.pollAppeared(msgT.id)
                    bob.pollAppeared(msgT.id)
                    await wait("polls live: thread poll loaded") {
                        alice.polls[msgT.id]?.poll != nil && bob.polls[msgT.id]?.poll != nil
                    }
                    if let opt = bob.polls[msgT.id]?.poll?.options.first?.id {
                        bob.vote(onPoll: msgT.id, optionIDs: [opt])
                        await wait("polls live: Alice sees Bob's thread vote") {
                            alice.polls[msgT.id]?.poll?.totalVotes == 1
                        }
                        if alice.polls[msgT.id]?.poll?.totalVotes != 1 {
                            print("      thread vote debug: aliceTotal=\(String(describing: alice.polls[msgT.id]?.poll?.totalVotes)) bobTotal=\(String(describing: bob.polls[msgT.id]?.poll?.totalVotes)) bobNotice=\(String(describing: bob.pollNotices[msgT.id]))")
                        }
                    }
                }
            }
        }

        let aliceVerify = alice.client
        await cleanup()
        let remaining = (try? await aliceVerify.channels())?.contains { $0.id == room } ?? true
        check("polls live: temporary channel is deleted", !remaining)
    }
}

/// A card whose poll a check changes while it is on a window.
private struct LiveCard: View {
    @Observable final class Model {
        var message: Message
        var state: PollState
        var notice: String?
        var isBusy = false
        var votes: [[String]] = []
        init(message: Message, state: PollState) {
            self.message = message
            self.state = state
        }
    }

    let model: Model

    var body: some View {
        PollCard(
            message: model.message, state: model.state, notice: model.notice, isBusy: model.isBusy, canVote: true,
            users: [:], timeZone: .gmt, load: { _ in throw CancellationError() },
            onVote: { model.votes.append($0) }, onRetry: {}, onDismissNotice: {})
    }
}
#endif
