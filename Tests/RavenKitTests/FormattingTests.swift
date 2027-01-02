import Foundation
import Testing
@testable import RavenKit

private func html(_ text: String, _ mentions: [Mention] = []) -> String { MessageHTML.compose(text, mentions: mentions) }
private let a = "<a target=\"_blank\" rel=\"noopener noreferrer nofollow\" href="
private let spoiler = "<span data-spoiler=\"true\" class=\"spoiler\">"

private func mention(_ name: String, in text: String) -> Mention {
    Mention(kind: .user, id: "alice@example.com", label: name, range: (text as NSString).range(of: "@" + name))
}

@Suite struct FormattingTests {
    @Test func everyFormatAlone() {
        let cases: [(String, String)] = [
            ("**bold**", "<p><strong>bold</strong></p>"),
            ("*italic*", "<p><em>italic</em></p>"),
            ("++under++", "<p><u>under</u></p>"),
            ("~~strike~~", "<p><s>strike</s></p>"),
            ("==mark==", "<p><mark>mark</mark></p>"),
            ("||secret||", "<p>\(spoiler)secret</span></p>"),
            ("[the docs](https://a.example/x_(y))", "<p>\(a)\"https://a.example/x_(y)\">the docs</a></p>"),
            ("[mail](mailto:a@example.com)", "<p>\(a)\"mailto:a@example.com\">mail</a></p>"),
            ("- one\n- two", "<ul><li><p>one</p></li><li><p>two</p></li></ul>"),
            ("1. one\n2. two", "<ol><li><p>one</p></li><li><p>two</p></li></ol>"),
            ("3. three\n4. four", "<ol start=\"3\"><li><p>three</p></li><li><p>four</p></li></ol>"),
            ("> one\n> two", "<blockquote><p>one</p><p>two</p></blockquote>"),
            ("> a\n> \n> b", "<blockquote><p>a</p><p></p><p>b</p></blockquote>"),
            ("- **a**\nthen\n> *b*", "<ul><li><p><strong>a</strong></p></li></ul><p>then</p><blockquote><p><em>b</em></p></blockquote>"),
            // Numbers that do not follow each other are kept as typed, each starting a list.
            ("1. a\n1. b", "<ol><li><p>a</p></li></ol><ol><li><p>b</p></li></ol>"),
        ]
        for (text, expected) in cases { #expect(html(text) == expected, "\(text)") }
    }

    @Test func nestingCrossingAndNeighbours() {
        let cases: [(String, String)] = [
            ("**a *b* c**", "<p><strong>a <em>b</em> c</strong></p>"),
            ("*a **b** c*", "<p><em>a <strong>b</strong> c</em></p>"),
            ("***both***", "<p><strong><em>both</em></strong></p>"),
            ("***a** b*", "<p><em><strong>a</strong> b</em></p>"),
            ("***a* b**", "<p><strong><em>a</em> b</strong></p>"),
            ("*a **b***", "<p><em>a <strong>b</strong></em></p>"),
            ("~~++==||**x**||==++~~", "<p><s><u><mark>\(spoiler)<strong>x</strong></span></mark></u></s></p>"),
            // Crossing: the inner one stays as typed.
            ("**a ~~b** c~~", "<p><strong>a ~~b</strong> c~~</p>"),
            ("(**a**), \"*b*\"! ++c++.", "<p>(<strong>a</strong>), &quot;<em>b</em>&quot;! <u>c</u>.</p>"),
            ("**a**\n**b**", "<p><strong>a</strong></p><p><strong>b</strong></p>"),
            ("**a**\r\n- b\r\n- c", "<p><strong>a</strong></p><ul><li><p>b</p></li><li><p>c</p></li></ul>"),
            ("**नमस्ते** दोस्तों ~~कल~~", "<p><strong>नमस्ते</strong> दोस्तों <s>कल</s></p>"),
            ("**🎉** *👩🏽‍💻 done*", "<p><strong>🎉</strong> <em>👩🏽‍💻 done</em></p>"),
            ("👍**ok**👍", "<p>👍<strong>ok</strong>👍</p>"),
            ("**`code`** and `**not**`", "<p><strong><code>code</code></strong> and <code>**not**</code></p>"),
            ("**a `b** c`", "<p>**a <code>b** c</code></p>"),
            ("**see https://a.example/x**.", "<p><strong>see \(a)\"https://a.example/x\">https://a.example/x</a></strong>.</p>"),
            ("***https://a.example***", "<p><strong><em>\(a)\"https://a.example\">https://a.example</a></em></strong></p>"),
            // An address keeps what nothing opened.
            ("https://a.example/q==", "<p>\(a)\"https://a.example/q==\">https://a.example/q==</a></p>"),
            ("https://a.example/**b**", "<p>\(a)\"https://a.example/**b**\">https://a.example/**b**</a></p>"),
            ("**[x](https://a.example)**", "<p><strong>\(a)\"https://a.example\">x</a></strong></p>"),
            ("[**x** y](https://a.example)", "<p>\(a)\"https://a.example\"><strong>x</strong> y</a></p>"),
            ("**a [b** c](https://a.example)", "<p>**a \(a)\"https://a.example\">b** c</a></p>"),
        ]
        for (text, expected) in cases { #expect(html(text) == expected, "\(text)") }
    }

    @Test func staysAsTyped() {
        let cases = [
            "2 * 3 * 4", "a**b**c", "C++ and D++", "a == b == c", "x || y || z", "~~~", "~~~a~~~", "*", "**", "****", "**a", "a**",
            "* a *", "** a **", "__init__ and snake_case", "_not italic_", "हि**न्दी**", "की**मत**", "x**2**", "**a\nb**",
            "a | b | c", "=====", "++", "[a]", "[a](", "[a](b)", "[](https://a.example)", "[ ](https://a.example)",
            "[a] (https://a.example)", "[a](https://a.example", "-one", "1.5 litres", "1) one", "007. Bond", ">quote", " - indented",
        ]
        for text in cases {
            let sent = html(text)
            for tag in ["<strong>", "<em>", "<u>", "<s>", "<mark>", spoiler, "<ul>", "<ol", "<blockquote>"] {
                #expect(!sent.contains(tag), "\(text) → \(sent)")
            }
            #expect(!sent.contains("nofollow\" href=\"https://a.example\">a<"), "\(text) → \(sent)")
            #expect(Formatting.spans(in: text).allSatisfy { if case .link = $0.style { $0.markers.isEmpty } else { false } }, "\(text)")
        }
    }

    /// The selector that makes "❤️" an emoji is a mark, and marks of a script count as letters.
    @Test func emojiAreNotLetters() {
        #expect(html("⚠️**Warning** ❤️**a** ✔️~~done~~") == "<p>⚠️<strong>Warning</strong> ❤️<strong>a</strong> ✔️<s>done</s></p>")
        #expect(html("**a**❤️") == "<p><strong>a</strong>❤️</p>")
        #expect(html("की**मत** **म**ें") == "<p>की**मत** **म**ें</p>")
        #expect(MessageHTML.editableDraft(from: "<p>❤️<strong>a</strong></p>") == .init(text: "❤️**a**"))
    }

    @Test func aLinkKeepsItsAddressAsWritten() {
        for address in ["https://a.example/ü", "https://a.example/हिन्दी?q=ü", "https://a.example/%C3%BC"] {
            let source = "<p><a href=\"\(address)\">x</a></p>"
            #expect(MessageHTML.editableDraft(from: source) == .init(text: "[x](\(address))"), "\(address)")
            #expect(html("[x](\(address))").contains("href=\"\(address)\""), "\(address)")
        }
        let bare = "<p><a href=\"https://a.example/ü\">https://a.example/ü</a></p>"
        #expect(MessageHTML.editableDraft(from: bare) == .init(text: "https://a.example/ü"))
        // An encoded address behind an unencoded text stays so.
        let encoded = "<p><a href=\"https://a.example/%C3%BC\">https://a.example/ü</a></p>"
        #expect(MessageHTML.editableDraft(from: encoded) == .init(text: "[https://a.example/ü](https://a.example/%C3%BC)"))
        #expect(MessageHTML.editableDraft(from: "<p><a href=\"javascript:alert(1)\">x</a></p>") == nil)
    }

    @Test func anEmptyLastItemIsNotSent() {
        for (typed, sent) in [("- a\n- ", "- a"), ("1. a\n2. ", "1. a"), ("> a\n> ", "> a"), ("x\n- ", "x\n-"), ("- ", "-")] {
            #expect(Mention.trimming(typed, mentions: []).text == sent, "\(typed.debugDescription)")
        }
    }

    @Test func mentionsInsideFormats() {
        let text = "- **hi @Alice**\n> @Alice ==x=="
        let first = (text as NSString).range(of: "@Alice")
        let mentions = [
            Mention(kind: .user, id: "a", label: "Alice", range: first),
            Mention(kind: .user, id: "a", label: "Alice", range: (text as NSString).range(of: "@Alice", options: .backwards)),
        ]
        let span = "<span class=\"mention\" data-type=\"userMention\" data-id=\"a\" data-label=\"Alice\">@Alice</span>"
        #expect(html(text, mentions) == "<ul><li><p><strong>hi \(span)</strong></p></li></ul><blockquote><p>\(span) <mark>x</mark></p></blockquote>")
        #expect(MessageHTML.inspectForEdit(html(text, mentions)) == .editable(.init(text: text, mentions: mentions)))
        // A mention in a link's name wins over the link.
        let linked = "[@Alice](https://a.example)"
        #expect(html(linked, [mention("Alice", in: linked)]).hasPrefix("<p>[<span class=\"mention\""))
        // Inside a mention nothing formats.
        let starred = "@a*b* c"
        let named = [Mention(kind: .user, id: "x", label: "a*b*", range: NSRange(location: 0, length: 5))]
        #expect(!html(starred, named).contains("<em>"))
    }

    @Test func hostile() {
        #expect(html("**<script>**") == "<p><strong>&lt;script&gt;</strong></p>")
        #expect(html("[x](javascript:alert(1))") == "<p>[x](javascript:alert(1))</p>")
        #expect(html("[x](data:text/html,a)") == "<p>[x](data:text/html,a)</p>")
        #expect(html("[x](https://a.example/\"onclick=\"y)").contains("onclick=&quot;y"))
        #expect(!html("[x](https://a.example/\"onclick=\"y)").contains("\"onclick"))
        #expect(html("[x](https://a.example/'a&b)") == "<p>\(a)\"https://a.example/&#39;a&amp;b\">x</a></p>")
        #expect(html("[<b>](https://a.example)") == "<p>\(a)\"https://a.example\">&lt;b&gt;</a></p>")
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        "*", "**", "***", "+", "~", "=", "|", "[", "](", "[a](", "[a](https://", "**a ", "a** ", " **a", "***a ", "[**", "`**",
        "- ", "> ", "1. ", "- \n", "**\n", "https://a.b/**", "**https://a.b** ", "[a](https://a.b) ",
    ])
    func staysFast(unit: String) {
        let text = String(repeating: unit, count: 100_000 / unit.count)
        let time = ContinuousClock().measure {
            _ = MessageHTML.escape(text)
            _ = Formatting.spans(in: text)
        }
        // Debug build, many tests at once: generous, but far below anything quadratic.
        #expect(time < .seconds(20), "\(unit): \(time)")
    }

    @Test(.timeLimit(.minutes(1))) func deepNestingIsCut() {
        let open = String(repeating: "**a ~~b ==c ||d ++e *f ", count: 2000)
        let close = String(repeating: " f* e++ d|| c== b~~ a**", count: 2000)
        let sent = html(open + close)
        #expect(MessageHTML.parse(sent).count == 1)
        #expect(sent.components(separatedBy: "<strong>").count <= 2001)
    }

    @Test func spansForTheComposer() {
        let text = "- **bo** [n](https://a.example) `c`"
        let spans = Formatting.spans(in: text).sorted { $0.range.location < $1.range.location }
        #expect(spans.map(\.style) == [.bullet, .bold, .link("https://a.example"), .code])
        #expect(spans[1].range == NSRange(location: 2, length: 6))
        #expect(spans[1].content == NSRange(location: 4, length: 2))
        #expect(spans[1].markers == [NSRange(location: 2, length: 2), NSRange(location: 6, length: 2)])
        #expect(spans[2].content == NSRange(location: 10, length: 1))
        #expect(spans[0].content == NSRange(location: 2, length: (text as NSString).length - 2))
        // UTF-16 after an emoji, and a code block.
        #expect(Formatting.spans(in: "🎉 *a*")[0].range == NSRange(location: 3, length: 3))
        let code = Formatting.spans(in: "```\n**x**\n```")
        #expect(code.map(\.style) == [.codeBlock])
    }

    /// Compose, open for editing, compose again: the same draft or no edit at all, never another message.
    @Test func editRoundTripNeverChangesAMessage() {
        let editable = [
            "plain", "**bold**", "*italic*", "++under++", "~~strike~~", "==mark==", "||secret||", "***both***",
            "**a *b* c**", "*a **b** c*", "***a** b*", "***a* b**", "*a **b***", "~~++==||**x**||==++~~", "**a ~~b** c~~",
            "[the docs](https://a.example)", "**[x](https://a.example)**", "[**x** y](https://a.example)", "[a](mailto:a@example.com)",
            "see https://a.example/x.", "**https://a.example**", "- one\n- two", "1. one\n2. two", "3. three\n4. four",
            "1. a\n1. b", "> one\n> two", "> a\n> \n> b", "- **a**\nthen\n> *b*", "> - not a list", "- > not a quote", "- `a`\n- b",
            "**a**\n\n**b**", "text\n```swift\nlet x = \"**\"\n```\n- after", "`**not**`", "**`code`**", "(**a**), *b*!",
            "**नमस्ते** दोस्तों", "**🎉** *👩🏽‍💻 done*", "a  **b**  c", "**two  spaces**", "- two  spaces",
        ]
        let asTyped = [
            "2 * 3 * 4", "a**b**c", "C++ and D++", "a == b == c", "x || y || z", "~~~", "**", "**a", "__init__", "* a *",
            "[a](javascript:alert(1))", "007. Bond", "1.5 litres", "**<b>** & \"q\"", "[x](https://a.example/a b)",
        ]
        let odd = [
            "- ", "> ", "1. ", "- a\n- \n- b", "**a ** b", "[x](https://a.example/)) y", "**a**b", "*a***b**", "2026. Great year",
            "- a\n\n- b", "> ```\n> x", "**  **", "| a | b |", "\t**tab**", "  *lead*",
        ]
        #expect(editable.count + asTyped.count + odd.count >= 60)
        for text in editable + asTyped + odd {
            let (trimmed, _) = Mention.trimming(text, mentions: [])
            let sent = html(trimmed)
            switch MessageHTML.inspectForEdit(sent) {
            case .editable(let draft):
                // The same message to a reader. Marks may nest in another order.
                let saved = html(Mention.trimming(draft.text, mentions: draft.mentions).text, draft.mentions)
                #expect(MessageHTML.parse(saved) == MessageHTML.parse(sent), "\(text) → \(draft.text)")
            case .webOnly:
                #expect(!editable.contains(text), "not editable: \(text) → \(sent)")
            case .unavailable:
                #expect(!editable.contains(text), "unavailable: \(text) → \(sent)")
            }
        }
    }

    @Test func tiptapHTMLOfEveryFormatIsEditable() {
        let mentionSpan = "<span class=\"mention\" data-type=\"userMention\" data-id=\"a\" data-label=\"Alice\">@Alice</span>"
        let cases: [(String, String)] = [
            ("<p><strong>a</strong></p>", "**a**"),
            ("<p><em>a</em></p>", "*a*"),
            ("<p><u>a</u></p>", "++a++"),
            ("<p><s>a</s></p>", "~~a~~"),
            ("<p><mark>a</mark></p>", "==a=="),
            ("<p><span data-spoiler=\"true\" class=\"spoiler\">a</span></p>", "||a||"),
            ("<p><strong><em>a</em></strong></p>", "***a***"),
            ("<p><strong>a <em>b</em></strong></p>", "**a *b***"),
            ("<p><em><strong>a</strong> b</em></p>", "***a** b*"),
            ("<p><strong>one<br>two</strong></p>", "**one**\n**two**"),
            ("<ul><li><p>a</p></li><li><p><strong>b</strong></p></li></ul>", "- a\n- **b**"),
            ("<ol><li><p>a</p></li></ol>", "1. a"),
            ("<ol start=\"3\"><li><p>a</p></li><li><p>b</p></li></ol>", "3. a\n4. b"),
            ("<blockquote><p>a</p><p></p><p>b</p></blockquote>", "> a\n> \n> b"),
            ("<blockquote><p>a<br>b</p></blockquote>", "> a\n> b"),
            ("<p>x <a target=\"_blank\" rel=\"noopener noreferrer nofollow\" href=\"https://a.example\">the docs</a></p>", "x [the docs](https://a.example)"),
            ("<p><a href=\"https://a.example\"><strong>bold</strong> name</a></p>", "[**bold** name](https://a.example)"),
        ]
        for (source, text) in cases {
            #expect(MessageHTML.inspectForEdit(source) == .editable(.init(text: text)), "\(source)")
        }
        #expect(MessageHTML.editableDraft(from: "<p><strong>hi \(mentionSpan)</strong></p>")?.text == "**hi @Alice**")
    }

    @Test func whatTheMarkersCannotSayStaysOnTheWeb() {
        let webOnly = [
            // Typed markers that were sent as text.
            "<p>**x**</p>", "<p>- x</p>", "<p>1. x</p>", "<p>&gt; x</p>", "<p>==x==</p>", "<p>[a](https://a.example)</p>",
            "<ul><li><p>a</p><ul><li><p>b</p></li></ul></li></ul>", "<ul><li><p>a</p><p>b</p></li></ul>", "<ul><li><p>a<br>b</p></li></ul>",
            "<ul><li><p>a</p></li></ul><ul><li><p>b</p></li></ul>", "<blockquote><ul><li><p>a</p></li></ul></blockquote>",
            "<ul data-type=\"taskList\"><li data-checked=\"true\"><p>a</p></li></ul>", "<ol type=\"a\"><li><p>a</p></li></ol>",
            "<p><mark data-color=\"red\">a</mark></p>", "<p><strong>a </strong>b</p>", "<p>a<strong>b</strong>c</p>",
            "<p><a href=\"https://a.example\"><span data-type=\"userMention\" data-id=\"a\">@A</span></a></p>",
            "<h2><strong>a</strong></h2>",
        ]
        for source in webOnly {
            let inspection = MessageHTML.inspectForEdit(source)
            if case .editable(let draft) = inspection {
                // Editable is fine only if nothing changes.
                #expect(MessageHTML.parse(html(draft.text, draft.mentions)) == MessageHTML.parse(source), "\(source) → \(draft.text)")
                Issue.record("editable: \(source) → \(draft.text)")
            }
        }
    }
}
