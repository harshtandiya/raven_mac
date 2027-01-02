import Foundation
import Testing
@testable import RavenKit

struct KlipyTests {
    /// As `raven.html` has it: the boot as JSON, then that text as a JSON string.
    private static func page(_ boot: [String: Any]) throws -> Data {
        let inner = String(decoding: try JSONSerialization.data(withJSONObject: boot), as: UTF8.self)
        let literal = String(decoding: try JSONSerialization.data(withJSONObject: inner, options: .fragmentsAllowed), as: UTF8.self)
        return Data("<script>window.csrf_token = 'x';\n frappe.boot = JSON.parse(\(literal));\n</script>".utf8)
    }

    private static func gif(
        slug: String = "s1", title: String = "Hi", url: String = "https://static.klipy.com/a.webp",
        width: Any = 200.4, height: Any = 100
    ) -> [String: Any] {
        let file: [String: Any] = ["url": url, "width": width, "height": height]
        return ["slug": slug, "title": title, "file": ["sm": ["webp": file], "md": ["webp": file]]]
    }

    @Test func bootKeepsTheKeyAndTheIdOnly() throws {
        let boot: [String: Any] = [
            "klipy_api_key": "k\"1\\", "raven_klipy_customer_id": "abc", "user": ["name": "a@b.c"],
            "note": "frappe.boot = JSON.parse(\"{}\") \" </p> प्रिया",
        ]
        #expect(WebBoot(page: try Self.page(boot))?.klipy == KlipyConfig(apiKey: "k\"1\\", customerID: "abc"))
        #expect(WebBoot(page: try Self.page(["klipy_api_key": "k"]))?.klipy == KlipyConfig(apiKey: "k"))
    }

    @Test func noGifsForGuestsMissingKeysAndBrokenPages() throws {
        for boot: [String: Any] in [
            [:], ["klipy_api_key": ""], ["klipy_api_key": 5], ["klipy_api_key": ".."], ["klipy_api_key": ["k"]],
            ["klipy_api_key": "k", "user": ["name": "Guest"]],
        ] {
            #expect(WebBoot(page: try Self.page(boot))?.klipy == nil)
        }
        for text in [
            "", "<html><form>Login</form></html>", "frappe.boot = JSON.parse(", "frappe.boot = JSON.parse(\"",
            "frappe.boot = JSON.parse(\"\\", "frappe.boot = JSON.parse(\"{}", "frappe.boot = JSON.parse(\"[1]\");",
            "frappe.boot = JSON.parse(\"not json\");", "frappe.boot = JSON.parse(x);",
            "frappe.boot = JSON.parse(\"" + String(repeating: "[", count: 100_000) + "\");",
        ] {
            #expect(WebBoot(page: Data(text.utf8)) == nil)
        }
    }

    @Test func theBootSaysWhetherThereIsARecap() throws {
        func shows(_ boot: [String: Any]) throws -> Bool? { WebBoot(page: try Self.page(boot))?.showsYearRecap }
        #expect(try shows(["raven_show_year_recap": 1]) == true)
        #expect(try shows(["raven_show_year_recap": 0]) == false)
        // A Raven that does not say.
        #expect(try shows([:]) == true)
        #expect(try shows(["raven_show_year_recap": 1, "user": ["name": "Guest"]]) == nil)
    }

    @Test func thePageIsFetchedWithTheLoginAndNamedPathsStillAreNot() async throws {
        let host = "klipy-page.test"
        let body = String(decoding: try Self.page(["klipy_api_key": "k"]), as: UTF8.self)
        StubProtocol.answer(host) { _ in .init(headers: ["Set-Cookie": "sid=1"], body: body) }
        let credentials = Credentials(siteURL: URL(string: "https://\(host)")!, apiKey: "key", apiSecret: "secret")
        let client = RavenClient(credentials: credentials, session: StubProtocol.session)
        #expect(try await client.webBoot()?.klipy?.apiKey == "k")
        _ = try await client.data(at: "/raven")
        let seen = StubProtocol.seen(host)
        #expect(seen.map(\.url) == ["https://\(host)/raven", "https://\(host)/raven"])
        #expect(seen.map(\.authorization) == ["token key:secret", nil])
        #expect(StubProtocol.session.configuration.httpCookieStorage == nil)
        #expect(!StubProtocol.session.configuration.httpShouldSetCookies)
    }

    @Test func requestsCarryTheKeyAndTheCustomerIdAndNothingElse() async throws {
        let host = "api.klipy.com"
        let reply = try JSONSerialization.data(withJSONObject: ["data": ["data": [Self.gif()], "has_next": true]])
        let body = String(decoding: reply, as: UTF8.self)
        StubProtocol.answer(host) { url in .init(status: url.absoluteString.contains("limited") ? 429 : 200, body: body) }
        let client = KlipyClient(KlipyConfig(apiKey: "a/b", customerID: "cust"), session: StubProtocol.session)
        let page = try await client.gifs("  ", page: 1)
        #expect(page.hasNext && page.items.map(\.slug) == ["s1"])
        _ = try await client.gifs(" a&b c ", page: 2)
        await client.share("s 1", query: "hey")
        await #expect(throws: KlipyError(status: 429)) { try await client.gifs("limited", page: 1) }

        let seen = StubProtocol.seen(host)
        let base = "https://api.klipy.com/api/v1/a%2Fb/gifs/"
        let locale = Locale.current.region.map { "&locale=\($0.identifier.lowercased())" } ?? ""
        #expect(seen.map(\.url).prefix(3) == [
            "\(base)trending?page=1&per_page=24&customer_id=cust\(locale)",
            "\(base)search?page=2&per_page=24&q=a%26b%20c&customer_id=cust\(locale)",
            "\(base)share/s%201",
        ])
        #expect(seen.allSatisfy { $0.authorization == nil })
        #expect(seen[2].method == "POST")
        let shared = try JSONSerialization.jsonObject(with: Data(seen[2].body.utf8)) as? [String: String]
        #expect(shared == ["q": "hey", "customer_id": "cust"])
        let configuration = KlipyClient.sharedSession.configuration
        #expect(configuration.httpCookieStorage == nil && !configuration.httpShouldSetCookies && configuration.urlCredentialStorage == nil)
    }

    @Test func mediaOnlyFromKlipysHostsOverTLS() async throws {
        for good in ["https://static.klipy.com/a", "https://static1.klipy.com/a.gif?x=1&y=2", "https://STATIC2.klipy.com/a"] {
            #expect(KlipyClient.mediaURL(good) != nil, "\(good)")
        }
        for bad in [
            "http://static.klipy.com/a", "https://klipy.com/a", "https://static.klipy.com.evil.com/a",
            "https://evil.com/https://static.klipy.com/a", "https://static.klipy.com@evil.com/a",
            "https://evil.com@static.klipy.com/a", "https://evil.com\\@static.klipy.com/a", "https://static.klipy.com:8/a",
            "https://static.klipy.com/a b", " https://static.klipy.com/a", "//static.klipy.com/a", "data:image/gif;base64,R0", "",
        ] {
            #expect(KlipyClient.mediaURL(bad) == nil, "\(bad)")
            #expect(KlipyGif(Self.gif(url: bad)) == nil, "\(bad)")
        }
        let client = KlipyClient(KlipyConfig(apiKey: "k"), session: StubProtocol.session)
        await #expect(throws: KlipyError.self) { try await client.media("https://evil.com/a") }
    }

    @Test func messageHtmlIsTheWebAppsWithEverythingEscaped() throws {
        let gif = try #require(KlipyGif(Self.gif(
            slug: "a\"><script>", title: "Tom & \"Jerry\" <3 >", url: "https://static.klipy.com/a.webp?x=1&y=2")))
        #expect(gif.html == """
            <p><img data-type="gif" src="https://static.klipy.com/a.webp?x=1&amp;y=2" \
            alt="Tom &amp; &quot;Jerry&quot; &lt;3 &gt;" width="200" height="100" data-klipy-slug="a&quot;&gt;&lt;script&gt;"></p>
            """)
        #expect(MessageHTML.parse(gif.html) == [.image(path: "https://static.klipy.com/a.webp?x=1&y=2", alt: "Tom & \"Jerry\" <3 >", isGIF: true, size: .init(width: 200, height: 100))])
        // The composer has no picture, so a message with a GIF is never edited here and cannot lose it.
        #expect(MessageHTML.inspectForEdit(gif.html) == .unavailable)
        #expect(MessageHTML.inspectForEdit("<p>hello</p>" + gif.html) == .unavailable)
        for size: Any in [0, -1, "5", true, 1e300, NSNull()] {
            let gif = try #require(KlipyGif(Self.gif(width: size, height: size)))
            #expect(!gif.html.contains("width=") && !gif.html.contains("height="), "\(size)")
        }
    }

    @Test func hostileAnswers() async throws {
        let webpOnKlipy: [String: Any] = ["url": "https://static.klipy.com/a"]
        for value: Any in [
            "text", 1, [1], ["slug": "s"], ["slug": 1, "file": [:]], ["slug": "s", "file": ["sm": ["webp": webpOnKlipy]]],
            ["slug": "s", "file": ["sm": ["webp": "x"], "md": ["webp": webpOnKlipy]]],
        ] {
            #expect(KlipyGif(value) == nil, "\(value)")
        }
    }
}
