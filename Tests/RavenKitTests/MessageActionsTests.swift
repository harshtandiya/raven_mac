import Foundation
import Testing
@testable import RavenKit

/// The calls behind a message's menu.
struct MessageActionsTests {
    private func client(_ host: String, _ message: String) -> RavenClient {
        StubProtocol.answer(host) { _ in .init(body: #"{"message": \#(message)}"#) }
        return RavenClient(
            credentials: Credentials(siteURL: URL(string: "https://\(host)")!, apiKey: "key", apiSecret: "s"),
            session: StubProtocol.session)
    }

    @Test func aLinkHasTheIDEncoded() {
        #expect(client("link.actions.test", "null").messageURL("a/b ?#é").absoluteString
            == "https://link.actions.test/raven/message/a%2Fb%20%3F%23%C3%A9")
    }

    @Test func savingSaysYesAndNo() async throws {
        let client = client("save.actions.test", #""message saved""#)
        try await client.setSaved(true, messageID: "m")
        try await client.setSaved(false, messageID: "m")
        let bodies = try StubProtocol.seen("save.actions.test").map {
            try JSONDecoder().decode([String: String].self, from: Data($0.body.utf8))
        }
        #expect(bodies == [["message_id": "m", "add": "Yes"], ["message_id": "m", "add": "No"]])
    }

    @Test func markingAnswersWithTheNewPosition() async throws {
        let answer = try await client("mark.actions.test", #"{"unread_count": 3, "last_visit": "2026-12-31 10:00:00.999999"}"#)
            .markUnread(from: "m", in: "c")
        #expect(answer == (3, "2026-12-31 10:00:00.999999"))
        // What the server answers where it did nothing.
        await #expect(throws: RavenError.badResponse) {
            _ = try await client("nomark.actions.test", "null").markUnread(from: "m", in: "c")
        }
    }

    @Test func forwardingNamesEachReceiver() async throws {
        let client = client("forward.actions.test", #""messages forwarded""#)
        try await client.forward("m", to: [.user("a@x"), .channel("c")])
        let body = try #require(StubProtocol.seen("forward.actions.test").first?.body)
        let sent = try #require(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        #expect(sent["message_id"] as? String == "m")
        #expect(sent["message_receivers"] as? [[String: String]] == [["type": "User", "name": "a@x"], ["type": "Channel", "name": "c"]])
    }

    @Test func pinningTogglesAndListsMessages() async throws {
        try await client("pin.actions.test", #""Ok""#).togglePin("m", in: "c")
        let body = try #require(StubProtocol.seen("pin.actions.test").first?.body)
        #expect(try JSONDecoder().decode([String: String].self, from: Data(body.utf8)) == ["channel_id": "c", "message_id": "m"])
        let list = client("pins.actions.test", #"[{"name": "m", "channel_id": "c", "owner": "o", "creation": "1"}, {}]"#)
        #expect(try await list.pinnedMessages(in: "c").map(\.id) == ["m"])
    }

    @Test func readersKeepTheirOrder() async throws {
        #expect(try await client("read.actions.test", #"[{"user_id": "b"}, {}, {"user_id": "a"}]"#).readers(of: "m") == ["b", "a"])
    }

    @Test(arguments: [
        (#""[\"a@x\", \"b@x\"]""#, Set(["a@x", "b@x"])), ("null", []), (#""""#, []), (#""[]""#, []), (#""{broken""#, []),
    ] as [(String, Set<String>)])
    func savedByIsAListAsText(text: String, users: Set<String>) {
        let row = WireObject(#"{"name": "m", "channel_id": "c", "owner": "o", "creation": "1", "_liked_by": \#(text)}"#)
        #expect(row.flatMap { Message($0) }?.savedBy == users)
        guard case .messageSaved("c", "m", let told) = RealtimeEvent(
            name: "message_saved", payload: WireObject(#"{"channel_id": "c", "message_id": "m", "liked_by": \#(text)}"#))
        else { Issue.record("no event"); return }
        #expect(told == users)
    }
}
