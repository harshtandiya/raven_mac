import Foundation
import Testing
@testable import RavenKit

struct EditTests {
    // MARK: - HTML round-trip inspection

    @Test func editablePlainAndUnicodeMessages() {
        let cases: [(html: String, expected: String)] = [
            ("<p>Hello world</p>", "Hello world"),
            ("<p>नमस्ते दोस्तों, आज की बैठक शाम पाँच बजे होगी।</p>", "नमस्ते दोस्तों, आज की बैठक शाम पाँच बजे होगी।"),
            ("<p>مرحبا بالجميع، الاجتماع غدا الساعة 10:30.</p>", "مرحبا بالجميع، الاجتماع غدا الساعة 10:30."),
            ("<p>🎉🚀</p>", "🎉🚀"),
            ("<p>Shipped it 🚢 great work 👩🏽‍💻👨‍👩‍👧‍👦 🇮🇳 ❤️</p>", "Shipped it 🚢 great work 👩🏽‍💻👨‍👩‍👧‍👦 🇮🇳 ❤️"),
            ("<p>&lt;b&gt;not bold&lt;/b&gt; &amp; &lt;img src=x&gt;</p>", "<b>not bold</b> & <img src=x>"),
            ("<p>two  spaces</p>", "two spaces"),
            ("<p>two\u{A0} spaces</p>", "two  spaces"),
        ]
        for (html, expected) in cases {
            let draft = MessageHTML.editableDraft(from: html)
            #expect(draft == .init(text: expected, mentions: []), "HTML: \(html)")
        }
    }

    @Test func editableCodeInlineLinksAndLineBreaks() {
        let codeBlock = #"<p>Here is the retry helper:</p><pre><code class="language-python">def retry(fn):\#n    print("&lt;ok&gt; &amp; done")</code></pre>"#
        let expectedCode = "Here is the retry helper:\n```python\ndef retry(fn):\n    print(\"<ok> & done\")\n```"
        #expect(MessageHTML.editableDraft(from: codeBlock) == .init(text: expectedCode))

        let noLang = "<pre><code>$ curl -s localhost:8018\nHTTP/1.1 200 OK</code></pre>"
        #expect(MessageHTML.editableDraft(from: noLang) == .init(text: "```\n$ curl -s localhost:8018\nHTTP/1.1 200 OK\n```"))

        let inlineCode = "<p>Run <code>bench --site all migrate</code> before you test.</p>"
        #expect(MessageHTML.editableDraft(from: inlineCode) == .init(text: "Run `bench --site all migrate` before you test."))

        let bareLink = #"<p>Check <a href="https://example.com/path?a=1&amp;b=2" target="_blank" rel="noopener noreferrer">https://example.com/path?a=1&amp;b=2</a>.</p>"#
        #expect(MessageHTML.editableDraft(from: bareLink) == .init(text: "Check https://example.com/path?a=1&b=2."))

        let multi = "<p>First paragraph.</p><p></p><p>Second one after a blank line.<br>And a hard break.</p>"
        #expect(MessageHTML.editableDraft(from: multi) == .init(text: "First paragraph.\n\nSecond one after a blank line.\nAnd a hard break."))

        let trailingNewlineCode = "<pre><code class=\"language-swift\">let x = 1\n\n</code></pre>"
        #expect(MessageHTML.editableDraft(from: trailingNewlineCode) == .init(text: "```swift\nlet x = 1\n\n```"))

        // Escaped `<img ...>` inside a code block must still be editable.
        let codeWithImg = "<pre><code>&lt;img src=\"a.png\"&gt;</code></pre>"
        #expect(MessageHTML.editableDraft(from: codeWithImg) == .init(text: "```\n<img src=\"a.png\">\n```"))
    }

    @Test func editableMentionsWithUTF16Ranges() {
        let userHTML = #"<p>नमस्ते 🎉 <span class="mention" data-id="alice@example.com" data-label="Alice Tester" data-type="userMention">@Alice Tester</span> check <span class="mention" data-id="acme-random" data-label="random" data-type="channelMention">#random</span>!</p>"#
        let draft = MessageHTML.editableDraft(from: userHTML)
        let expectedText = "नमस्ते 🎉 @Alice Tester check #random!"
        let ns = expectedText as NSString
        #expect(draft?.text == expectedText)
        #expect(draft?.mentions == [
            Mention(kind: .user, id: "alice@example.com", label: "Alice Tester", range: ns.range(of: "@Alice Tester")),
            Mention(kind: .channel, id: "acme-random", label: "random", range: ns.range(of: "#random")),
        ])
    }

    @Test func richFormattingAndHostileHTMLNeverEditInline() {
        let webOnly: [String] = [
            "<p>This is <strong>bold</strong>.</p>",
            "<p>This is <em>italic</em>.</p>",
            "<p>This is <s>struck</s>.</p>",
            "<p>This is <u>underlined</u>.</p>",
            #"<p><span data-spoiler="">secret</span></p>"#,
            "<ul><li><p>One</p></li><li><p>Two</p></li></ul>",
            "<ol><li><p>One</p></li><li><p>Two</p></li></ol>",
            "<blockquote><p>Quoted text</p></blockquote>",
            #"<p>Docs at <a href="https://docs.frappe.io" target="_blank">the Frappe docs</a></p>"#,
            "<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>",
            "<h1>Heading</h1>",
            "<hr>",
            "<pre><code>```\nnested fence\n```</code></pre>",
            // Literal backticks that would become inline code on save:
            "<p>`not code`</p>",
            // Literal fence that would become a code block on save:
            "<p>```</p><p>code</p><p>```</p>",
            // Hostile/dropped tags and comments:
            "<p>hi</p><script>alert(1)</script>",
            "<p>hi</p><svg onload=alert(1)></svg>",
            "<p>hi<!--hidden--></p>",
            // Mismatched mention href/display or inline code with backtick:
            "<p><code>a`b</code></p>",
            "<p><a href=\"mailto:a@example.com\">a@example.com</a></p>",
            // What the parser shows as plain text but a plain composer would drop:
            "<p>a <mark>highlight</mark></p>",
            "<p>x<sup>2</sup> and <kbd>K</kbd></p>",
            #"<p style="text-align: center">middle</p>"#,
            #"<p><span style="color: red">red</span></p>"#,
            #"<p><a href="/app/todo">/app/todo</a></p>"#,
            #"<p><span class="mention" data-type="userMention">@nobody</span></p>"#,
            // Saving trims the edges, as sending does.
            "<p></p><p>after a blank line</p>",
            "<p>&nbsp;&nbsp;indented</p>",
        ]
        for html in webOnly {
            #expect(MessageHTML.inspectForEdit(html) == .webOnly, "Expected webOnly for: \(html)")
        }

        let unavailable: [String] = [
            "",
            "<p></p>",
            "<p>   </p>",
            #"<p><img data-type="gif" src="https://static.klipy.com/a.gif"></p>"#,
            #"<p>hi <img src="https://media.tenor.com/a.gif"></p>"#,
            #"<p>hi <img src="/private/files/a.png"></p>"#,
            #"<p>hi <img data-type="customEmoji" alt=":party:" src="/files/party.png"></p>"#,
        ]
        for html in unavailable {
            #expect(MessageHTML.inspectForEdit(html) == .unavailable, "Expected unavailable for: \(html)")
        }
    }

    @Test func messageEditInspectionByKind() {
        #expect(Message(id: "1", channelID: "c", authorID: "u", kind: .poll, html: "<p>Q?</p>", createdAt: "1").editInspection == .unavailable)
        #expect(Message(id: "2", channelID: "c", authorID: "u", kind: .location, html: "<p>Map</p>", createdAt: "1").editInspection == .unavailable)
        #expect(Message(id: "3", channelID: "c", authorID: "u", kind: .contact, html: "<p>Bob</p>", createdAt: "1").editInspection == .unavailable)
        #expect(Message(id: "4", channelID: "c", authorID: "u", kind: .system, html: "<p>joined</p>", createdAt: "1").editInspection == .unavailable)
        #expect(Message(id: "5", channelID: "c", authorID: "u", kind: .unknown, html: "<p>?</p>", createdAt: "1").editInspection == .unavailable)
        #expect(Message(id: "6", channelID: "c", authorID: "u", kind: .file, html: "", createdAt: "1").editInspection == .unavailable)
        #expect(Message(id: "7", channelID: "c", authorID: "u", kind: .image, html: "<p>caption</p>", createdAt: "1").editableDraft == .init(text: "caption"))
        #expect(Message(id: "8", channelID: "c", authorID: "u", kind: .text, html: "<p><b>hi</b></p>", createdAt: "1").editInspection == .webOnly)
    }

    // MARK: - HTTP calls & errors

    @Test func editRequestAndErrors() async throws {
        let box = RequestBox()
        let session = SiteHTTP.makeSession(protocolClasses: [EditStubProtocol.self])
        EditStubProtocol.register(host: "edit-test.example") { request in
            box.capture(request)
            let body = try JSONSerialization.jsonObject(with: bodyData(request)) as? [String: Any]
            let html = body?["text"] as? String ?? ""
            if request.url?.path.contains("forbidden") == true {
                return (403, Data(#"{"exc_type":"PermissionError"}"#.utf8))
            }
            if request.url?.path.contains("expect") == true {
                return (417, Data(#"{"_server_messages":"[\"{\\\"message\\\":\\\"Too long secret-key\\\"}\"]"}"#.utf8))
            }
            let reply: [String: Any] = [
                "data": [
                    "name": "msg 1",
                    "channel_id": "chan-1",
                    "owner": "alice@example.com",
                    "creation": "2026-12-31 10:00:00.000000",
                    "message_type": "Text",
                    "text": html,
                    "content": "updated",
                    "is_edited": 1,
                ]
            ]
            return (200, try JSONSerialization.data(withJSONObject: reply))
        }
        defer { EditStubProtocol.unregister(host: "edit-test.example") }

        let creds = Credentials(siteURL: URL(string: "https://edit-test.example")!, apiKey: "k", apiSecret: "secret-key")
        let client = RavenClient(credentials: creds, session: session)

        let updated = try await client.edit("msg 1", channelID: "chan-1", html: "<p>updated</p>")
        #expect(updated.id == "msg 1")
        #expect(updated.html == "<p>updated</p>")
        #expect(updated.isEdited == true)
        #expect(box.last?.httpMethod == "PUT")
        #expect(box.last?.url?.path == "/api/resource/Raven Message/msg 1")
        #expect(box.last?.value(forHTTPHeaderField: "Authorization") == "token k:secret-key")

        let forbidden = await #expect(throws: RavenError.self) {
            try await client.edit("forbidden", channelID: "chan-1", html: "<p>x</p>")
        }
        if case .server(403, _) = forbidden {} else { Issue.record("Expected 403, got \(String(describing: forbidden))") }

        let expectation = await #expect(throws: RavenError.self) {
            try await client.edit("expect", channelID: "chan-1", html: "<p>x</p>")
        }
        if case .server(417, let text) = expectation {
            #expect(text.contains("Too long"))
            #expect(!text.contains("secret-key"))
        } else {
            Issue.record("Expected 417, got \(String(describing: expectation))")
        }
    }

    @Test func deleteRequest() async throws {
        let box = RequestBox()
        let session = SiteHTTP.makeSession(protocolClasses: [EditStubProtocol.self])
        EditStubProtocol.register(host: "del-test.example") { request in
            box.capture(request)
            return (200, Data("{}".utf8))
        }
        defer { EditStubProtocol.unregister(host: "del-test.example") }

        let creds = Credentials(siteURL: URL(string: "https://del-test.example")!, apiKey: "k", apiSecret: "s")
        let client = RavenClient(credentials: creds, session: session)

        try await client.deleteMessages(["m1", "m2"])
        #expect(box.last?.httpMethod == "POST")
        #expect(box.last?.url?.path == "/api/method/raven.api.raven_message.delete_messages")
        let body = try JSONSerialization.jsonObject(with: bodyData(box.last!)) as? [String: Any]
        #expect(body?["message_ids"] as? [String] == ["m1", "m2"])
    }
}

private func bodyData(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 1024)
    while stream.hasBytesAvailable {
        let read = stream.read(&buffer, maxLength: buffer.count)
        if read <= 0 { break }
        data.append(buffer, count: read)
    }
    return data
}

private final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _last: URLRequest?
    var last: URLRequest? { lock.withLock { _last } }
    func capture(_ request: URLRequest) { lock.withLock { _last = request } }
}

private final class EditStubProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, Data)
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handlers: [String: Handler] = [:]

    static func register(host: String, handler: @escaping Handler) {
        lock.withLock { handlers[host] = handler }
    }

    static func unregister(host: String) {
        lock.withLock { handlers[host] = nil }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return lock.withLock { handlers[host] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let host = request.url?.host,
              let handler = Self.lock.withLock({ Self.handlers[host] })
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
