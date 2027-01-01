#if DEBUG
import RavenKit

/// The made-up team in the README's pictures. `scripts/ui.sh readme-channel readme-poll readme-search` draws them.
extension SelfTest {
    private static func say(_ minute: Int, in channel: String, by author: String, _ html: String, _ plain: String? = nil) -> Message {
        Message(
            id: "\(channel)-r\(minute)", channelID: channel, authorID: author, html: "<p>\(html)</p>", plainText: plain ?? html,
            createdAt: "2026-12-31 \(minute / 60 < 10 ? "0" : "")\(minute / 60):\(minute % 60 < 10 ? "0" : "")\(minute % 60):00.000000")
    }

    /// Returns the message with the thread.
    static func fillForReadme(_ session: Session) -> Message {
        for (id, name) in [
            ("u0", "Maya Lindqvist"), ("u1", "Tomás Rivera"), ("u2", "Priya Nair"), ("u3", "Kenji Watanabe"), ("u4", "Amara Osei"),
        ] { session.users[id] = User(id: id, fullName: name) }
        session.me = session.users["u0"]!
        session.workspaces = [
            Workspace(id: "Acme", name: "Paper Crane", logoPath: "/files/selftest-logo.png"),
            Workspace(id: "Side Project", name: "Field Notes"), Workspace(id: "Book Club", name: "Book Club"),
        ]
        session.joinableWorkspaces = []
        session.channels["launch"] = nil
        session.channels["general"]?.about = "News and questions for everyone"
        for (id, kind) in [("launch", Channel.Kind.public), ("support", .public), ("marketing", .public), ("hiring", .private)] {
            session.channels[id] = Channel(id: id, name: id, kind: kind, workspace: "Acme", lastMessageAt: "2026-12-31 08:30:00")
        }
        session.channels["launch"]?.about = "Spring release"
        session.pinnedIDs = ["general", "launch"]
        session.unread = ["design": 3, "dm1": 2, "support": 1]
        session.mentions = ["design": ["x"]]
        session.memberIDs["launch"] = ["u0", "u1", "u2", "u3", "u4"]
        session.onlineIDs = ["u0", "u1", "u2", "u4"]

        var question = say(560, in: "launch", by: "u2", "Do we ship the new onboarding with the spring release, or a week later? I lean towards later, so support has time to write the guides.")
        question.isThread = true
        var plan = say(548, in: "launch", by: "u1", "Here is the plan for the release. Comments welcome until Friday.")
        plan.reactions = [Reaction(value: "👀", key: "👀", userIDs: ["u2", "u3"]), Reaction(value: "👍", key: "👍", userIDs: ["u0", "u4", "u2"])]
        let file = Message(
            id: "launch-file", channelID: "launch", authorID: "u1", kind: .file, plainText: "Spring release plan.pdf",
            createdAt: "2026-12-31 09:09:00.000000", filePath: "/private/files/Spring release plan.pdf", fileSize: 1_840_000)
        var done = say(578, in: "launch", by: "u4", "The new icons are merged and the build is green.")
        done.reactions = [Reaction(value: "🎉", key: "🎉", userIDs: ["u0", "u1", "u2", "u3"])]
        session.seed([
            say(541, in: "launch", by: "u3", "Hi everyone! The last translations arrived last night."), plan, file, question,
            say(571, in: "launch", by: "u0", "Good question. Let us talk about it in the thread."), done,
            say(584, in: "launch", by: "u3", "Great work. I will record the demo tomorrow."),
        ], in: "launch")
        session.seed([
            say(563, in: question.id, by: "u4", "A week later works for me. The guides need three days."),
            say(566, in: question.id, by: "u1", "Then the release stays small, which I like."),
            say(569, in: question.id, by: "u0", "Agreed. Release on the 12th, onboarding on the 19th."),
            say(570, in: question.id, by: "u2", "Perfect, I will update the plan."),
        ], in: question.id)
        session.threadSummaries[question.id] = ThreadSummary(memberIDs: ["u4", "u1", "u0"], replyCount: 4)
        session.unreadThreads = [:]
        return question
    }

    static func fillPollForReadme(_ session: Session) {
        _ = fillForReadme(session)
        let options = ["Lisbon", "Kyoto", "Stay home and cook together"]
        let poll = samplePollMessage(channelID: "general", authorID: "u2", question: "Where should the team meet in May?", options: options)
        session.polls[poll.id] = .loaded(samplePoll(
            ownerID: "u2", question: "Where should the team meet in May?",
            options: zip(options, [3, 1, 1]).enumerated().map { PollOption(id: "o\($0.offset + 1)", text: $0.element.0, votes: $0.element.1, index: $0.offset + 1) },
            totalVotes: 5, votesByOption: ["o1": ["u0", "u1", "u4"], "o2": ["u3"], "o3": ["u2"]]))
        var link = say(600, in: "general", by: "u1", #"The framework behind it all: <a href="https://frappe.io">frappe.io</a>"#, "The framework behind it all: frappe.io")
        link.links = "https://frappe.io\n"
        session.setPreviewForChecks(LinkPreview(
            url: "https://frappe.io", title: "Frappe", description: "Open source software for running a business.", siteName: "frappe.io"), for: "https://frappe.io")
        session.seed([
            say(592, in: "general", by: "u4", "Happy new year, everyone! 🎆"), link, poll,
            say(630, in: "general", by: "u3", "Lisbon in May sounds lovely."),
        ], in: "general")
    }

    static func fillSearchForReadme(_ session: Session) {
        _ = fillForReadme(session)
        session.searchText = "release"
        func hit(_ id: String, _ channel: String, _ author: String, _ at: String, _ text: String) -> SearchResult {
            SearchResult(id: id, messageID: id, channelID: channel, authorID: author, createdAt: at, snippet: text, isHighlighted: true)
        }
        session.searchLoader.setForChecks(query: SearchQuery(text: "release"), rows: [
            hit("launch-r548", "launch", "u1", "2026-12-31 09:08:00.000000", "Here is the plan for the <mark>release</mark>. Comments welcome until Friday."),
            hit("launch-r560", "launch", "u2", "2026-12-31 09:20:00.000000", "Do we ship the new onboarding with the spring <mark>release</mark>, or a week later?"),
            hit("s3", "marketing", "u4", "2026-12-30 15:12:00.000000", "The <mark>release</mark> notes are ready for a last look."),
            hit("s4", "support", "u3", "2026-12-29 11:40:00.000000", "Two customers ask when the next <mark>release</mark> is out."),
        ])
        session.openedRow = "launch-r548"
    }
}
#endif
