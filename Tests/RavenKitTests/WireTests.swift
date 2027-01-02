import Foundation
import Testing
@testable import RavenKit

struct WireDecodingTests {
    private func row(_ json: String) throws -> WireObject { try #require(WireObject(json)) }

    @Test func messageWithAwkwardValues() throws {
        let message = try #require(Message(row(#"""
        {"name": "m1", "channel_id": "general", "owner": "a1b2c3", "creation": "2026-12-31 19:13:05.123456",
         "text": null, "content": null, "message_type": "Image", "file": "/private/files/my%20cat.png?fid=9",
         "thumbnail_width": "480", "thumbnail_height": "320", "is_edited": true, "is_thread": "1", "is_forwarded": "0",
         "message_reactions": "{\"👍\": {\"count\": 2, \"users\": [\"a\", \"b\"], \"reaction\": \"👍\", \"is_custom\": 0}, \"parrot\": {\"users\": [\"a\"], \"reaction\": \"/files/parrot.gif\", \"is_custom\": 1}, \"bad\": 3}"}
        """#)))
        #expect(message.kind == .image)
        #expect(message.html == "")
        #expect(message.plainText == "my cat.png")
        #expect(message.imageWidth == 480 && message.imageHeight == 320)
        #expect(message.isEdited && message.isThread && !message.isForwarded)
        #expect(message.createdAt == "2026-12-31 19:13:05.123456")
        #expect(message.reactions == [
            Reaction(value: "/files/parrot.gif", key: "parrot", isCustom: true, userIDs: ["a"]),
            Reaction(value: "👍", key: "👍", userIDs: ["a", "b"]),
        ])
    }

    @Test func realImageSizeWinsOverThumbnail() throws {
        let message = try #require(Message(row(#"""
        {"name": "m", "channel_id": "c", "owner": "o", "creation": "t", "message_type": "Image",
         "image_width": 1200, "image_height": "800", "thumbnail_width": "480", "thumbnail_height": "320"}
        """#)))
        #expect(message.imageWidth == 1200 && message.imageHeight == 800)
    }

    @Test func botIsTheAuthor() throws {
        let base = #""name": "m", "channel_id": "c", "creation": "t", "owner": "person", "bot": "helper""#
        #expect(try Message(row("{\(base), \"is_bot_message\": 1}"))?.authorID == "helper")
        #expect(try Message(row("{\(base), \"is_bot_message\": 0}"))?.authorID == "person")
    }

    @Test(arguments: [
        #""{\"content\": \"Hi\", \"owner\": \"bob\", \"message_type\": \"Text\"}""#,
        #"{"content": "Hi", "owner": "bob", "message_type": "Text"}"#,
        #"{"content": "Hi", "owner": "x", "is_bot_message": 1, "bot": "bob"}"#,
    ])
    func quoteAsTextOrObject(details: String) throws {
        let message = try Message(row(#"""
        {"name": "m", "channel_id": "c", "owner": "o", "creation": "t", "is_reply": 1, "linked_message": "m0",
         "replied_message_details": \#(details)}
        """#))
        #expect(message?.quote == Message.Quote(messageID: "m0", authorID: "bob", preview: "Hi"))
    }

    @Test func quoteOfAPhotoSaysPhoto() throws {
        let quote = try Message.Quote(row(#"""
        {"linked_message": "m0", "replied_message_details": {"content": null, "owner": "bob", "message_type": "Image"}}
        """#))
        #expect(quote?.preview == "Photo")
    }

    @Test func systemMessageKeepsItsTextAndIsEscapedAsHTML() throws {
        let message = try #require(Message(row(#"""
        {"name": "m", "channel_id": "c", "owner": "o", "creation": "t", "message_type": "System", "content": null,
         "text": "Alice <A> & Bob joined.", "json": "{\"event\": \"user_joined\", \"user\": \"a1\"}"}
        """#)))
        #expect(message.kind == .system)
        #expect(message.plainText == "Alice <A> & Bob joined.")
        #expect(message.html == "Alice &lt;A&gt; &amp; Bob joined.")
    }

    @Test func newMessageTypeIsUnknown() throws {
        let message = try Message(row(#"{"name": "m", "channel_id": "c", "owner": "o", "creation": "t", "message_type": "Hologram"}"#))
        #expect(message?.kind == .unknown)
    }

    @Test func oneBadRowDoesNotFailThePage() throws {
        let page = try #require(MessagePage(WireObject(#"""
        {"has_old_messages": 1, "last_visit": "2026-12-31 19:13:05.000001", "messages": [
          {"name": "new", "owner": "o", "creation": "2"}, 7, null, {"name": "no date", "owner": "o"},
          {"name": "old", "owner": "o", "creation": "1", "message_reactions": "not json", "replied_message_details": "[]"}]}
        """#)?.fields, channelID: "c"))
        #expect(page.messages.map(\.id) == ["old", "new"])
        #expect(page.messages.allSatisfy { $0.channelID == "c" })
        #expect(page.hasOlder)
        #expect(page.lastVisit == "2026-12-31 19:13:05.000001")
    }

    @Test func pageWithoutAListIsRefused() {
        #expect(MessagePage(["has_old_messages": true], channelID: "c") == nil)
        #expect(MessagePage(nil, channelID: "c") == nil)
    }

    @Test func channelPreviewAsTextOrObject() throws {
        for details in [#""{\"content\": \"Hey\", \"message_type\": \"Text\"}""#, #"{"content": "Hey"}"#] {
            let channel = try #require(Channel(row(#"""
            {"name": "c1", "channel_name": "general", "type": "Open", "is_direct_message": 0, "member_id": null,
             "muted": "1", "last_message_details": \#(details)}
            """#)))
            #expect(channel.lastMessagePreview == "Hey")
            #expect(!channel.isMember && channel.isMuted && channel.kind == .open)
        }
        #expect(try Channel(row(#"{"name": "c1", "is_archived": 1}"#)) == nil)
    }

    @Test func channelLastSenderIsTheUserOrTheBot() throws {
        func sender(_ details: String) -> String? {
            (try? row(#"{"name": "c1", "last_message_details": \#(details)}"#)).flatMap(Channel.init)?.lastMessageSenderID
        }
        #expect(sender(#""{\"content\": \"Hey\", \"owner\": \"bob@x.y\", \"is_bot_message\": 0}""#) == "bob@x.y")
        #expect(sender(#"{"content": "Hey", "owner": "Administrator", "is_bot_message": 1, "bot": "helper"}"#) == "helper")
        #expect(sender(#"{"content": "Hey"}"#) == nil)
    }

    @Test func errorTextIsReadable() {
        func text(_ json: String) -> String { WireError.text(in: Data(json.utf8), status: 417) }
        #expect(text(#"{"_server_messages": "[\"{\\\"message\\\": \\\"You need the <b>Raven User</b> role &amp; more.<br>Ask.\\\"}\", \"plain\"]"}"#)
            == "You need the Raven User role & more.\nAsk.\nplain")
        #expect(text(#"{"exception": "frappe.exceptions.PermissionError: <p>No: go away</p>"}"#) == "No: go away")
        #expect(text(#"{"exception": "frappe.exceptions.AuthenticationError"}"#) == "The server answered with status 417.")
        #expect(text("<html>Bad gateway</html>") == "The server answered with status 417.")
    }
}

struct WireSocketTests {
    private let site = "chat.example.com"

    private func event(_ text: String) -> RealtimeEvent? {
        guard case .event(let name, let payload) = SocketFrame(text, site: site) else { return nil }
        return RealtimeEvent(name: name, payload: payload)
    }

    @Test func handshakeFrames() {
        guard case .open(let interval, let timeout) = SocketFrame(#"0{"sid":"x","pingInterval":300,"pingTimeout":200}"#, site: site)
        else { Issue.record("not an open frame"); return }
        #expect(interval == .milliseconds(300) && timeout == .milliseconds(200))
        guard case .ping = SocketFrame("2", site: site) else { Issue.record("not a ping"); return }
        guard case .joined = SocketFrame(#"40/chat.example.com,{"sid":"y"}"#, site: site) else { Issue.record("not joined"); return }
        guard case .closed = SocketFrame("41/chat.example.com,", site: site) else { Issue.record("not closed"); return }
        guard case .closed = SocketFrame("1", site: site) else { Issue.record("not closed"); return }
    }

    @Test(arguments: [
        (#"44/chat.example.com,{"message":"Invalid namespace"}"#, "Invalid namespace"),
        (#"44/chat.example.com,"Unable to connect""#, "Unable to connect"),
        ("44/chat.example.com,", "The server refused the connection."),
    ])
    func refusal(text: String, reason: String) {
        guard case .refused(reason) = SocketFrame(text, site: site) else { Issue.record("wrong frame for \(text)"); return }
    }

    @Test(arguments: ["", "4", "42", "6", "3", "9x", "40", "42[\"a\"]", "42/other,[\"a\"]", "42/chat.example.com,{}", "42/chat.example.com,[1]", "451-/chat.example.com,[\"a\"]", "🤷"])
    func junkIsIgnored(text: String) {
        guard case .ignored = SocketFrame(text, site: site) else { Issue.record("not ignored: \(text)"); return }
    }

    @Test func outgoingFrames() {
        #expect(SocketFrame.join(site: site) == "40/chat.example.com,")
        #expect(SocketFrame.emit(["doc_subscribe", "Raven Channel", "a/\"b\""], site: site)
            == #"42/chat.example.com,["doc_subscribe","Raven Channel","a/\"b\""]"#)
    }

    @Test func messageCreatedWithAckID() {
        guard case .messageCreated(let message) = event(#"42/chat.example.com,17["message_created",{"channel_id":"c","message_id":"m","message_details":{"text":"<p>Hi, [you]</p>","content":"Hi, [you]","owner":"bob","creation":"t","message_type":"Text"}}]"#)
        else { Issue.record("no message"); return }
        #expect(message.id == "m" && message.channelID == "c" && message.plainText == "Hi, [you]")
    }

    @Test func editKeepsItsFieldsAndAPartialEditIsDropped() {
        guard case .messageEdited(let edit) = event(#"42/chat.example.com,["message_edited",{"channel_id":"c","message_id":"m","message_details":{"text":"<p>New</p>","content":"New","is_edited":1,"is_thread":0,"message_reactions":null}}]"#)
        else { Issue.record("no edit"); return }
        #expect(edit == MessageEdit(channelID: "c", messageID: "m", html: "<p>New</p>", plainText: "New", isEdited: true, isThread: false, reactions: []))
        #expect(event(#"42/chat.example.com,["message_edited",{"channel_id":"c","message_id":"m","message_details":{"is_thread":0}}]"#) == nil)
    }

    @Test func reactionsArriveAsText() {
        guard case .reactionsChanged("c", "m", let reactions) = event(#"42/chat.example.com,["message_reacted",{"channel_id":"c","message_id":"m","reactions":"{\"👍\":{\"count\":1,\"users\":[\"a\"],\"reaction\":\"👍\",\"is_custom\":0}}"}]"#)
        else { Issue.record("no reactions"); return }
        #expect(reactions == [Reaction(value: "👍", key: "👍", userIDs: ["a"])])
        guard case .reactionsChanged(_, _, let none) = event(#"42/chat.example.com,["message_reacted",{"channel_id":"c","message_id":"m","reactions":"{}"}]"#)
        else { Issue.record("no reactions"); return }
        #expect(none.isEmpty)
    }

    @Test(arguments: [
        ("new_message", ChannelActivity.Kind.newMessage), ("message_edited", .edited), ("message_deleted", .deleted), ("track_visit", .other),
    ])
    func channelActivity(type: String, kind: ChannelActivity.Kind) {
        guard case .channelActivity(let activity) = event(#"42/chat.example.com,["raven:unread_channel_count_updated",{"channel_id":"c","sent_by":"bob","is_dm_channel":true,"is_thread":1,"event_type":"\#(type)","last_message_details":"{\"content\":\"Hey\"}"}]"#)
        else { Issue.record("no activity"); return }
        #expect(activity == ChannelActivity(channelID: "c", kind: kind, senderID: "bob", isDirectMessage: true, at: nil, preview: "Hey", isThread: true))
    }

    @Test func threadReplies() {
        guard case .threadReply("t", nil, 3, "2026") = event(#"42/chat.example.com,["thread_reply",{"channel_id":"t","sent_by":"b","number_of_replies":3,"last_message_timestamp":"2026"}]"#)
        else { Issue.record("no reply"); return }
        // A delete has no time.
        guard case .threadReply("t", nil, 2, nil) = event(#"42/chat.example.com,["thread_reply",{"channel_id":"t","number_of_replies":"2"}]"#)
        else { Issue.record("no delete"); return }
        guard case .threadReply("t", nil, nil, nil) = event(#"42/chat.example.com,["thread_reply",{"channel_id":"t","number_of_replies":"many"}]"#)
        else { Issue.record("no count"); return }
    }

    @Test func unreadThreadsAndPresence() {
        guard case .unreadThread("t", "b", "2026-12-31 10:00:00.5") = event(#"42/chat.example.com,["raven:unread_thread_count_updated",{"channel_id":"t","sent_by":"b","last_message_timestamp":"2026-12-31 10:00:00.5","event_type":"new_message"}]"#)
        else { Issue.record("no unread"); return }
        guard case .unreadThread("t", nil, nil) = event(#"42/chat.example.com,["raven:unread_thread_count_updated",{"channel_id":"t"}]"#)
        else { Issue.record("no unread without a type"); return }
        #expect(event(#"42/chat.example.com,["raven:unread_thread_count_updated",{"channel_id":"t","event_type":"message_deleted"}]"#) == nil)
        guard case .presenceChanged("a@x", true) = event(#"42/chat.example.com,["raven:user_active_state_updated",{"user":"a@x","active":true}]"#)
        else { Issue.record("not active"); return }
        guard case .presenceChanged("a@x", false) = event(#"42/chat.example.com,["raven:user_active_state_updated",{"user":"a@x","active":0}]"#)
        else { Issue.record("not inactive"); return }
    }

    @Test(arguments: [
        #"["thread_reply"]"#, #"["thread_reply",{"number_of_replies":1}]"#, #"["thread_reply",[1]]"#,
        #"["raven:unread_thread_count_updated",{"channel_id":""}]"#, #"["raven:user_active_state_updated",{"user":"a"}]"#,
        #"["raven_channel_typers",{"channel":"c"}]"#, #"["raven_channel_typers",{"users":["a"]}]"#, #"["raven_channel_typers",{"channel":"c","users":[1]}]"#,
        #"["raven:user_active_state_updated",{"active":true}]"#, #"["raven:user_active_state_updated",{"user":{},"active":1}]"#,
    ])
    func brokenEventsAreDropped(json: String) {
        #expect(event("42/chat.example.com," + json) == nil)
    }

    @Test func otherEvents() {
        guard case .mentioned("c", "m") = event(#"42/chat.example.com,["raven_mention",{"channel_id":"c","user_id":"a","message_id":"m"}]"#)
        else { Issue.record("no mention"); return }
        guard case .mentionRemoved("m") = event(#"42/chat.example.com,["raven_mention",{"message_id":"m","removed":true}]"#)
        else { Issue.record("no removed mention"); return }
        guard case .reactionNotification("m", false) = event(#"42/chat.example.com,["raven_reaction_notification",{"message_id":"m"}]"#)
        else { Issue.record("no reaction notice"); return }
        guard case .reactionNotification("m", true) = event(#"42/chat.example.com,["raven_reaction_notification",{"message_id":"m","removed":true}]"#)
        else { Issue.record("no removed reaction notice"); return }
        #expect(event(#"42/chat.example.com,["raven_reaction_notification",{"removed":true}]"#) == nil)
        guard case .channelListChanged = event(#"42/chat.example.com,["channel_list_updated"]"#) else { Issue.record("no list change"); return }
        #expect(event(#"42/chat.example.com,["typing",{"channel_id":"c","message_id":"m"}]"#) == nil)
    }
}
