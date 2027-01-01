import Foundation
import Testing
@testable import RavenKit

struct SearchTests {
    private func client(_ host: String, _ handler: @escaping StubProtocol.Handler) -> RavenClient {
        StubProtocol.answer(host, handler)
        let credentials = Credentials(siteURL: URL(string: "https://\(host)")!, apiKey: "key", apiSecret: "secret")
        return RavenClient(credentials: credentials, session: StubProtocol.session)
    }

    // MARK: Snippet parsing (hostile input)

    @Test func marksOnlyPairedMarkTags() {
        #expect(SearchSnippet.parse("hello <mark>world</mark>!", highlighted: true) == [
            .init(text: "hello ", isMarked: false),
            .init(text: "world", isMarked: true),
            .init(text: "!", isMarked: false),
        ])
    }

    @Test func leavesHTMLTagsAndEntitiesLiteral() {
        let raw = "<b>x</b> &lt; <mark>hi</mark> &amp;lt; <script>alert(1)</script>"
        let parsed = SearchSnippet.parse(raw, highlighted: true)
        #expect(parsed == [
            .init(text: "<b>x</b> &lt; ", isMarked: false),
            .init(text: "hi", isMarked: true),
            .init(text: " &amp;lt; <script>alert(1)</script>", isMarked: false),
        ])
        #expect(SearchSnippet.plain(raw, highlighted: true) == "<b>x</b> &lt; hi &amp;lt; <script>alert(1)</script>")
    }

    @Test func leavesUnpairedNestedAndEmptyMarksLiteral() {
        #expect(SearchSnippet.parse("a <mark>unclosed", highlighted: true) == [
            .init(text: "a <mark>unclosed", isMarked: false),
        ])
        #expect(SearchSnippet.parse("a </mark>b", highlighted: true) == [
            .init(text: "a </mark>b", isMarked: false),
        ])
        #expect(SearchSnippet.parse("a <mark></mark> b", highlighted: true) == [
            .init(text: "a <mark></mark> b", isMarked: false),
        ])
        #expect(SearchSnippet.parse("<mark><mark>hit</mark></mark>", highlighted: true) == [
            .init(text: "<mark>", isMarked: false),
            .init(text: "hit", isMarked: true),
            .init(text: "</mark>", isMarked: false),
        ])
        #expect(SearchSnippet.parse("<mark>typed</mark> <b>bold</b>", highlighted: false) == [
            .init(text: "<mark>typed</mark> <b>bold</b>", isMarked: false),
        ])
    }

    // MARK: Requests & decoding

    @Test func spacesOnlyQueryWithoutFiltersMakesNoRequest() async throws {
        let client = client("search-empty.test") { _ in .init(body: #"{"message": []}"#) }
        let page = try await client.search(SearchQuery(text: "   \t\n "))
        #expect(page.results.isEmpty && !page.hasMore)
        #expect(StubProtocol.seen("search-empty.test").isEmpty)
        #expect(!SearchQuery(kind: .files).isEmpty)
        #expect(!SearchQuery(kind: .links).isEmpty)
        #expect(SearchQuery(kind: .messages).isEmpty)
    }

    @Test func sqliteSearchUsesDocIDCursorAndFilters() async throws {
        let client = client("search-msg.test") { _ in
            .init(body: #"""
            {"message": [
              {"id": "Raven Message:m2", "name": "m2", "content": "<b>x</b> <mark>hi</mark>", "channel_id": "t1", "parent_channel_id": "general", "is_thread_message": 1, "is_thread": 0, "is_direct_message": 0, "author": "bob@example.com", "creation": "2026-12-31 10:00:00.000000", "message_type": "Text"}
            ]}
            """#)
        }
        let first = try await client.search(
            SearchQuery(text: "hi", kind: .messages, authorID: "bob@example.com", channelID: "general"),
            limit: 1
        )
        #expect(first.hasMore)
        #expect(first.results.count == 1)
        let row = first.results[0]
        #expect(row.messageID == "m2")
        #expect(row.cursorID == "Raven Message:m2")
        #expect(row.channelID == "t1")
        #expect(row.parentChannelID == "general")
        #expect(row.isThreadMessage)
        #expect(row.isHighlighted)
        #expect(first.nextCursor == SearchCursor(creation: "2026-12-31 10:00:00.000000", id: "Raven Message:m2"))

        _ = try await client.search(SearchQuery(text: "hi"), after: first.nextCursor, limit: 1)
        let seen = StubProtocol.seen("search-msg.test")
        #expect(seen.count == 2)
        #expect(seen[0].url.contains("raven.api.search.sqlite_search?"))
        #expect(seen[0].url.contains("query=hi"))
        #expect(seen[1].url.contains("cursor_creation=2026-12-31%2010%3A00%3A00.000000"))
        #expect(seen[1].url.contains("cursor_id=Raven%20Message%3Am2"))
    }

    @Test func filterOnlySearchOmitsQueryAndDisablesHighlighting() async throws {
        let client = client("search-filter.test") { _ in
            .init(body: #"""
            {"message": [
              {"id": "Raven Message:m1", "name": "m1", "content": "<mark>literal</mark>", "channel_id": "general", "author": "alice@example.com", "creation": "2026-12-31 10:00:00", "message_type": "Text"}
            ]}
            """#)
        }
        let page = try await client.search(SearchQuery(text: "   ", authorID: "alice@example.com"))
        #expect(page.results.count == 1)
        #expect(!page.results[0].isHighlighted)
        #expect(SearchSnippet.parse(page.results[0].snippet, highlighted: page.results[0].isHighlighted) == [
            .init(text: "<mark>literal</mark>", isMarked: false),
        ])
        let url = StubProtocol.seen("search-filter.test")[0].url
        #expect(!url.contains("query="))
        #expect(url.contains("owner"))
    }

    @Test func filesAndLinksRouteToExpectedEndpoints() async throws {
        let client = client("search-kinds.test") { url in
            if url.path().contains("get_channel_files") {
                return .init(body: #"{"message": [{"id": "f1", "internal_link": "/private/files/spec.pdf?fid=1", "message_type": "File", "file_size": 2048, "author": "bob@example.com", "creation": "2026-12-31 10:00:00"}]}"#)
            } else if url.path().contains("search_links") {
                return .init(body: #"{"message": [{"id": "l1", "channel_id": "general", "creation": "2026-12-31 10:00:00", "author": "alice@example.com", "url": "https://example.com", "title": "Example", "site_name": "example.com", "is_thread": 0, "is_direct_message": 0}]}"#)
            }
            return .init(body: #"{"message": [{"id": "Raven Message:f2", "name": "f2", "title": "<mark>report</mark>.pdf", "content": "", "internal_link": "/private/files/report.pdf", "file_type": "PDF", "file_size": 100, "channel_id": "general", "author": "bob@example.com", "creation": "2026-12-31 09:00:00", "message_type": "File"}]}"#)
        }
        let chFiles = try await client.search(SearchQuery(text: "spec", kind: .files, channelID: "general"))
        #expect(chFiles.results.first?.fileName == "spec.pdf")
        #expect(chFiles.results.first?.fileType == "PDF")
        #expect(chFiles.results.first?.fileSize == 2048)

        let allFiles = try await client.search(SearchQuery(text: "report", kind: .files))
        #expect(allFiles.results.first?.fileName == "report.pdf")
        #expect(allFiles.results.first?.cursorID == "Raven Message:f2")

        let links = try await client.search(SearchQuery(text: "example", kind: .links), after: SearchCursor(offset: 10), limit: 5)
        #expect(links.results.first?.linkURL == "https://example.com")
        #expect(links.results.first?.linkTitle == "Example")
        #expect(links.nextCursor?.offset == 11)

        let urls = StubProtocol.seen("search-kinds.test").map(\.url)
        #expect(urls[0].contains("get_channel_files"))
        #expect(urls[1].contains("sqlite_search"))
        #expect(urls[2].contains("search_links"))
        #expect(urls[2].contains("start_after=10"))
    }

    @Test(arguments: [
        "\"quoted", "*", "-", "AND", "NEAR(", "%", "👋", "नमस्ते",
        String(repeating: "a", count: 500), "!@#$^&*()"
    ])
    func specialQueriesEncodeCleanly(query: String) async throws {
        let client = client("search-special.test") { _ in .init(body: #"{"message": []}"#) }
        let page = try await client.search(SearchQuery(text: query))
        #expect(page.results.isEmpty)
    }

    @Test func aroundAndAfterPagesDecodeHasNewerAndReverseOrder() async throws {
        let client = client("search-stream.test") { _ in
            .init(body: #"{"message": {"messages": [{"name": "c", "owner": "u", "creation": "3"}, {"name": "b", "owner": "u", "creation": "2"}], "has_old_messages": true, "has_new_messages": true}}"#)
        }
        let around = try await client.messages(in: "general", around: "b", limit: 2)
        #expect(around.messages.map(\.id) == ["b", "c"] && around.hasOlder && around.hasNewer)
        let after = try await client.messages(in: "general", after: "a", limit: 2)
        #expect(after.messages.map(\.id) == ["b", "c"] && after.hasNewer)
        let urls = StubProtocol.seen("search-stream.test").map(\.url)
        #expect(urls[0].contains("base_message=b") && urls[0].contains("update_last_visit=false"))
        #expect(urls[1].contains("get_newer_messages") && urls[1].contains("from_message=a") && urls[1].contains("include_from_message=false"))
    }

    @Test func mapsSearchErrorsToPlainWords() {
        #expect(RavenClient.searchErrorMessage(for: RavenError.offline).contains("connection"))
        #expect(RavenClient.searchErrorMessage(for: RavenError.server(status: 404, message: "Not Found")) == "Search isn't available on this site.")
        #expect(RavenClient.searchErrorMessage(for: RavenError.server(status: 417, message: "module 'raven.api.search' has no attribute 'sqlite_search'")) == "Search isn't available on this site.")
        #expect(RavenClient.searchErrorMessage(for: RavenError.server(status: 417, message: "Search index does not exist. Please build the index first.")).contains("still being set up"))
        #expect(RavenClient.searchErrorMessage(for: RavenError.server(status: 417, message: "Invalid search filter: bogus")) == "Invalid search filter: bogus")
    }
}
