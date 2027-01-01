import Foundation
import Testing
@testable import RavenKit

@Suite(.serialized)
struct DownloadTests {
    private static let secret = "download-s3cr3t"

    private func client(_ host: String, _ handler: @escaping StubProtocol.Handler) -> RavenClient {
        StubProtocol.answer(host, handler)
        let credentials = Credentials(siteURL: URL(string: "https://\(host)")!, apiKey: "key", apiSecret: Self.secret)
        return RavenClient(credentials: credentials, session: StubProtocol.session)
    }

    @Test func writesTheBodyToDiskWithTheTokenOnlyForItsOwnPrivateFiles() async throws {
        let c = client("dl.test") { _ in .init(body: "the bytes") }
        StubProtocol.answer("other.test") { _ in .init(body: "foreign") }

        let file = try await c.download("/private/files/a b#1.txt")
        defer { try? FileManager.default.removeItem(at: file) }
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(file.isFileURL && text == "the bytes")
        let own = try #require(StubProtocol.seen("dl.test").last)
        #expect(own.url == "https://dl.test/private/files/a%20b%231.txt")
        #expect(own.authorization == "token key:\(Self.secret)")

        let foreign = try await c.download("https://other.test/private/files/x.pdf")
        try? FileManager.default.removeItem(at: foreign)
        #expect(StubProtocol.seen("other.test").last?.authorization == nil)

        // A message can name an API method as its file.
        try? FileManager.default.removeItem(at: try await c.download("/api/method/logout?cmd=x"))
        #expect(StubProtocol.seen("dl.test").last?.authorization == nil)

        await #expect(throws: RavenError.badResponse) { try await c.download("http://other.test/plain.txt") }
    }

    @Test func dropsTheTokenWhenTheSiteSendsTheFileElsewhere() async throws {
        let c = client("redirect-dl.test") { _ in .init(status: 302, headers: ["Location": "https://bucket.test/f"]) }
        StubProtocol.answer("bucket.test") { _ in .init(body: "from the bucket") }
        // The stub cancels after it asked to redirect; what matters is what went to the other host.
        _ = try? await c.download("/private/files/f.txt")
        for seen in StubProtocol.seen("bucket.test") { #expect(seen.authorization == nil) }
    }

    @Test func refusalsGiveTheServersWordsAndLeaveNoFile() async throws {
        let before = Self.temporaryDownloads()
        let forbidden = client("dl403.test") { _ in .init(status: 403, body: #"{"exception": "a.E: token key:\#(Self.secret) may not"}"#) }
        let error = await #expect(throws: RavenError.self) { try await forbidden.download("/private/files/a.txt") }
        #expect(!"\(try #require(error))".contains(Self.secret))
        let gone = client("dl404.test") { _ in .init(status: 404, body: "") }
        let missing = await #expect(throws: RavenError.self) { try await gone.download("/private/files/a.txt") }
        guard case .server(404, _) = try #require(missing) else { Issue.record("not a 404"); return }
        // The two error pages this code was handed are gone again.
        #expect(Self.temporaryDownloads().subtracting(before) == [])
        let offline = client("dloff.test") { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: RavenError.offline) { try await offline.download("/private/files/a.txt") }
    }

    private static func temporaryDownloads() -> Set<String> {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path())) ?? []
        return Set(all.filter { $0.hasPrefix("CFNetworkDownload") })
    }
}
