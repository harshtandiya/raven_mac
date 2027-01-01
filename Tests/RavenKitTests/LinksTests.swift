import Foundation
import os
import Testing
@testable import RavenKit

/// Unit tests for link preview decoding, rules, untrusted text, hostile URLs, redirects, size limit, and token isolation.
struct LinksTests {
    private func client(_ host: String, _ handler: @escaping StubProtocol.Handler) -> RavenClient {
        StubProtocol.answer(host, handler)
        let credentials = Credentials(siteURL: URL(string: "https://\(host)")!, apiKey: "apikey123", apiSecret: "supersecret456")
        return RavenClient(credentials: credentials, session: StubProtocol.session)
    }

    @Test func decodesPageSidecarAndMessageFields() throws {
        let json = """
        {
          "messages": [
            {
              "name": "m1", "channel_id": "c1", "owner": "a@x", "creation": "2026-12-31 10:00:00",
              "text": "<p><a href=\\"https://frappe.io\\">frappe</a></p>",
              "links": "https://frappe.io\\nhttps://example.com\\n",
              "hide_link_preview": 1
            }
          ],
          "has_old_messages": false,
          "previews": {
            "https://frappe.io": {
              "url": "https://frappe.io/",
              "provider": "Frappe",
              "status": "Fetched",
              "title": "Frappe: Open Source",
              "description": "Remote team",
              "image": "https://frappe.io/files/preview.webp",
              "image_width": 1280,
              "image_height": 720,
              "site_name": "frappe.io",
              "metadata": null
            },
            "https://example.com": null
          }
        }
        """
        let page = try #require(MessagePage(json, channelID: "c1"))
        #expect(page.messages.count == 1)
        #expect(page.messages[0].links == "https://frappe.io\nhttps://example.com\n")
        #expect(page.messages[0].hideLinkPreview == true)
        #expect(page.previews["https://frappe.io"]??.title == "Frappe: Open Source")
        #expect(page.previews["https://frappe.io"]??.provider == "Frappe")
        #expect(page.previews["https://frappe.io"]??.imageWidth == 1280)
        #expect(page.previews["https://frappe.io"]??.imageHeight == 720)
        #expect(page.previews.keys.contains("https://example.com"))
        #expect(page.previews["https://example.com"]! == nil)
    }

    @Test func decodesGetPreviewsAndCapsBatchAt50() async throws {
        let host = "getpreviews.links.test"
        let c = client(host) { _ in
            .init(body: #"{"message": {"https://a.test": {"url": "https://a.test/", "provider": "Other", "status": "Fetched", "title": "A", "description": "", "image": "", "image_width": 0, "image_height": 0, "site_name": "a.test"}, "https://b.test": null}}"#)
        }
        let urls = ["https://a.test", "https://b.test"] + (0..<60).map { "https://u\($0).test" }
        let map = try await c.linkPreviews(for: urls)
        #expect(map["https://a.test"]??.title == "A")
        #expect(map["https://a.test"]??.imageWidth == nil) // zero clamped to nil
        #expect(map.keys.contains("https://b.test") && map["https://b.test"]! == nil)

        let req = try #require(StubProtocol.seen(host).first)
        let body = try #require(try JSONSerialization.jsonObject(with: Data(req.body.utf8)) as? [String: Any])
        #expect((body["urls"] as? [String])?.count == 50)
        #expect(req.url.contains("raven.api.preview_links.get_previews"))
    }

    @Test func setLinkPreviewHiddenPostsToCorrectMethod() async throws {
        let host = "hidepreview.links.test"
        let c = client(host) { _ in .init(body: #"{"message": {}}"#) }
        try await c.setLinkPreviewHidden(true, on: "m123")
        let req = try #require(StubProtocol.seen(host).first)
        let body = try #require(try JSONSerialization.jsonObject(with: Data(req.body.utf8)) as? [String: Any])
        #expect(req.url.contains("raven.api.preview_links.hide_link_preview"))
        #expect(body["message_id"] as? String == "m123")
        #expect(body["hide"] as? Bool == true)
    }

    @Test func decodesRealtimeLinkPreviewsUpdatedWithoutStatus() {
        let payload = WireObject(#"""
        {
          "channel_id": "c1",
          "previews": [
            {
              "url": "https://frappe.io/",
              "provider": "Frappe",
              "title": "Frappe",
              "description": "OSS",
              "image": "https://frappe.io/x.png",
              "image_width": 1200,
              "image_height": 630,
              "site_name": "frappe.io",
              "metadata": null
            }
          ]
        }
        """#)
        let event = RealtimeEvent(name: "link_previews_updated", payload: payload)
        guard case .linkPreviewsUpdated(let channelID, let previews)? = event else {
            Issue.record("Expected linkPreviewsUpdated")
            return
        }
        #expect(channelID == "c1")
        #expect(previews.count == 1)
        #expect(previews[0].status == .fetched)
        #expect(previews[0].url == "https://frappe.io/")
    }

    @Test func decodesMessageEditLinksAndHideFlag() throws {
        let withEmptyLinks = try #require(WireObject(#"{"text": "<p>plain</p>", "links": "", "hide_link_preview": 1, "is_edited": 1}"#))
        let edit = MessageEdit(withEmptyLinks, id: "m1", channelID: "c1")
        #expect(edit?.links == "")
        #expect(edit?.hideLinkPreview == true)

        let withoutKeys = try #require(WireObject(#"{"text": "<p>hi</p>", "is_edited": 1}"#))
        let edit2 = MessageEdit(withoutKeys, id: "m1", channelID: "c1")
        #expect(edit2?.links == nil)
        #expect(edit2?.hideLinkPreview == nil)
    }

    @Test func decodesNullLinksAsEmptyStringAndAbsentAsNil() throws {
        let withNull = try #require(WireObject(#"{"name": "m1", "channel_id": "c1", "owner": "a@x", "creation": "2026-12-31 10:00:00", "text": "<p>hi</p>", "links": null}"#))
        let msgNull = try #require(Message(withNull))
        #expect(msgNull.links == "")

        let withEmpty = try #require(WireObject(#"{"name": "m2", "channel_id": "c1", "owner": "a@x", "creation": "2026-12-31 10:00:00", "text": "<p>hi</p>", "links": ""}"#))
        let msgEmpty = try #require(Message(withEmpty))
        #expect(msgEmpty.links == "")

        let withoutKey = try #require(WireObject(#"{"name": "m3", "channel_id": "c1", "owner": "a@x", "creation": "2026-12-31 10:00:00", "text": "<p>hi</p>"}"#))
        let msgAbsent = try #require(Message(withoutKey))
        #expect(msgAbsent.links == nil)
    }

    @Test func linkSelectionAndSkippingRulesMatchWebApp() {
        let site = URL(string: "http://raven-mac.localhost:8018")!
        // Two links -> first wins
        #expect(LinkPreview.firstLink(in: "https://first.test\nhttps://second.test\n") == "https://first.test")
        #expect(LinkPreview.firstLink(in: "\n  \nhttps://second.test") == "https://second.test")
        #expect(LinkPreview.firstLink(in: "") == nil)
        // Same link twice
        #expect(LinkPreview.firstLink(in: "https://same.test\nhttps://same.test") == "https://same.test")
        // Link in code is not extracted
        let codeHTML = "<p><code>https://in-code.test</code></p><pre><code>https://in-pre.test</code></pre><p><a href=\"https://real.test\">ok</a></p>"
        #expect(LinkPreview.extractLinks(from: codeHTML) == "https://real.test")
        // Also an <a> inside <code>
        let linkedCodeHTML = "<p><code><a href=\"https://code-a.test\">x</a></code></p>"
        #expect(LinkPreview.extractLinks(from: linkedCodeHTML) == "")
        // Mail link skipped
        #expect(!LinkPreview.isSafePreviewLink("mailto:alice@example.com", siteURL: site))
        #expect(!LinkPreview.isSafePreviewLink("javascript:alert(1)", siteURL: site))
        // Site's own app paths skipped, public pages allowed
        #expect(!LinkPreview.isSafePreviewLink("http://raven-mac.localhost:8018/raven/Acme/general", siteURL: site))
        #expect(!LinkPreview.isSafePreviewLink("http://raven-mac.localhost:8018/private/files/a.png", siteURL: site))
        #expect(!LinkPreview.isSafePreviewLink("http://raven-mac.localhost:8018/app/user", siteURL: site))
        #expect(LinkPreview.isSafePreviewLink("https://frappe.io/blog", siteURL: site))
        // Rickroll skipped
        #expect(!LinkPreview.isSafePreviewLink("https://www.youtube.com/watch?v=dQw4w9WgXcQ", siteURL: site))
        // safeOpenURL always uses the message's own link
        let opened = LinkPreview.safeOpenURL(messageLink: "https://good.example/page")
        #expect(opened?.absoluteString == "https://good.example/page")
        #expect(LinkPreview.safeOpenURL(messageLink: "javascript:alert(1)") == nil)
    }

    @Test func hostileTextAndEmptyTitle() {
        let htmlTitle = "<b>Hello</b> <script>alert(1)</script> \u{202E}rtl\u{202C} \u{0000}end"
        let cleaned = LinkPreview.cleanText(htmlTitle)
        #expect(!cleaned.contains("\u{202E}"))
        #expect(!cleaned.contains("\u{202C}"))
        #expect(!cleaned.contains("\u{0000}"))
        #expect(cleaned.contains("Hello"))

        let huge = String(repeating: "a", count: 5000)
        #expect(LinkPreview.cleanText(huge).count == 500)

        let empty = LinkPreview(url: "https://x.test/", title: "   \u{202E}  ")
        #expect(!empty.isDisplayable)
    }

    @Test(arguments: [
        "http://example.com/a.png",
        "file:///etc/passwd",
        "data:image/png;base64,abc",
        "https://user:pass@example.com/a.png",
        "https://localhost/a.png",
        "https://foo.localhost/a.png",
        "https://printer.local/a.png",
        "https://service.internal/a.png",
        "https://127.0.0.1/a.png",
        "https://127.1/a.png",
        "https://10.0.0.1/a.png",
        "https://172.16.5.4/a.png",
        "https://192.168.1.1/a.png",
        "https://169.254.169.254/latest/meta-data/",
        "https://0.0.0.0/a.png",
        "https://[::1]/a.png",
        "https://[fc00::1]/a.png",
        "https://[fe80::1]/a.png",
        "https://[::ffff:127.0.0.1]/a.png",
        "https://2130706433/a.png",
        "https://0x7f000001/a.png",
        "https://intranet/a.png",
    ])
    func forbiddenForeignImageURLsAreBlocked(_ raw: String) throws {
        let url = try #require(URL(string: raw))
        #expect(!PreviewImagePolicy.isAllowedForeignURL(url))
    }

    @Test func allowedForeignImageURLPasses() throws {
        let url = try #require(URL(string: "https://frappe.io/files/preview.webp?v=1"))
        #expect(PreviewImagePolicy.isAllowedForeignURL(url))
    }

    @Test func fetcherBlocksRedirectToLocalhostAndSchemeDowngradeAndOversizedAndNeverSendsSecrets() async throws {
        PreviewImageURLProtocol.reset()
        let fetcher = PreviewImageFetcher(maxBytes: 1024, timeout: 0.5, protocolClasses: [PreviewImageURLProtocol.self])

        // 1. Forbidden initial URL makes 0 requests
        await #expect(throws: PreviewImageFetcher.FetchError.blockedURL) {
            _ = try await fetcher.data(from: URL(string: "https://localhost/secret.png")!)
        }
        #expect(PreviewImageURLProtocol.requests.isEmpty)

        // 2. Redirect to localhost makes 0 requests to localhost
        PreviewImageURLProtocol.reset()
        await #expect(throws: PreviewImageFetcher.FetchError.blockedURL) {
            _ = try await fetcher.data(from: URL(string: "https://redir-local.example.com/img.png")!)
        }
        #expect(PreviewImageURLProtocol.requests.map(\.url?.host) == ["redir-local.example.com"])

        // 3. Redirect to http:// makes 0 requests to http target
        PreviewImageURLProtocol.reset()
        await #expect(throws: PreviewImageFetcher.FetchError.blockedURL) {
            _ = try await fetcher.data(from: URL(string: "https://redir-http.example.com/img.png")!)
        }
        #expect(PreviewImageURLProtocol.requests.map(\.url?.host) == ["redir-http.example.com"])

        // 4. Oversized body (> maxBytes) fails with tooLarge
        PreviewImageURLProtocol.reset()
        await #expect(throws: PreviewImageFetcher.FetchError.tooLarge) {
            _ = try await fetcher.data(from: URL(string: "https://huge.example.com/img.png")!)
        }

        // 5. Slow / never-ending request times out
        PreviewImageURLProtocol.reset()
        await #expect(throws: (any Error).self) {
            _ = try await fetcher.data(from: URL(string: "https://slow.example.com/img.png")!)
        }

        // 6. SVG/HTML content type rejected
        PreviewImageURLProtocol.reset()
        await #expect(throws: PreviewImageFetcher.FetchError.badContentType) {
            _ = try await fetcher.data(from: URL(string: "https://svg.example.com/img.svg")!)
        }

        // 7. Valid fetch sends NO Authorization, NO Cookie, NO Referer
        PreviewImageURLProtocol.reset()
        let data = try await fetcher.data(from: URL(string: "https://ok.example.com/img.png")!)
        #expect(data == Data([1, 2, 3, 4]))
        let req = try #require(PreviewImageURLProtocol.requests.first)
        #expect(req.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(req.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(req.value(forHTTPHeaderField: "Referer") == nil)
    }

    @Test func siteHTTPNeverSendsTokenToForeignOrigin() async throws {
        let host = "origincheck.links.test"
        let foreignHost = "cdn.other-origin.test"
        StubProtocol.answer(foreignHost) { _ in .init(body: "PNG") }
        let c = client(host) { _ in .init(body: "OK") }
        _ = try await c.data(at: "https://\(foreignHost)/private/files/secret.png")
        let foreignReq = try #require(StubProtocol.seen(foreignHost).first)
        #expect(foreignReq.authorization == nil)
    }
}

private nonisolated final class PreviewImageURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = OSAllocatedUnfairLock(initialState: [URLRequest]())
    static var requests: [URLRequest] { lock.withLock { $0 } }
    static func reset() { lock.withLock { $0 = [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.lock.withLock { $0.append(request) }
        guard let url = request.url, let host = url.host else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        switch host {
        case "redir-local.example.com":
            let resp = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": "https://127.0.0.1/secret"])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: "https://127.0.0.1/secret")!), redirectResponse: resp)
        case "redir-http.example.com":
            let resp = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": "http://cdn.example.com/a.png"])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: "http://cdn.example.com/a.png")!), redirectResponse: resp)
        case "huge.example.com":
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(repeating: 0xAB, count: 2048))
            client?.urlProtocolDidFinishLoading(self)
        case "slow.example.com":
            // Intentionally never responds: tests timeout.
            break
        case "svg.example.com":
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/svg+xml"])!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("<svg/>".utf8))
            client?.urlProtocolDidFinishLoading(self)
        default:
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data([1, 2, 3, 4]))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
