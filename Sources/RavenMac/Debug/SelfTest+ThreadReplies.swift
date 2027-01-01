#if DEBUG
import Foundation
import RavenKit

extension SelfTest {
    static func checkThreadReplies() async {
        let thread = "dm1-2"
        func at(_ number: Int) -> String { reply(number, in: thread).createdAt }
        func row(_ number: Int, type: String = "Text") -> String {
            #"{"name": "\#(thread)-\#(number)", "channel_id": "\#(thread)", "owner": "u1", "message_type": "\#(type)", "text": "<p>Hi</p>", "content": "Hi", "creation": "\#(at(number))"}"#
        }
        func serve(_ rows: [String], me: String = "{}") {
            FakeSite.answer("get_messages", #"{"messages": [\#(rows.joined(separator: ","))], "has_old_messages": false, "has_new_messages": false}"#)
            FakeSite.answer("get_thread_details", #"{"members": {"u0": \#(me), "u1": {}}, "message_count": 1}"#)
            FakeSite.answer("get_unread_threads", "[]")
        }
        /// The ids that were posted, once the questions about the reply are answered.
        func posted(_ number: Int, by sender: String = "u1", in session: Session, asks: Bool = true) async -> Set<String> {
            let before = FakeSite.count("get_thread_details")
            session.handle(.unreadThread(threadID: thread, senderID: sender, at: at(number)))
            if asks { await wait(until: { FakeSite.count("get_thread_details") > before }, for: .seconds(3)) }
            try? await Task.sleep(for: .milliseconds(300))
            return session.notifier.postedIDs
        }

        let (session, root) = seededSession(client: FakeSite.client())
        serve([row(20)])
        let first = await posted(20, in: session)
        check("thread replies: one in a closed thread notifies", first == ["\(thread)-20"])
        session.handle(.mentioned(channelID: thread, messageID: "\(thread)-20"))
        await wait("thread replies: the mention in it counts") { session.mentions[thread] == ["\(thread)-20"] }
        try? await Task.sleep(for: .milliseconds(300))
        check("thread replies: and does not notify again", session.notifier.postedIDs == first)
        serve([row(21)])
        let mine = await posted(21, by: "u0", in: session, asks: false)
        check("thread replies: not my own", mine == first)
        serve([row(22)], me: #"{"muted": 1}"#)
        let muted = await posted(22, in: session)
        check("thread replies: not in a muted thread", muted == first)
        serve([row(23, type: "System")])
        let system = await posted(23, in: session)
        check("thread replies: not for a system line", system == first)
        serve([])
        let deleted = await posted(24, in: session)
        check("thread replies: not for a deleted one", deleted == first)

        // In front: read within a second, or not because I am scrolled up.
        session.isWindowActive = true
        session.select("dm1")
        session.openThread(root)
        serve([row(30)])
        session.handle(.messageCreated(reply(30, in: thread)))
        session.handle(.unreadThread(threadID: thread, senderID: "u1", at: at(30)))
        session.didSee(reply(30, in: thread))
        try? await Task.sleep(for: .seconds(1.5))
        check("thread replies: not one I am looking at", session.notifier.postedIDs == first)
        serve([row(31)])
        session.handle(.messageCreated(reply(31, in: thread)))
        session.handle(.unreadThread(threadID: thread, senderID: "u1", at: at(31)))
        await wait("thread replies: one below what I read does") { session.notifier.postedIDs == first.union(["\(thread)-31"]) }
        session.stop()
    }
}
#endif
