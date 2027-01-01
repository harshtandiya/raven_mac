#if DEBUG
import Foundation
import RavenKit

extension SelfTest {
    static func checkTyping() async {
        let session = syntheticSession()
        session.select("general")
        func typers(_ ids: [String], in id: String = "general") -> String? {
            session.handle(.typersChanged(channelID: id, userIDs: ids))
            return session.typingText(in: id)
        }
        check("typing: one person", typers(["u1"]) == "Bob is typing")
        check("typing: two", typers(["u1", "u2"]) == "Bob and Carol are typing")
        check("typing: three", typers(["u1", "u2", "u3"]) == "Bob, Carol and 1 other are typing")
        check("typing: four", typers(["u1", "u2", "u3", "u4"]) == "Bob, Carol and 2 others are typing")
        check("typing: not me", typers(["u0"]) == nil && typers(["u0", "u1"]) == "Bob is typing")
        check("typing: somebody unknown", typers(["x"]) == "Someone is typing")
        check("typing: a conversation that is not open", typers(["u1"], in: "design") == nil)
        check("typing: the server is asked again while somebody types", session.hasTimer("typers general"))
        check("typing: nobody any more", typers([]) == nil && !session.hasTimer("typers general"))

        _ = typers(["u1"])
        session.select("design")
        check("typing: gone after leaving", session.typerIDs.isEmpty && !session.hasTimer("typers general"))
        _ = typers(["u1"], in: "design")
        session.handle(.disconnected)
        check("typing: gone with the connection", session.typerIDs.isEmpty)

        session.noteTyping("H", in: "design")
        check("typing: the first key says so", session.typingIn == "design" && session.hasTimer("typing"))
        session.noteTyping("", in: "design")
        check("typing: an empty composer ends it", session.typingIn == nil && !session.hasTimer("typing"))
        session.noteTyping("H", in: "design")
        session.select("general")
        check("typing: leaving ends it", session.typingIn == nil)
        session.noteTyping("H", in: "general")
        session.setForChecks(window: loadedWindowForTyping(), in: "general")
        session.drafts["general"] = .init(text: "Hi")
        session.send(in: "general")
        check("typing: sending ends it", session.typingIn == nil && session.drafts["general"] == nil)
        session.noteTyping("H", in: "general")
        await wait("typing: a pause ends it") { session.typingIn == nil }
        session.stop()
    }

    private static func loadedWindowForTyping() -> ChannelWindow {
        var window = ChannelWindow()
        _ = window.beginLoad()
        window.finishLoad([message(1)], hasOlder: false)
        return window
    }

    /// Nothing is sent but the typing itself, so there is nothing to delete.
    static func checkTypingLive(_ aliceLogin: Credentials, _ bobLogin: Credentials, room: String) async {
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier())
        else { return check("typing live: both sessions open", false) }
        alice.start()
        bob.start()
        alice.select(room)
        bob.select(room)
        // Joining the room has no answer, so Bob types until Alice sees it.
        func bobTypes(_ name: String) async {
            let deadline = ContinuousClock.now + .seconds(20)
            while alice.typerIDs[room] != [bob.me.id], ContinuousClock.now < deadline {
                bob.stopTyping()
                bob.noteTyping("H", in: room)
                await wait(until: { alice.typerIDs[room] == [bob.me.id] }, for: .seconds(1))
            }
            check(name, alice.typerIDs[room] == [bob.me.id])
        }
        await bobTypes("typing live: alice sees that bob types")
        check("typing live: bob does not see himself", bob.typerIDs.isEmpty)
        await wait("typing live: and that he stopped") { alice.typerIDs[room] == nil && bob.typingIn == nil }

        // Alice comes back while Bob types: the server answers her question.
        alice.closeConversation()
        bob.noteTyping("H", in: room)
        try? await Task.sleep(for: .milliseconds(500))
        alice.select(room)
        await wait("typing live: who opens the channel later sees it too") { alice.typerIDs[room] == [bob.me.id] }

        // Bob's app ends in the middle of a word.
        await bobTypes("typing live: bob types again")
        bob.stop()
        await wait("typing live: logging out ends it") { alice.typerIDs[room] == nil }
        alice.stop()
    }
}
#endif
