import Foundation
import Testing
@testable import RavenKit

private typealias Block = MessageHTML.Block
private typealias Inline = MessageHTML.Inline

private func inline(_ text: String, _ change: (inout Inline) -> Void = { _ in }) -> Inline {
    var inline = Inline(text)
    change(&inline)
    return inline
}

private func text(_ html: String) -> String { MessageHTML.plainText(MessageHTML.parse(html)) }

@Suite struct MessageHTMLShapeTests {
    @Test func marks() {
        let html = "<p>This is <strong>bold</strong>, <em>italic</em>, <s>struck</s>, <u>under</u> and <strong><em><s>all</s></em></strong>.</p>"
        #expect(MessageHTML.parse(html) == [.paragraph([
            inline("This is "), inline("bold") { $0.isBold = true }, inline(", "),
            inline("italic") { $0.isItalic = true }, inline(", "), inline("struck") { $0.isStruck = true },
            inline(", "), inline("under") { $0.isUnderlined = true }, inline(" and "),
            inline("all") { $0.isBold = true; $0.isItalic = true; $0.isStruck = true }, inline("."),
        ])])
    }

    @Test func codeBlockKeepsWhitespaceAndLanguage() {
        let html = "<p>Here:</p><pre><code class=\"language-python\">def f():\n    return \"&lt;a&gt; &amp; b\"\n</code></pre>"
        #expect(MessageHTML.parse(html) == [
            .paragraph([inline("Here:")]), .code(language: "python", "def f():\n    return \"<a> & b\""),
        ])
        #expect(MessageHTML.parse("<pre><code>$ ls\nok</code></pre>") == [.code(language: nil, "$ ls\nok")])
        #expect(MessageHTML.parse("<pre>\nx</pre>") == [.code(language: nil, "x")])
        // Highlighted code from a bot's markdown.
        #expect(MessageHTML.parse("<div class=\"codehilite\"><pre><span></span><code><span class=\"k\">let</span> x</code></pre></div>")
            == [.code(language: nil, "let x")])
    }

    @Test func nestedLists() {
        let html = "<ul><li><p>One</p></li><li><p>Two</p><ol start=\"4\"><li><p>Four</p></li></ol></li></ul>"
        #expect(MessageHTML.parse(html) == [.list(ordered: false, start: 1, items: [
            [.paragraph([inline("One")])],
            [.paragraph([inline("Two")]), .list(ordered: true, start: 4, items: [[.paragraph([inline("Four")])]])],
        ])])
        #expect(MessageHTML.parse("<ul>\n<li>a\n<li>b\n</ul>") == [.list(ordered: false, start: 1, items: [
            [.paragraph([inline("a")])], [.paragraph([inline("b")])],
        ])])
    }

    @Test func mentions() {
        let user = "<p><span class=\"mention\" data-type=\"userMention\" data-id=\"alice@example.com\" data-label=\"Alice Tester\">@Alice Tester</span> hi</p>"
        #expect(MessageHTML.parse(user) == [.paragraph([
            inline("@Alice Tester") { $0.target = .user(id: "alice@example.com") }, inline(" hi"),
        ])])
        let channel = "<p>in <span data-label=\"random\" data-id=\"acme-random\" data-type=\"channelMention\"></span></p>"
        #expect(MessageHTML.parse(channel) == [.paragraph([
            inline("in "), inline("#random") { $0.target = .channel(id: "acme-random") },
        ])])
        #expect(text("<p><span data-type=\"userMention\">@Nobody</span></p>") == "@Nobody")
        #expect(text("<p><span data-type=\"userMention\" data-id=\"a\">@A</p><p>next</p>") == "@A\nnext")
    }

    @Test func quoteTableDividerImage() {
        #expect(MessageHTML.parse("<blockquote><p>Q</p></blockquote><hr><p>A</p>")
            == [.quote([.paragraph([inline("Q")])]), .divider, .paragraph([inline("A")])])
        let table = "<table style=\"min-width: 50px\"><colgroup><col></colgroup><tbody><tr><th colspan=\"1\"><p>H</p></th><th><p>I</p></th></tr><tr><td><p>1</p><p>2</p></td><td><p></p></td></tr></tbody></table>"
        #expect(MessageHTML.parse(table) == [.table(
            header: [[inline("H")], [inline("I")]], rows: [[[inline("1"), inline("\n"), inline("2")], []]]
        )])
        #expect(MessageHTML.parse("<p>see <img src=\"/files/a.png\" alt=\"A\"> this</p>")
            == [.paragraph([inline("see")]), .image(path: "/files/a.png", alt: "A"), .paragraph([inline("this")])])
        #expect(text("<p>hi <img data-type=\"customEmoji\" src=\"/files/x.png\" alt=\":party:\" class=\"emoji\"> there</p>") == "hi :party: there")
    }

    @Test func gifMarkAndSize() {
        func image(_ attributes: String) -> MessageHTML.Block? {
            MessageHTML.parse("<p><img src=\"https://static.klipy.com/a.webp\" \(attributes)></p>").first
        }
        let path = "https://static.klipy.com/a.webp"
        #expect(image("data-type=\"gif\" alt=\"Wave\" width=\"498\" height=\"280\" data-klipy-slug=\"wave\"")
            == .image(path: path, alt: "Wave", isGIF: true, size: .init(width: 498, height: 280)))
        // Nonsense, or half a size, is no size.
        for bad in ["", "width=\"498\"", "width=\"0\" height=\"280\"", "width=\"-1\" height=\"280\"", "width=\"nan\" height=\"280\"",
                    "width=\"inf\" height=\"280\"", "width=\"1e9\" height=\"280\"", "width=\"100px\" height=\"280\""] {
            #expect(image(bad) == .image(path: path, alt: nil), "\(bad)")
        }
    }

    @Test func spoiler() {
        #expect(MessageHTML.parse("<p>a <span data-spoiler=\"true\" class=\"spoiler\">b</span></p>")
            == [.paragraph([inline("a "), inline("b") { $0.isSpoiler = true }])])
    }

    @Test func blankLinesAndBreaks() {
        #expect(MessageHTML.parse("<p>a</p><p></p><p>b<br>c<br></p><p></p><p><br></p>")
            == [.paragraph([inline("a")]), .paragraph([]), .paragraph([inline("b\nc")])])
        #expect(MessageHTML.parse("<p>a<br/>b</p>") == [.paragraph([inline("a\nb")])])
        #expect(MessageHTML.parse("") == [])
        #expect(MessageHTML.parse("<p></p>") == [])
    }

    @Test func whitespaceCollapses() {
        #expect(text("  a \n\t b <b> c</b>  \n<p> d </p>") == "a b c\nd")
        #expect(text("<p>10&nbsp;€</p>") == "10\u{A0}€")
    }

    @Test(arguments: [
        ("&lt;b&gt; &amp;amp; &quot;&apos;", "<b> &amp; \"'"), ("&#2325;&#x1F600;&#X41;", "क😀A"),
        ("&bogus; &; & &# &#x; &#xZ;", "&bogus; &; & &# &#x; &#xZ;"),
        ("&#0;&#xD800;&#99999999999999999999;&#xFFFFFFFFFFFF;", "\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}"),
        ("&#150;&hellip;&eacute;&copy;", "–…é©"), ("a &amp b &lt c", "a & b < c"), ("x &#1; y", "x y"),
    ])
    func entities(html: String, expected: String) { #expect(text(html) == expected) }

    @Test func misnestedAndUnclosed() {
        #expect(MessageHTML.parse("<p><b>a<i>b</b>c</i>d</p>") == [.paragraph([
            inline("a") { $0.isBold = true }, inline("b") { $0.isBold = true; $0.isItalic = true },
            inline("c") { $0.isItalic = true }, inline("d"),
        ])])
        #expect(text("</div></ul></b>x<p>y") == "x\ny")
        #expect(text("a < b and c <d") == "a < b and c <d")
        #expect(text("<blockquote>a<ul><li>b</blockquote>c") == "> a\n> - b\nc")
        #expect(text("<table><tr><td>a</blockquote></ul></p>b</table>c") == "a\nb\nc")
    }

    @Test func dropsScriptsAndComments() {
        #expect(text("a<script>if (1 < 2) { alert('</p>') }</SCRIPT ><style>p{}</style><!-- <b>no</b> -->b<!doctype x>") == "ab")
        #expect(text("a<script>never closed <p>b") == "a")
        #expect(text("a<iframe src=x><p>in</p></iframe>b") == "ab")
    }

    @Test(arguments: [
        "javascript:alert(1)", " JaVa&#10;Script:alert(1)", "data:text/html,x", "file:///etc/passwd", "/app/doc",
        "//evil.example", "vbscript:x", "http:", "https://", "ssh://host", "x-apple.systempreferences:", "",
    ])
    func unsafeLinksStayText(href: String) {
        #expect(MessageHTML.parse("<a href=\"\(href)\">x</a>") == [.paragraph([inline("x")])])
    }

    @Test func safeLinks() throws {
        let web = try #require(URL(string: "https://example.com/path?a=1&b=2"))
        #expect(MessageHTML.parse("<p><a target=\"_blank\" href=\"https://example.com/path?a=1&amp;b=2\">x</a>y</p>")
            == [.paragraph([inline("x") { $0.target = .link(web) }, inline("y")])])
        let mail = try #require(URL(string: "mailto:x@y.com"))
        #expect(MessageHTML.parse("<a href='mailto:x@y.com'>me</a>") == [.paragraph([inline("me") { $0.target = .link(mail) }])])
        #expect(MessageHTML.parse("<img src=\"data:image/png;base64,AA\" alt=\"pic\">") == [.paragraph([inline("pic")])])
    }
}

@Suite struct MessageHTMLHostileTests {
    /// Every case is about a megabyte. A quadratic path would need minutes.
    private static let cases: [(String, String)] = {
        let size = 1_000_000
        func fill(_ unit: String) -> String { String(repeating: unit, count: size / unit.utf8.count) }
        return [
            ("less-than", fill("<")), ("open tags", fill("<a")), ("open quotes", fill("<a b=\"")),
            ("close starts", fill("</")), ("comments", fill("<!--")), ("bogus comments", fill("<!")),
            ("ampersands", fill("&")), ("number entities", "&#" + fill("9")), ("entity names", "&" + fill("a")),
            ("scripts", fill("<script>")), ("script ends", "<script>" + fill("</scrip")),
            ("bold", fill("<b>")), ("bold pairs", fill("<b>") + fill("</b>")), ("misnested", fill("<b><i>x</b>y</i>")),
            ("quotes", fill("<blockquote>x")), ("lists", fill("<ul><li>x")), ("tables", fill("<table><tr><td>x")),
            ("spans", fill("<span>")), ("mentions", fill("<span data-type=userMention data-id=a>")),
            ("spoilers", fill("<span data-spoiler>x")), ("unopened", fill("</blockquote></ul></td>")),
            ("attributes", "<p " + fill("a=1 ") + ">x</p>"), ("spaces", fill(" ")), ("breaks", fill("<br>")),
            ("no-break spaces", fill("&nbsp;")), ("pre", "<pre>" + fill("<code>\n")), ("items", fill("<li>")),
            ("cells", "<table>" + fill("<td>x")), ("nul", fill("\0")), ("links", fill("<a href=http://a>x</a>")),
        ]
    }()

    @Test(.timeLimit(.minutes(1)), arguments: cases.map(\.0))
    func staysFast(name: String) throws {
        let html = try #require(Self.cases.first { $0.0 == name }).1
        let clock = ContinuousClock()
        var blocks: [MessageHTML.Block] = []
        let time = clock.measure { blocks = MessageHTML.parse(html) }
        // Debug build, many tests at once: generous, but far below anything quadratic.
        #expect(time < .seconds(20), "\(name): \(time)")
        #expect(depth(blocks) <= 10)
        _ = blocks.hashValue
    }

    @Test func deepNesting() {
        let html = String(repeating: "<div><blockquote><b>", count: 10_000) + "x" + String(repeating: "</b></blockquote></div>", count: 10_000) + "<p>after</p>"
        let blocks = MessageHTML.parse(html)
        #expect(depth(blocks) <= 10)
        #expect(blocks.last == .paragraph([Inline("after")]))
        #expect(MessageHTML.plainText(blocks).hasSuffix("x\nafter"))
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["`", "``", "`a ", "```\n", "http://", "https://a.b/)", "(", "h", " ", "\n", "<", "&", "http://(", "```a```\n"])
    func escapeStaysFast(unit: String) {
        let input = String(repeating: unit, count: 300_000 / unit.utf8.count)
        let time = ContinuousClock().measure { _ = MessageHTML.escape(input) }
        #expect(time < .seconds(20), "\(unit): \(time)")
    }

    @Test func randomSoupNeverCrashes() {
        let pieces = [
            "<", ">", "</", "/>", "\"", "'", "=", "&", ";", "#", "x41", " ", "\n", "p", "<p>", "</p>", "<b>", "</b>", "<ul>", "<li>",
            "</ul>", "<table>", "<tr>", "<td>", "</td>", "</table>", "<blockquote>", "</blockquote>", "<pre>", "</pre>", "<br>",
            "<img src=/a>", "<span data-type=userMention data-id=u>", "<span data-spoiler>", "</span>", "<!--", "-->", "<script>",
            "</script>", "हि", "ع", "👩‍👩‍👧", "<h1>", "<hr>", "<a href=http://x>", "</a>", "<th>", "<code>", "</li>", "<ol>",
        ]
        var random = SeededGenerator(state: 7)
        for _ in 0..<3000 {
            let html = (0..<Int.random(in: 1...60, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            #expect(depth(MessageHTML.parse(html)) <= 10)
        }
    }

    private func depth(_ blocks: [MessageHTML.Block]) -> Int {
        1 + (blocks.map { block in
            switch block {
            case .quote(let inner): depth(inner)
            case .list(_, _, let items): items.map { depth($0) }.max() ?? 0
            default: 0
            }
        }.max() ?? 0)
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ (state >> 29)
    }
}

@Suite struct MessageHTMLComposerTests {
    @Test func shapesMatchTheEditor() {
        #expect(MessageHTML.escape("") == "")
        #expect(MessageHTML.escape("a\n\nb") == "<p>a</p><p></p><p>b</p>")
        #expect(MessageHTML.escape("```python\nx = 1 < 2\n  y\n```\nok") == "<pre><code class=\"language-python\">x = 1 &lt; 2\n  y</code></pre><p>ok</p>")
        #expect(MessageHTML.escape("run `a < b` now") == "<p>run <code>a &lt; b</code> now</p>")
        #expect(MessageHTML.escape("see https://a.example/x?a=1&b=2.")
            == "<p>see <a target=\"_blank\" rel=\"noopener noreferrer nofollow\" href=\"https://a.example/x?a=1&amp;b=2\">https://a.example/x?a=1&amp;b=2</a>.</p>")
    }

    @Test func urlEdges() {
        func links(_ text: String) -> [String] {
            MessageHTML.parse(MessageHTML.escape(text)).flatMap { block -> [String] in
                guard case .paragraph(let inlines) = block else { return [] }
                return inlines.compactMap { if case .link = $0.target { $0.text } else { nil } }
            }
        }
        #expect(links("(https://en.wikipedia.org/wiki/A_(b))") == ["https://en.wikipedia.org/wiki/A_(b)"])
        #expect(links("it`s https://a.example, HTTP://b.example!") == ["https://a.example", "HTTP://b.example"])
        #expect(links("xhttps://a.example `https://b.example` https:// javascript:alert(1)") == [])
        #expect(links("https://a.example/\"onclick=x") == ["https://a.example/"])
    }

    @Test(arguments: [
        "hello", "a < b && c > d \"q\" 'r'", "<script>alert(1)</script>", "&lt;b&gt; &amp; &#60;", "a\nb\n\n\nc", "  two  leading,   three ",
        "नमस्ते दुनिया", "مرحبا بالعالم", "👩‍👩‍👧 🇮🇳 1️⃣", "see https://example.com/a?b=1&c=<x>", "<a href=\"javascript:x\">y</a>",
        "a ` b", "`` c ``", "```", "``` not a fence", "<!-- x -->", "tail &", "x <", "&nbsp;", "-->", "10\u{A0}€", "e\u{301}",
    ])
    func roundTrip(text: String) {
        #expect(MessageHTML.plainText(MessageHTML.parse(MessageHTML.escape(text))) == text)
    }

    @Test func roundTripOfRandomText() {
        let pieces = ["<", ">", "&", "\"", "'", " ", "  ", "\n", "a", "p", "/", "script", "amp;", "lt;", "#x41;", "=", "-", "!", "http://", "https://a.b", ")", "क", "ع", "👍🏽", "\u{A0}x"]
        var random = SeededGenerator(state: 11)
        for _ in 0..<3000 {
            var text = (0..<Int.random(in: 1...30, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            // The server drops blank lines at the end, and so do we. A no-break space next to a space is a space.
            while text.last == "\n" { text.removeLast() }
            let expected = text.replacing("\u{A0}", with: " ")
            let blocks = MessageHTML.parse(MessageHTML.escape(text))
            #expect(MessageHTML.plainText(blocks).replacing("\u{A0}", with: " ") == expected)
            for case .paragraph(let inlines) in blocks {
                #expect(inlines.allSatisfy { !$0.isBold && !$0.isItalic && !$0.isCode && !$0.isSpoiler })
            }
        }
    }

    @Test func codeRoundTrip() {
        let code = "\n<b>x</b> &amp; `y`\n\n\tz  \n"
        #expect(MessageHTML.parse(MessageHTML.escape("```\n\(code)\n```")) == [.code(language: nil, code)])
    }
}

/// Real messages from the local test server, when someone has fetched them.
private let seededURL = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../.local/snapshots/seeded-messages.json").standardizedFileURL

@Test(.enabled(if: FileManager.default.fileExists(atPath: seededURL.path)))
func seededServerMessages() throws {
    let rows = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: seededURL)) as? [[String: Any]])
    #expect(rows.count > 100)
    func squashed(_ text: String) -> String {
        String(text.unicodeScalars.filter { !$0.properties.isWhitespace && !"`ˋ".unicodeScalars.contains($0) })
    }
    func words(_ blocks: [MessageHTML.Block]) -> String {
        blocks.map { block in
            switch block {
            case .quote(let inner): words(inner)
            case .list(_, _, let items): items.map(words).joined()
            default: MessageHTML.plainText([block])
            }
        }.joined()
    }
    for row in rows where row["message_type"] as? String == "Text" {
        let html = row["text"] as? String ?? "", content = row["content"] as? String ?? ""
        // The server's own plain text is the reference. It loses `<text>`, so those rows only have to parse.
        let blocks = MessageHTML.parse(html)
        #expect(!blocks.isEmpty)
        guard !html.contains("&lt;") else { continue }
        #expect(squashed(words(blocks)) == squashed(content), "\(html)")
    }
}
