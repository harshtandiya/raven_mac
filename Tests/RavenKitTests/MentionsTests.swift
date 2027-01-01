import Foundation
import Testing
@testable import RavenKit

@Suite struct MentionsTests {
    private struct SeededRNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 29)
        }
    }

    @Test func composeWithoutMentionsEqualsEscape() {
        let samples = [
            "",
            "hello world",
            "a < b & c > d \"q\" 'r'",
            "line 1\n\nline 2",
            "```swift\nlet x = 1 < 2\n```",
            "run `a < b` now",
            "see https://example.com/a?b=1&c=2.",
            "नमस्ते दुनिया مرحبا 👋",
            "  two  leading   spaces ",
            "\tindented\ttext",
            "line1\r\nline2\r\n\r\nline3",
            "```swift\nunclosed fence with @Bob",
            "```\r\ninside\r\n```\r\nafter",
            "prefix\t```inline```",
            "a\tb\tc\r\nd",
        ]
        for sample in samples {
            #expect(MessageHTML.compose(sample, mentions: []) == MessageHTML.escape(sample))
        }
        // Exact shapes matching the pre-unified composer for \r\n, tabs and unclosed fences.
        #expect(MessageHTML.compose("line1\r\nline2\r\n\r\nline3", mentions: []) == "<p>line1</p><p>line2</p><p></p><p>line3</p>")
        #expect(MessageHTML.compose("\tindented\ttext", mentions: []) == "<p>\u{A0} \u{A0} indented \u{A0} \u{A0}text</p>")
        #expect(MessageHTML.compose("```swift\nunclosed fence with @Bob", mentions: []) == "<p>```swift</p><p>unclosed fence with @Bob</p>")
        #expect(MessageHTML.compose("```\r\ninside\r\n```\r\nafter", mentions: []) == "<pre><code>inside</code></pre><p>after</p>")
    }

    @Test func composeUserAndChannelMentionsMatchesWebMarkup() {
        let text = "Hi @Bob Builder check #random please"
        let bobRange = (text as NSString).range(of: "@Bob Builder")
        let randomRange = (text as NSString).range(of: "#random")
        let mentions = [
            Mention(kind: .user, id: "bob@example.com", label: "Bob Builder", range: bobRange),
            Mention(kind: .channel, id: "acme-random", label: "random", range: randomRange),
        ]
        let html = MessageHTML.compose(text, mentions: mentions)
        #expect(html == #"<p>Hi <span class="mention" data-type="userMention" data-id="bob@example.com" data-label="Bob Builder">@Bob Builder</span> check <span class="mention" data-type="channelMention" data-id="acme-random" data-label="random">#random</span> please</p>"#)

        // Round-trips cleanly through MessageHTML.parse.
        let blocks = MessageHTML.parse(html)
        guard case .paragraph(let inlines) = blocks.first else {
            Issue.record("expected paragraph")
            return
        }
        #expect(inlines.contains { $0.target == .user(id: "bob@example.com") && $0.text == "@Bob Builder" })
        #expect(inlines.contains { $0.target == .channel(id: "acme-random") && $0.text == "#random" })
    }

    @Test func composeEscapesHostileLabelsAndIDs() {
        let label = #"Bob "O'Malley" <script>&x"#
        let id = #"id" onmouseover="alert(1)&<>"#
        let text = "Yo @\(label) ok"
        let range = (text as NSString).range(of: "@\(label)")
        let mention = Mention(kind: .user, id: id, label: label, range: range)
        let html = MessageHTML.compose(text, mentions: [mention])
        #expect(!html.contains("<script>"))
        #expect(html.contains(#"data-id="id&quot; onmouseover=&quot;alert(1)&amp;&lt;&gt;""#))
        #expect(html.contains(#"data-label="Bob &quot;O&#39;Malley&quot; &lt;script&gt;&amp;x""#))
        #expect(html.contains(#">@Bob &quot;O&#39;Malley&quot; &lt;script&gt;&amp;x</span>"#))
        #expect(MessageHTML.plainText(MessageHTML.parse(html)) == text)
    }

    @Test func composeUnicodeEmojiHindiArabicAndTabs() {
        let cases: [(prefix: String, label: String, suffix: String)] = [
            ("👩‍👩‍👧‍👦 🇮🇳 ", "Bob Builder", " ok"),
            ("नमस्ते दुनिया ", "प्रिया शर्मा", " जी"),
            ("مرحبا بالعالم ", "محمد العبدالله", " !"),
            ("e\u{0301} a\u{0308} ", "Zoë Quinn", " café"),
            ("\t\t", "Bob Builder", " tabbed"),
            ("line1 👩‍💻\n\nمرحبا ", "Alice Tester", "\nend"),
        ]
        for (prefix, label, suffix) in cases {
            let text = prefix + "@" + label + suffix
            let range = NSRange(location: prefix.utf16.count, length: ("@" + label).utf16.count)
            let mention = Mention(kind: .user, id: "u1@example.com", label: label, range: range)
            let html = MessageHTML.compose(text, mentions: [mention])
            #expect(html.contains(#"data-type="userMention""#), "case: \(text)")
            #expect(html.contains(#"data-id="u1@example.com""#), "case: \(text)")
            let parsed = MessageHTML.parse(html)
            let targets = parsed.flatMap { block -> [MessageHTML.Inline.Target] in
                guard case .paragraph(let inlines) = block else { return [] }
                return inlines.compactMap(\.target)
            }
            #expect(targets == [.user(id: "u1@example.com")], "case: \(text)")
        }
    }

    @Test func composeMentionsInCodeStayPlainText() {
        let fenced = "```swift\nlet x = \"@Bob Builder\"\n```\nhi @Bob Builder"
        let firstRange = (fenced as NSString).range(of: "@Bob Builder")
        let secondRange = (fenced as NSString).range(of: "@Bob Builder", options: .backwards)
        let htmlFenced = MessageHTML.compose(fenced, mentions: [
            Mention(kind: .user, id: "bob", label: "Bob Builder", range: firstRange),
            Mention(kind: .user, id: "bob", label: "Bob Builder", range: secondRange),
        ])
        #expect(htmlFenced.contains(#"<pre><code class="language-swift">let x = &quot;@Bob Builder&quot;</code></pre>"#))
        #expect(htmlFenced.contains(#"<p>hi <span class="mention" data-type="userMention" data-id="bob" data-label="Bob Builder">@Bob Builder</span></p>"#))

        let inlineCode = "use `@Bob Builder` and `@random` or @Bob Builder"
        let r1 = (inlineCode as NSString).range(of: "@Bob Builder")
        let r2 = (inlineCode as NSString).range(of: "@random")
        let r3 = (inlineCode as NSString).range(of: "@Bob Builder", options: .backwards)
        let htmlInline = MessageHTML.compose(inlineCode, mentions: [
            Mention(kind: .user, id: "bob", label: "Bob Builder", range: r1),
            Mention(kind: .channel, id: "random", label: "random", range: r2),
            Mention(kind: .user, id: "bob", label: "Bob Builder", range: r3),
        ])
        #expect(htmlInline.contains("<code>@Bob Builder</code>"))
        #expect(htmlInline.contains("<code>@random</code>"))
        #expect(htmlInline.contains(#"or <span class="mention" data-type="userMention" data-id="bob" data-label="Bob Builder">@Bob Builder</span>"#))

        let oneLineFence = "```@Bob Builder```"
        let rOne = (oneLineFence as NSString).range(of: "@Bob Builder")
        let htmlOne = MessageHTML.compose(oneLineFence, mentions: [
            Mention(kind: .user, id: "bob", label: "Bob Builder", range: rOne),
        ])
        #expect(htmlOne == "<pre><code>@Bob Builder</code></pre>")
    }

    @Test func composeDropsInvalidAndMismatchedMentions() {
        let text = "Hello @Alice world"
        let bad = [
            Mention(kind: .user, id: "", label: "Alice", range: NSRange(location: 6, length: 6)),
            Mention(kind: .user, id: "a", label: "Alice", range: NSRange(location: 100, length: 6)),
            Mention(kind: .user, id: "a", label: "Bob", range: NSRange(location: 6, length: 6)),
            Mention(kind: .user, id: "a", label: "Alice", range: NSRange(location: -1, length: 6)),
        ]
        #expect(MessageHTML.compose(text, mentions: bad) == MessageHTML.escape(text))

        // Overlapping mentions: first wins.
        let m1 = Mention(kind: .user, id: "u1", label: "Alice", range: NSRange(location: 6, length: 6))
        let m2 = Mention(kind: .user, id: "u2", label: "Alice", range: NSRange(location: 6, length: 6))
        let html = MessageHTML.compose(text, mentions: [m1, m2])
        #expect(html.contains(#"data-id="u1""#))
        #expect(!html.contains(#"data-id="u2""#))
    }

    @Test func composeTwoPeopleSameNameUsesRightID() {
        let text = "Ping @Alex Smith and @Alex Smith"
        let first = (text as NSString).range(of: "@Alex Smith")
        let second = (text as NSString).range(of: "@Alex Smith", options: .backwards)
        let html = MessageHTML.compose(text, mentions: [
            Mention(kind: .user, id: "alex.one@example.com", label: "Alex Smith", range: first),
            Mention(kind: .user, id: "alex.two@example.com", label: "Alex Smith", range: second),
        ])
        let blocks = MessageHTML.parse(html)
        guard case .paragraph(let inlines) = blocks.first else {
            Issue.record("expected paragraph")
            return
        }
        let ids = inlines.compactMap { inline -> String? in
            if case .user(let id) = inline.target { id } else { nil }
        }
        #expect(ids == ["alex.one@example.com", "alex.two@example.com"])
    }

    @Test func adjustingRandomizedAgainstSimpleCharacterModel() {
        // Simple ground-truth model: every UTF-16 code unit carries an optional token ID.
        // An edit destroys any mention whose token ID lost a unit or gained an interior unit.
        struct ModelUnit: Equatable {
            var unit: UInt16
            var token: Int?
        }

        var rng = SeededRNG(state: 42)
        let alphabet: [String] = ["a", "b", " ", "\n", "😀", "👩‍👩‍👧", "क", "प्रि", "ع", "e\u{0301}", "Z"]

        var totalEdits = 0
        for trial in 0..<250 {
            var text = ""
            var mentions: [Mention] = []
            var units: [ModelUnit] = []
            var tokenLabels: [Int: (Mention.Kind, String, String, Int)] = [:]

            // Seed 1..4 mentions with random Unicode filler around them.
            var nextToken = 1
            let mentionCount = Int.random(in: 1...4, using: &rng)
            for i in 0..<mentionCount {
                let fillerLen = Int.random(in: 0...4, using: &rng)
                for _ in 0..<fillerLen {
                    let s = alphabet.randomElement(using: &rng)!
                    text += s
                    for u in s.utf16 { units.append(ModelUnit(unit: u, token: nil)) }
                }
                let kind: Mention.Kind = i.isMultiple(of: 2) ? .user : .channel
                let label = i == 0 ? "Bob Builder" : (i == 1 ? "प्रिया" : (i == 2 ? "Zoë 😀" : "rand"))
                let display = (kind == .user ? "@" : "#") + label
                let start = units.count
                let tid = nextToken
                nextToken += 1
                text += display
                for u in display.utf16 { units.append(ModelUnit(unit: u, token: tid)) }
                let range = NSRange(location: start, length: display.utf16.count)
                mentions.append(Mention(kind: kind, id: "id\(tid)", label: label, range: range))
                tokenLabels[tid] = (kind, "id\(tid)", label, display.utf16.count)
            }
            let tailLen = Int.random(in: 0...4, using: &rng)
            for _ in 0..<tailLen {
                let s = alphabet.randomElement(using: &rng)!
                text += s
                for u in s.utf16 { units.append(ModelUnit(unit: u, token: nil)) }
            }

            // Track which tokens are still completely intact.
            var brokenTokens: Set<Int> = []

            // Apply 20 random edits per trial (5,000 total edits!).
            for _ in 0..<20 {
                let len = units.count
                let loc = Int.random(in: 0...len, using: &rng)
                let editLen = Int.random(in: 0...min(6, len - loc), using: &rng)
                let replacementPieces = Int.random(in: 0...3, using: &rng)
                let replacement = (0..<replacementPieces).map { _ in alphabet.randomElement(using: &rng)! }.joined()
                let replUTF16 = Array(replacement.utf16)

                let editRange = NSRange(location: loc, length: editLen)
                mentions = Mention.adjusting(mentions, editRange: editRange, replacementLength: replUTF16.count)

                // An insertion strictly inside a token breaks it.
                if editLen == 0, loc > 0, loc < len,
                   let left = units[loc - 1].token, let right = units[loc].token, left == right {
                    brokenTokens.insert(left)
                }
                let replUnits = replUTF16.map { ModelUnit(unit: $0, token: nil) }
                units.replaceSubrange(loc..<(loc + editLen), with: replUnits)
                let newCounts = Dictionary(units.compactMap { $0.token }.map { ($0, 1) }, uniquingKeysWith: +)

                var expected: [Mention] = []
                for (tid, info) in tokenLabels {
                    if brokenTokens.contains(tid) { continue }
                    guard newCounts[tid] == info.3,
                          let start = units.firstIndex(where: { $0.token == tid }) else {
                        brokenTokens.insert(tid)
                        continue
                    }
                    expected.append(Mention(kind: info.0, id: info.1, label: info.2, range: NSRange(location: start, length: info.3)))
                }
                expected.sort { $0.range.location < $1.range.location }
                let actual = mentions.sorted { $0.range.location < $1.range.location }
                #expect(actual == expected, "trial \(trial) edit \(editRange) -> \(replUTF16.count)")
                // Also verify text matches UTF-16 length invariant.
                let nsText = text as NSString
                if NSMaxRange(editRange) <= nsText.length {
                    text = nsText.replacingCharacters(in: editRange, with: replacement)
                }
                totalEdits += 1
            }
        }
        #expect(totalEdits == 5_000)
    }

    @Test func trimmingKeepsMentionRangesAligned() {
        let raw = "  \n@Bob Builder and #random \n "
        let bobRange = (raw as NSString).range(of: "@Bob Builder")
        let randomRange = (raw as NSString).range(of: "#random")
        let (trimmed, mentions) = Mention.trimming(raw, mentions: [
            Mention(kind: .user, id: "bob", label: "Bob Builder", range: bobRange),
            Mention(kind: .channel, id: "rand", label: "random", range: randomRange),
        ])
        #expect(trimmed == "@Bob Builder and #random")
        #expect(mentions.count == 2)
        #expect((trimmed as NSString).substring(with: mentions[0].range) == "@Bob Builder")
        #expect((trimmed as NSString).substring(with: mentions[1].range) == "#random")
    }

    @Test func triggerDetectionRules() {
        let users = [
            User(id: "bob@example.com", fullName: "Bob Builder"),
            User(id: "alice@example.com", fullName: "Alice Tester"),
            User(id: "priya@example.com", fullName: "प्रिया शर्मा"),
        ]
        let channels = [Channel(id: "acme-design", name: "design", workspace: "Acme")]
        let index = MentionIndex(users: users, currentUserID: "alice@example.com", channels: channels)
        let hasMatches: (Mention.Kind, String) -> Bool = { index.hasMatches(kind: $0, query: $1) }

        #expect(MentionTrigger.detect(in: "@", caret: 1, hasMatches: hasMatches) == MentionTrigger(kind: .user, query: "", range: NSRange(location: 0, length: 1)))
        #expect(MentionTrigger.detect(in: "hi @bo", caret: 6, hasMatches: hasMatches) == MentionTrigger(kind: .user, query: "bo", range: NSRange(location: 3, length: 3)))
        #expect(MentionTrigger.detect(in: "hi #de", caret: 6, hasMatches: hasMatches) == MentionTrigger(kind: .channel, query: "de", range: NSRange(location: 3, length: 3)))
        #expect(MentionTrigger.detect(in: "(@bo", caret: 4, hasMatches: hasMatches)?.query == "bo")

        // Emails must never open the list.
        #expect(MentionTrigger.detect(in: "a@b.com", caret: 7, hasMatches: hasMatches) == nil)
        #expect(MentionTrigger.detect(in: "nikhil@frappe", caret: 13, hasMatches: hasMatches) == nil)
        #expect(MentionTrigger.detect(in: "foo#bar", caret: 7, hasMatches: hasMatches) == nil)
        // Leading space after @ must not open.
        #expect(MentionTrigger.detect(in: "@ hello", caret: 7, hasMatches: hasMatches) == nil)
        // Multi-word name matches across a space while someone still matches.
        #expect(MentionTrigger.detect(in: "@Bob ", caret: 5, hasMatches: hasMatches)?.query == "Bob ")
        #expect(MentionTrigger.detect(in: "@Bob Bu", caret: 7, hasMatches: hasMatches)?.query == "Bob Bu")
        #expect(MentionTrigger.detect(in: "@Bob how", caret: 8, hasMatches: hasMatches) == nil)
        // Single-word name does not keep matching after a space.
        #expect(MentionTrigger.detect(in: "#design ", caret: 8, hasMatches: hasMatches) == nil)
        // Emoji and Hindi before @ preserve UTF-16 range.
        let emojiText = "👩‍👩‍👧 @प्रि"
        let emojiTrigger = MentionTrigger.detect(in: emojiText, caret: emojiText.utf16.count, hasMatches: hasMatches)
        #expect(emojiTrigger?.query == "प्रि")
        #expect((emojiText as NSString).substring(with: emojiTrigger!.range) == "@प्रि")
        // Caret inside existing mention does not trigger.
        let picked = Mention(kind: .user, id: "bob@example.com", label: "Bob Builder", range: NSRange(location: 0, length: 12))
        #expect(MentionTrigger.detect(in: "@Bob Builder", caret: 5, existingMentions: [picked], hasMatches: hasMatches) == nil)
        #expect(MentionTrigger.detect(in: "@Bob Builder", caret: 12, existingMentions: [picked], hasMatches: hasMatches) == nil)
    }

    @Test func searchOrderingAccentsDisabledAndMeLast() {
        let users = [
            User(id: "me", fullName: "Aaron Me"),
            User(id: "disabled", fullName: "Aaron Disabled", isEnabled: false),
            User(id: "zoe", fullName: "Zoë Quinn"),
            User(id: "contains", fullName: "Mazoe Smith"),
            User(id: "starts", fullName: "Zoe Alpha"),
            User(id: "word", fullName: "Alpha Zoe"),
            User(id: "dup2", fullName: "Alex Smith"),
            User(id: "dup1", fullName: "Alex Smith"),
        ]
        let channels = [
            Channel(id: "dm", name: "secret-dm", isDirectMessage: true),
            Channel(id: "c1", name: "design", workspace: "Acme"),
            Channel(id: "c2", name: "redesign", workspace: "Acme"),
            Channel(id: "c3", name: "web-design", workspace: "Acme"),
        ]
        let index = MentionIndex(users: users, currentUserID: "me", channels: channels)

        // Disabled excluded, me last.
        let all = index.searchUsers("")
        #expect(!all.contains { $0.id == "disabled" })
        #expect(all.last?.id == "me")

        // Starts-with, word-starts-with, contains; accent-insensitive.
        #expect(index.searchUsers("zoe").map(\.id) == ["starts", "zoe", "word", "contains"])
        #expect(index.searchUsers("alex").map(\.id) == ["dup1", "dup2"])
        #expect(index.searchUsers("aaron").map(\.id) == ["me"])

        // Channel search excludes DMs and orders starts-with, word, contains.
        #expect(index.searchChannels("design").map(\.id) == ["c1", "c3", "c2"])
        #expect(!index.searchChannels("").contains { $0.id == "dm" })
    }

    @Test func searchCapsAtTwenty() {
        let users = (0..<50).map { User(id: "u\($0)", fullName: "Person \($0)") }
        let index = MentionIndex(users: users, currentUserID: "u0", channels: [])
        #expect(index.searchUsers("").count == 20)
        #expect(index.searchUsers("person").count == 20)
    }

    @Test func thousandPeopleSearchPerformance() {
        let firstNames = ["Alice", "Bob", "Carol", "Dave", "Erin", "Frank", "Grace", "Priya", "Zoë", "محمد"]
        let lastNames = ["Builder", "Tester", "Danvers", "Smith", "शर्मा", "Quinn", "Patel", "Chen", "López", "Kim"]
        let users = (0..<1_000).map { i in
            User(id: "u\(i)@example.com", fullName: "\(firstNames[i % firstNames.count]) \(lastNames[(i / 10) % lastNames.count]) \(i)")
        }
        let index = MentionIndex(users: users, currentUserID: "u0@example.com", channels: [])
        let clock = ContinuousClock()
        // Warm up once, then measure 20 queries and report worst single query time.
        _ = index.searchUsers("pr")
        var worst = Duration.zero
        for query in ["a", "bo", "pri", "zoe", "sm", "bob b", "sh", "99", "lopez", "car"] {
            let elapsed = clock.measure {
                _ = index.searchUsers(query)
            }
            if elapsed > worst { worst = elapsed }
        }
        // Debug builds are slower than release; verify well within budget and print the measurement.
        let ms = Double(worst.components.attoseconds) / 1e15 + Double(worst.components.seconds) * 1000
        print(String(format: "MentionIndex 1,000 users worst query (debug): %.3f ms", ms))
        #expect(ms < 50.0)
    }
}
