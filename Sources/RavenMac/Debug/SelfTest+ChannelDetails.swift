#if DEBUG
import RavenKit
import SwiftUI

/// Channel Details: who may change what, what is sent, what a refusal leaves behind, paging, and when the sheet closes.
extension SelfTest {
    private static let threadsCall = "get_channel_threads", filesCall = "get_channel_files", linksCall = "search_links"

    static func checkChannelDetails() async {
        await checkDetailsDecoding()
        await checkDetailsRights()
        await checkDetailsSaving()
        await checkDetailsMembers()
        await checkDetailsPaging()
        await checkDetailsHostile()
        await checkDetailsClosing()
    }

    /// `general` with me as its admin, its sheet open.
    private static func detailsSession(admin: Bool = true) -> (Session, ChannelDetailsForm) {
        let session = syntheticSession(client: FakeSite.client())
        session.channels["general"]?.isAdmin = admin
        let form = ChannelDetailsForm("general")
        session.channelDetails = form
        return (session, form)
    }

    private static func people(_ rows: [(id: String, isAdmin: Bool)]) -> String {
        "{" + rows.map { #""\#($0.id)": {"is_admin": \#($0.isAdmin ? 1 : 0), "channel_member_name": "cm-\#($0.id)"}"# }
            .joined(separator: ",") + "}"
    }

    private static func sent(_ method: String, at index: Int = 0) -> [String: Any] {
        let bodies = FakeSite.bodies(method)
        guard bodies.indices.contains(index) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: Data(bodies[index].utf8)) as? [String: Any]) ?? [:]
    }

    private static func checkDetailsDecoding() async {
        let client = FakeSite.client()
        FakeSite.answer("get_channel_files", #"[{"id": "f", "creation": "2026-12-31 10:00:00", "author": "a", "internal_link": "/private/files/a.pdf", "file_size": 31000000}]"#)
        let found = try? await client.search(SearchQuery(kind: .files, channelID: "c"))
        check("details: a large file keeps its size", found?.results.first?.fileSize == 31_000_000)
        FakeSite.answer("get_all_channels", #"{"channels": [{"name": "c", "member_id": "x", "is_admin": 1, "owner": "a@b.c"}, {"name": "d", "is_admin": null}]}"#)
        let channels = try? await client.channels()
        check("details: admin and creator come from the channel list",
              channels?.map(\.isAdmin) == [true, false] && channels?.map(\.createdBy) == ["a@b.c", nil])
    }

    private static func checkDetailsRights() async {
        let (session, form) = detailsSession(admin: false)
        var channel = session.channels["general"]!
        check("details: a plain member may not manage", !form.canManage(channel))
        channel.isAdmin = true
        check("details: a channel admin may", form.canManage(channel))
        FakeSite.answer("has_permission", #"{"has_permission": true}"#)
        await form.refresh(in: session)
        channel.isAdmin = false
        check("details: the server's yes wins, as for a Raven admin", form.canManage(channel))
        let bob = ChannelMember(userID: "u1", memberID: "cm-u1")
        check("details: who is not a channel admin may change roles but not remove",
              form.canChange(bob, of: channel, me: "u0") == (true, false))
        channel.isAdmin = true
        check("details: an admin may remove, never themselves, and nobody from an open channel",
              form.canChange(bob, of: channel, me: "u0") == (true, true)
                && form.canChange(ChannelMember(userID: "u0", memberID: "cm"), of: channel, me: "u0") == (false, false)
                && form.canChange(bob, of: session.channels["random"]!, me: "u0").remove == false)
        FakeSite.answer("has_permission", #"{"has_permission": false}"#)
        await form.refresh(in: session)
        check("details: and no menu once the server says no", form.canChange(bob, of: channel, me: "u0") == (false, false))
        session.showDetails(of: "dm1")
        check("details: not for a direct message", session.channelDetails === form)
        session.showDetails(of: "design", tab: .members)
        check("details: opens on the tab asked for", session.channelDetails?.channelID == "design" && session.channelDetails?.tab == .members)
        session.stop()
    }

    private static func checkDetailsSaving() async {
        let (session, form) = detailsSession()
        func channel() -> Channel? { session.channels["general"] }
        for name in ["  ", "a/b", "<script>", String(repeating: "x", count: 51)] {
            await form.rename(name, in: session)
        }
        check("details: a hostile name is not sent and says why",
              FakeSite.count("set_value") == 0 && channel()?.name == "general" && form.failure?.isEmpty == false)

        FakeSite.hold("set_value")
        let renaming = Task { await form.rename("New  समीक्षा", in: session) }
        await wait(until: { FakeSite.count("set_value") == 1 })
        check("details: the new name shows at once, as the server will write it", channel()?.name == "new-समीक्षा" && form.failure == nil)
        FakeSite.release("set_value", nil)
        await renaming.value
        check("details: a refusal puts the old name back and says why", channel()?.name == "general" && form.failure?.isEmpty == false)
        let body = sent("set_value")
        check("details: the rename's payload", body["doctype"] as? String == "Raven Channel" && body["name"] as? String == "general"
            && (body["fieldname"] as? [String: String]) == ["channel_name": "new-समीक्षा"])

        let describing = Task { await form.describe("About this", in: session) }
        await wait(until: { FakeSite.count("set_value") == 2 })
        FakeSite.release("set_value", #"{}"#)
        await describing.value
        check("details: a saved description stays", channel()?.about == "About this" && form.failure == nil)

        form.confirm = .type(.private)
        check("details: a change of type asks first", channel()?.kind == .public && FakeSite.count("set_value") == 2)
        FakeSite.answer("get_channel_members", people([("u0", true)]))
        let changing = Task { await form.perform(.type(.private), in: session) }
        await wait(until: { FakeSite.count("set_value") == 3 })
        FakeSite.release("set_value", #"{}"#)
        await changing.value
        check("details: and is then saved", channel()?.kind == .private
            && (sent("set_value", at: 2)["fieldname"] as? [String: String]) == ["type": "Private"])

        // Gone before the answer.
        let late = Task { await form.describe("Late", in: session) }
        await wait(until: { FakeSite.count("set_value") == 4 })
        session.channelDetails = nil
        FakeSite.release("set_value", nil)
        await late.value
        check("details: a refusal after the sheet closed is a notice", session.notice?.hasPrefix("Couldn't save.") == true)
        session.stop()
    }

    private static func checkDetailsMembers() async {
        let (session, form) = detailsSession()
        session.users["u9"] = User(id: "u9", fullName: "Gone Person", isEnabled: false)
        FakeSite.answer("get_channel_members", people([("u1", false), ("u0", true)]))
        await form.loadMembers(in: session)
        check("details: members by name, and the header's faces follow",
              form.members?.map(\.userID) == ["u0", "u1"] && form.members?.first?.isAdmin == true && session.memberIDs["general"] == ["u0", "u1"])

        form.confirm = .remove("u1")
        check("details: remove asks first", FakeSite.count("remove_channel_member") == 0)
        FakeSite.hold("remove_channel_member")
        let removing = Task { await form.perform(.remove("u1"), in: session) }
        await wait(until: { FakeSite.count("remove_channel_member") == 1 })
        await form.remove("u1", in: session)
        check("details: the row shows progress, and no second request", form.busyIDs == ["u1"] && FakeSite.count("remove_channel_member") == 1)
        FakeSite.answer("get_channel_members", people([("u0", true)]))
        FakeSite.release("remove_channel_member", "true")
        await removing.value
        check("details: then the list is loaded again", form.busyIDs.isEmpty && session.memberIDs["general"] == ["u0"])
        check("details: the removal's payload", sent("remove_channel_member") as? [String: String] == ["user_id": "u1", "channel_id": "general"])

        await form.setAdmin(true, ChannelMember(userID: "u1", memberID: "cm-u1"), in: session)
        check("details: a refused role says why", form.failure?.hasPrefix("Couldn't make them an admin.") == true)
        check("details: the role's payload", sent("set_value")["name"] as? String == "cm-u1"
            && (sent("set_value")["fieldname"] as? [String: Int]) == ["is_admin": 1])

        let adding = AddPeopleForm()
        form.adding = adding
        FakeSite.answer("fetch_workspace_members", "[" + ["u0", "u1", "u2", "u9", "nobody"].map { #"{"user": "\#($0)"}"# }.joined(separator: ",") + "]")
        await adding.load(for: form, in: session)
        check("details: only people of the workspace who are not in yet", adding.people?.map(\.id) == ["u1", "u2"])
        adding.toggle(session.users["u2"]!)
        adding.toggle(session.users["u1"]!)
        await adding.add(for: form, in: session)
        check("details: a refused add keeps the sheet", form.adding === adding && adding.failure?.isEmpty == false && adding.chosen.count == 2)
        FakeSite.answer("add_channel_members", "true")
        await adding.add(for: form, in: session)
        check("details: several at once", form.adding == nil && sent("add_channel_members", at: 1)["members"] as? [String] == ["u2", "u1"])
        session.stop()
    }

    private static func checkDetailsPaging() async {
        let (session, form) = detailsSession()
        func stamp(_ n: Int) -> String { String(format: "2026-12-31 10:00:%02d.000000", 59 - n) }
        func rows(_ range: Range<Int>, _ make: (Int) -> String) -> String { "[" + range.map(make).joined(separator: ",") + "]" }

        FakeSite.answer(threadsCall, rows(0..<30) { #"{"name": "t\#($0)", "creation": "\#(stamp($0))", "author": "u1", "content": "T"}"# })
        let threads = form.threadList(in: session)
        await wait(until: { threads.isLoaded })
        FakeSite.answer(threadsCall, rows(30..<31) { #"{"name": "t\#($0)", "creation": "\#(stamp($0))", "author": "u1", "content": null}"# })
        threads.loadMore()
        await wait(until: { threads.items.count == 31 })
        let asked = FakeSite.log.filter { $0.method == threadsCall }.map(\.text)
        check("details: threads go on from both the date and the name of the last row",
              asked.count == 2 && !asked[0].contains("cursor_") && asked[1].contains("cursor_creation=\(stamp(29))")
                && asked[1].contains("cursor_id=t29") && !threads.hasMore)
        check("details: one list for each tab", form.threadList(in: session) === threads)

        FakeSite.answer(filesCall, rows(0..<30) { #"{"id": "f\#($0)", "creation": "\#(stamp($0))", "author": "u1", "internal_link": "/private/files/a\#($0).pdf"}"# })
        let files = form.fileList(in: session)
        await wait(until: { files.isLoaded })
        files.loadMore()
        await wait(until: { FakeSite.count(filesCall) == 2 && !files.isLoading })
        let next = FakeSite.log.last { $0.method == filesCall }?.text ?? ""
        check("details: files too", next.contains("cursor_creation=\(stamp(29))") && next.contains("cursor_id=f29") && next.contains("channel_id=general"))

        FakeSite.answer(linksCall, rows(0..<30) { #"{"id": "l\#($0)", "channel_id": "general", "creation": "\#(stamp($0))", "author": "u1", "url": "https://example.com/\#($0)"}"# })
        let links = form.linkList(in: session)
        await wait(until: { links.isLoaded })
        links.loadMore()
        await wait(until: { FakeSite.count(linksCall) == 2 && !links.isLoading })
        let more = FakeSite.log.last { $0.method == linksCall }?.text ?? ""
        check("details: links go on by count, in this channel", more.contains("start_after=30") && more.contains("channel_id=general"))

        FakeSite.answer(threadsCall, nil)
        let failed = ChannelDetailsForm("general").threadList(in: session)
        await wait(until: { !failed.isLoading })
        check("details: a failed tab says so and can try again", failed.error != nil && failed.items.isEmpty)
        session.stop()
    }

    private static func checkDetailsHostile() async {
        let (session, _) = detailsSession()
        var opened: [URL] = []
        let real = AttachmentScreen.open
        AttachmentScreen.open = { opened.append($0); return true }
        defer { AttachmentScreen.open = real }
        func link(_ url: String) -> SearchResult {
            SearchResult(id: url, messageID: "m1", channelID: "general", authorID: "u1", createdAt: "", kind: .links, linkURL: url)
        }
        for url in ["javascript:alert(1)", "file:///etc/passwd", "x-apple.systempreferences:", ""] { session.openLink(link(url)) }
        check("details: a hostile link is not opened", opened.isEmpty && session.notice != nil)
        session.openLink(link("https://example.com/a"))
        check("details: a web link is", opened.map(\.absoluteString) == ["https://example.com/a"])
        let file = SearchResult(
            id: "f", messageID: "m1", channelID: "general", authorID: "u1", createdAt: "", kind: .files,
            fileName: "../../.ssh/\u{202E}key", filePath: "/private/files/x")
        let name = Attachment(file)?.name ?? "/"
        check("details: a hostile file name stays a file name", !name.contains("/") && !name.contains("\u{202E}") && !name.hasPrefix("."))
        session.stop()
    }

    private static func checkDetailsClosing() async {
        let (session, form) = detailsSession()
        var list = Array(session.channels.values)
        session.setChannels(list.map { channel in
            var channel = channel
            if channel.id == "general" { (channel.name, channel.kind) = ("renamed", .private) }
            return channel
        })
        check("details: a change from elsewhere keeps the sheet", session.channelDetails === form && session.channels["general"]?.name == "renamed")
        list.removeAll { $0.id == "general" }
        session.setChannels(list)
        check("details: the sheet closes with its channel", session.channelDetails == nil)
        session.stop()

        for (confirm, method) in [(ChannelConfirm.archive, "set_value"), (.delete, "delete")] {
            let (session, form) = detailsSession()
            session.go(to: "general")
            form.confirm = confirm
            check("details: \(confirm) asks first", FakeSite.count(method) == 0)
            await form.perform(confirm, in: session)
            check("details: a refused \(confirm) keeps the channel and says why",
                  session.channels["general"] != nil && session.channelDetails === form && form.failure?.isEmpty == false && !form.isClosing)
            FakeSite.answer(method, #"{}"#)
            await form.perform(confirm, in: session)
            check("details: \(confirm) closes the sheet and leaves the channel",
                  session.channelDetails == nil && session.channels["general"] == nil && session.selectedID == nil)
            session.stop()
        }
    }

    // MARK: Scenes

    private static func detailsScene(
        _ tab: ChannelDetailsTab, admin: Bool = true, answers: [String: String] = [:]
    ) -> (Session, ChannelDetailsForm) {
        let session = syntheticSession(client: FakeSite.client())
        for user in [
            User(id: "u5", fullName: "محمد العبدالله"), User(id: "u6", fullName: "佐藤 明日香"),
            User(id: "u7", fullName: "Bartholomew Maximilian Featherstonehaugh-Worthington"),
        ] { session.users[user.id] = user }
        session.onlineIDs = ["u1", "u3", "u6"]
        session.channels["general"] = Channel(
            id: "general", name: "general-समीक्षा-and-a-name-much-too-long-for-it", workspace: "Acme",
            about: "Everything and anything: releases, प्रिया's reviews, ملاحظات, and whatever has no other place to go.",
            isAdmin: admin, createdBy: "u3")
        FakeSite.answer("has_permission", #"{"has_permission": \#(admin)}"#)
        for (method, answer) in answers { FakeSite.answer(method, answer) }
        let form = ChannelDetailsForm("general", tab: tab)
        session.channelDetails = form
        return (session, form)
    }

    static func channelDetailsScene(_ tab: ChannelDetailsTab, admin: Bool = true, empty: Bool = false) -> AnyView {
        func list(_ rows: [String]) -> String { empty ? "[]" : "[" + rows.joined(separator: ",") + "]" }
        func at(_ day: Int) -> String { "2026-12-\(day) 09:30:00.000000" }
        let files = [
            ("u3", "quarterly-planning-and-roadmap-final-version-2-reviewed-by-everyone.pdf", 2_400_000),
            ("u5", "تقرير.docx", 88_000), ("u6", "設計レビュー.png", 640_000), ("u1", "build.zip", 31_000_000),
            ("u0", "notes.txt", 900),
        ].enumerated().map { index, file in
            #"{"id": "f\#(index)", "creation": "\#(at(30 - index))", "author": "\#(file.0)", "internal_link": "/private/files/\#(file.1)", "file_size": \#(file.2)}"#
        }
        let links = [
            ("u3", "https://docs.frappe.io/raven/getting-started/channels-and-direct-messages?from=the-channel", "Channels and direct messages, and everything else there is to know about them"),
            ("u6", "https://example.jp/設計", "設計ガイド"), ("u5", "https://example.com/a-link-without-a-preview", ""),
        ].enumerated().map { index, link in
            #"{"id": "l\#(index)", "channel_id": "general", "creation": "\#(at(29 - index))", "author": "\#(link.0)", "url": "\#(link.1)", "title": "\#(link.2)"}"#
        }
        let threads = [
            ("t1", "u3", "Release checklist: freeze the branch on Thursday, run the full checks, write the notes and tell the whole company."),
            ("t2", "u7", "डिज़ाइन समीक्षा कब है?"), ("t3", "u0", "Which database should we use for the search index?"),
        ].enumerated().map { index, thread in
            #"{"name": "\#(thread.0)", "creation": "\#(at(28 - index))", "author": "\#(thread.1)", "content": "\#(thread.2)"}"#
        }
        let members = empty ? "{}" : people(
            [("u0", true), ("u1", false), ("u2", false), ("u3", true), ("u5", false), ("u6", false), ("u7", false)])
        let (session, form) = detailsScene(tab, admin: admin, answers: [
            "get_channel_members": members, filesCall: list(files), linksCall: list(links), threadsCall: list(threads),
        ])
        for (id, count) in [("t1", 12), ("t2", 1), ("t3", 3)] {
            session.threadSummaries[id] = ThreadSummary(memberIDs: ["u1", "u3", "u5"], replyCount: count)
            session.requestedSummaries.insert(id)
        }
        return AnyView(ChannelDetailsSheet(session: session, form: form))
    }

    static func addPeopleScene() -> AnyView {
        let (session, details) = detailsScene(.members)
        let form = AddPeopleForm()
        form.people = ["u2", "u7", "u5", "u6", "u4"].compactMap { session.users[$0] }
        for id in ["u7", "u5", "u6"] { if let user = session.users[id] { form.toggle(user) } }
        return AnyView(AddPeopleView(session: session, details: details, form: form))
    }

    // MARK: Live

    /// Alice makes a channel, renames it, changes its type, adds Bob, makes him admin, removes him, archives it.
    static func checkChannelDetailsLive(_ aliceLogin: Credentials, _ bobLogin: Credentials) async {
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier()),
              let made = try? await alice.client.createChannel(
                  "selftest-details-\(UUID().uuidString.prefix(8))", kind: .private, about: "", in: "Acme")
        else { return check("details live: both sessions open and Alice makes a channel", false) }
        let id = made.id
        for session in [alice, bob] { session.start() }
        // Subscriptions have no confirmation.
        try? await Task.sleep(for: .seconds(2))
        await wait("details live: the channel is listed, Alice its admin") {
            alice.channels[id]?.isAdmin == true && alice.channels[id]?.createdBy == alice.me.id
        }
        alice.showDetails(of: id)
        guard let form = alice.channelDetails else { return check("details live: the sheet opens", false) }
        await form.refresh(in: alice)
        await form.loadMembers(in: alice)
        check("details live: the server says Alice may manage", form.mayManage == true && form.members?.map(\.userID) == [alice.me.id])

        let adding = AddPeopleForm()
        form.adding = adding
        await adding.load(for: form, in: alice)
        guard let him = adding.people?.first(where: { $0.id == bob.me.id }) else {
            _ = try? await alice.client.deleteChannel(id)
            return check("details live: Bob can be added", false)
        }
        adding.toggle(him)
        await adding.add(for: form, in: alice)
        check("details live: Bob is in", form.adding == nil && alice.memberIDs[id]?.contains(bob.me.id) == true)
        await wait("details live: Bob sees the channel") { bob.channels[id] != nil }

        bob.showDetails(of: id)
        let his = bob.channelDetails
        await his?.refresh(in: bob)
        await his?.rename("selftest-bob-was-here", in: bob)
        check("details live: the server refuses Bob, who is not an admin",
              his?.mayManage == false && his?.failure?.isEmpty == false && bob.channels[id]?.name == made.name)

        let renamed = "selftest-समीक्षा-\(UUID().uuidString.prefix(8).lowercased())"
        await form.rename(renamed, in: alice)
        check("details live: renamed, same id", form.failure == nil && alice.channels[id]?.name == renamed)
        await wait("details live: Bob sees the name") { bob.channels[id]?.name == renamed }
        await form.describe("Made by the self-test", in: alice)
        await form.perform(.type(.public), in: alice)
        check("details live: the type changed", form.failure == nil)
        await wait("details live: Bob sees the type and the description") {
            bob.channels[id]?.kind == .public && bob.channels[id]?.about == "Made by the self-test"
        }

        func bobs() -> ChannelMember? { form.members?.first { $0.userID == bob.me.id } }
        if let member = bobs() { await form.setAdmin(true, member, in: alice) }
        check("details live: Bob is an admin", form.failure == nil && bobs()?.isAdmin == true)
        await form.remove(bob.me.id, in: alice)
        check("details live: and removed", form.failure == nil && form.members != nil && bobs() == nil)

        // A thread and a link, as the tabs ask for them.
        if let message = try? await alice.client.send(html: #"<p>selftest <a href="https://example.com/details">https://example.com/details</a></p>"#, to: id) {
            _ = try? await alice.client.createThread(on: message.id)
            let threads = form.threadList(in: alice), links = form.linkList(in: alice), files = form.fileList(in: alice)
            await wait("details live: the three lists answer") { threads.isLoaded && links.isLoaded && files.isLoaded }
            check("details live: the thread and the link are there",
                  threads.items.map(\.id) == [message.id] && links.items.map(\.messageID) == [message.id] && files.items.isEmpty)
            let older = try? await alice.client.channelThreads(id, after: threads.items.last)
            check("details live: the next page after the last thread", older?.isEmpty == true)
        } else {
            check("details live: Alice writes in it", false)
        }

        await wait("details live: Bob still sees the public channel") { bob.channels[id]?.isMember == false }
        await form.perform(.archive, in: alice)
        check("details live: archived, the sheet closes", alice.channelDetails == nil && alice.channels[id] == nil)
        await wait("details live: and Bob's with it") { bob.channels[id] == nil && bob.channelDetails == nil }

        _ = try? await alice.client.deleteChannel(id)
        let left = try? await alice.client.members(of: id)
        check("details live: the test channel is deleted", left == nil)
        [alice, bob].forEach { $0.stop() }
    }
}
#endif
