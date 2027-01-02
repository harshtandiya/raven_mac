#if DEBUG
import AppKit
@testable import RavenKit

/// Notification filters, the next unread conversation, drafts kept, leaving a workspace and "Clear after".
extension SelfTest {
    static func checkSmallFixes() async {
        await checkNotificationFilters()
        checkUnreadSteps()
        checkKeptDrafts()
        await checkLeavingAWorkspace()
        checkClearAfter()
    }

    private static func checkNotificationFilters() async {
        let session = syntheticSession()
        session.show(.notifications)
        session.notificationList.seed([notification("n1", "m1", in: "general"), notification("n2", "m2", in: "general")])
        check("filters: unfiltered, the list is the one the badge counts", session.shownNotificationList === session.notificationList)
        session.notificationFilter = .reaction
        let filtered = session.shownNotificationList
        filtered.seed([notification("n2", "m2", in: "general")])
        check("filters: a filter has a list of its own, and the badge stays",
              filtered !== session.notificationList && session.unreadNotificationCount == 2)
        session.selectNeighbor(1)
        check("filters: ⌃Tab steps through what is shown", session.openedRow == "n2")
        check("filters: a row opened there is read in both", filtered.items[0].isRead && session.unreadNotificationCount == 1)
        session.notificationFilter = .all
        session.notificationUnreadOnly = true
        check("filters: Unread only filters too, and starts again",
              session.shownNotificationList === filtered && filtered.items.isEmpty)
        session.notificationUnreadOnly = false
        check("filters: and off, the full list is back", session.shownNotificationList.items.count == 2)
        session.stop()
    }

    private static func checkUnreadSteps() {
        let session = syntheticSession()
        session.unread = [:]
        session.show(.directMessages)
        let top = session.directMessages.map(\.id)
        session.select(top[1])
        check("next unread: nothing else unread dims it", session.unreadNeighbor(1) == nil && session.unreadNeighbor(-1) == nil)
        session.unread = [top[0]: 1, top[3]: 2]
        check("next unread: down and up the list", session.unreadNeighbor(1) == top[3] && session.unreadNeighbor(-1) == top[0])
        session.selectUnreadNeighbor(1)
        check("next unread: and round its end", session.selectedID == top[3] && session.unreadNeighbor(1) == top[0])
        // dm3 is muted.
        session.unread = ["dm3": 4]
        check("next unread: a muted one only with a mention", session.unreadNeighbor(1) == nil)
        session.mentions = ["dm3": ["x"]]
        check("next unread: which it then has", session.unreadNeighbor(1) == "dm3")

        session.unread = ["design": 1, "launch": 1]
        session.mentions = [:]
        session.show(.workspace("Acme"))
        session.select("general")
        check("next unread: a workspace steps through its own channels", session.unreadNeighbor(1) == "design")
        session.show(.saved)
        check("next unread: not in Saved", session.unreadNeighbor(1) == nil)
        session.show(.threads)
        session.threadList.seed(filledSession().threads)
        session.unreadThreads = [session.threadList.items[1].id: 1]
        check("next unread: in Threads the unread thread", session.unreadNeighbor(1) == session.threadList.items[1].id)
        session.stop()
    }

    private static func checkKeptDrafts() {
        LocalSettings.store.removeObject(forKey: Session.draftsKey)
        let session = syntheticSession()
        session.drafts["design"] = .init(text: "not kept yet")
        check("drafts: nothing is written before the stored ones are back",
              LocalSettings.store.object(forKey: Session.draftsKey) == nil && !session.hasTimer("drafts"))
        session.restoreDrafts()
        let text = "hello @Bob Builder"
        let mention = Mention(kind: .user, id: "u1", label: "Bob Builder", range: (text as NSString).range(of: "@Bob Builder"))
        let reply = message(1, by: "u1", "Which one?")
        let gif = try? JSONDecoder().decode(
            KlipyGif.self, from: Data(#"{"slug":"s","title":"t","preview":{"url":"u","width":1,"height":1},"media":{"url":"m","width":2,"height":2}}"#.utf8))
        session.drafts = [
            "general": .init(text: text, replyTo: reply, mentions: [mention], gif: gif.map { StagedGif(gif: $0, query: "q") }),
            "design": .init(text: "  "),
        ]
        check("drafts: written after a pause, not at once",
              session.hasTimer("drafts") && LocalSettings.store.object(forKey: Session.draftsKey) == nil)
        session.saveDrafts()

        let next = syntheticSession()
        next.restoreDrafts()
        let back = next.drafts["general"]
        check("drafts: text, mentions and GIF come back",
              back?.text == text && back?.mentions == [mention] && back?.gif?.gif == gif && gif != nil)
        check("drafts: and the message replied to, as far as it shows",
              back?.replyTo?.id == reply.id && back?.replyTo?.authorID == "u1" && back?.replyTo?.plainText == "Which one?")
        check("drafts: an empty one is not kept, and the row says there is one",
              next.drafts.count == 1 && next.hasDraft("general"))
        let other = syntheticSession()
        other.me = User(id: "u1", fullName: "Bob Builder")
        other.restoreDrafts()
        check("drafts: another account has none", other.drafts.isEmpty)

        // The composer holds the edit. What is kept is the draft under it.
        var mine = message(2, by: "u0", "sent")
        mine.channelID = "general"
        next.seed([mine], in: "general")
        next.beginEdit(mine)
        next.saveDrafts()
        let edited = syntheticSession()
        edited.restoreDrafts()
        check("drafts: during an edit the draft under it is kept",
              next.drafts["general"]?.text == "sent" && edited.drafts["general"]?.text == text)
        next.cancelEdit(in: "general")

        LocalSettings.store.set([session.accountKey: Data("not JSON".utf8)], forKey: Session.draftsKey)
        let broken = syntheticSession()
        broken.restoreDrafts()
        LocalSettings.store.set("not even a dictionary", forKey: Session.draftsKey)
        broken.restoreDrafts()
        check("drafts: bad data gives none", broken.drafts.isEmpty)
        for each in [session, next, other, edited, broken] { each.stop() }
        LocalSettings.store.removeObject(forKey: Session.draftsKey)
    }

    private static func checkLeavingAWorkspace() async {
        let session = syntheticSession(client: FakeSite.client())
        session.workspaces = [Workspace(id: "Acme", name: "Acme", canRejoin: true), Workspace(id: "Side Project", name: "Side Project")]
        check("leave workspace: the warning says whether I can come back",
              Session.leaveWarning(session.workspaces[0]).contains("join it again")
              && Session.leaveWarning(session.workspaces[1]).contains("admin"))
        session.show(.workspace("Acme"))
        session.select("general")
        session.unread["design"] = 2
        check("leave workspace: only a shown one of mine can be left", session.shownWorkspace?.id == "Acme")

        FakeSite.answer("leave_workspace", nil)
        session.leave(session.workspaces[0])
        await wait("leave workspace: a refusal says so and changes nothing") {
            session.busyIDs.isEmpty && session.notice?.hasPrefix("Couldn't leave Acme.") == true
        }
        check("leave workspace: still in it", session.channels["general"] != nil && session.workspaces.count == 2)

        FakeSite.answer("leave_workspace", "{}")
        session.leave(session.workspaces[0])
        await wait("leave workspace: done") { session.busyIDs.isEmpty }
        check("leave workspace: it goes with its channels and their counts",
              session.workspaceList.map(\.id) == ["Side Project"] && session.channels["general"] == nil
              && session.channels["design"] == nil && session.channels["dm1"] != nil && session.unread["design"] == nil)
        check("leave workspace: and I am in another one, not in what was open",
              session.area == .workspace("Side Project") && session.selectedID != "general")
        session.stop()
    }

    private static func checkClearAfter() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        func date(_ day: Int, _ hour: Int = 10) -> Date {
            calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour))!
        }
        func night(_ day: Int) -> Date { date(day, 23).addingTimeInterval(59 * 60 + 59) }
        // 3 January 2027 is a Sunday.
        check("clear after: a week ends on Sunday night, also on a Sunday",
              ClearAfter.week.end(from: date(2), calendar: calendar) == night(3)
              && ClearAfter.week.end(from: date(3), calendar: calendar) == night(3)
              && ClearAfter.week.end(from: date(4), calendar: calendar) == night(10))
        check("clear after: today, an hour, never",
              ClearAfter.today.end(from: date(2), calendar: calendar) == night(2)
              && ClearAfter.hour.end(from: date(2), calendar: calendar) == date(2, 11) && ClearAfter.never.end(from: date(2)) == nil)

        FakeSite.answer("set_value", nil)
        let session = syntheticSession(client: FakeSite.client())
        func at(_ offset: TimeInterval) -> String { ServerTime.string(from: .now + offset, in: session.site.timeZone) }
        session.account.profile.status = "Lunch"
        session.account.profile.statusExpiresAt = at(-60)
        check("clear after: an expired status is gone", session.shownStatus.isEmpty && session.statusUntil == nil)
        session.account.profile.statusExpiresAt = at(3600)
        check("clear after: a running one says until when, and the choice is not known",
              session.shownStatus == "Lunch" && session.statusUntil?.hasPrefix("Until ") == true && session.shownClearAfter == nil)
        session.saveStatus("Back soon")
        check("clear after: a new status does not take an end set elsewhere",
              session.account.profile.statusExpiresAt == nil && session.shownClearAfter == .never)
        session.clearStatus(after: .hour)
        let end = session.account.profile.statusExpiresAt
        check("clear after: a choice ends the status there is", end != nil && end! > at(3500) && end! < at(3700))
        session.saveStatus("In a call")
        check("clear after: and the next one counts from then",
              session.shownClearAfter == .hour && (session.account.profile.statusExpiresAt ?? "") >= end!)
        session.stop()
    }

    // MARK: Live

    /// Alice joins a workspace she is not in and leaves it, is refused where she is the last admin, and gives her
    /// status an end. All of it as it was afterwards.
    static func checkSmallFixesLive(_ login: Credentials) async {
        guard let session = try? await Session.open(login, notifier: Notifier())
        else { return check("small fixes live: the session opens", false) }
        let client = session.client

        if let open = session.joinableWorkspaces.first(where: \.canRejoin) {
            session.join(open)
            await wait("leave live: joined \(open.name)") { session.busyIDs.isEmpty && session.area == .workspace(open.id) }
            if let joined = session.shownWorkspace {
                session.leave(joined)
                await wait("leave live: and left") { session.busyIDs.isEmpty && session.notice == nil && session.area != .workspace(open.id) }
                let list = try? await client.workspaces()
                check("leave live: the server agrees", list?.joined.contains { $0.id == open.id } == false
                    && list?.joinable.contains { $0.id == open.id } == true && !session.workspaces.contains { $0.id == open.id })
            }
        } else {
            check("leave live: there is a workspace to join", false)
        }

        // Only where nobody else is admin, so that the server must refuse.
        var last: Workspace?
        for workspace in session.workspaces where last == nil {
            let rows = WireObject.list(try? await client.http.get(
                "raven.api.workspaces.fetch_workspace_members", [("workspace", workspace.id)]))
            let admins = rows.filter { $0.flag("is_admin") == true }.compactMap { $0.string("user") }
            if admins == [session.me.id] { last = workspace }
        }
        if let last {
            session.leave(last)
            await wait("leave live: the last admin is refused with the server's reason") {
                session.busyIDs.isEmpty && session.notice?.contains("last admin") == true
            }
            check("leave live: and stays", session.workspaces.contains { $0.id == last.id })
        } else {
            check("leave live: there is a workspace with no other admin", false)
        }

        let account = session.account, before = account.profile.written
        session.account.clearAfter = .hour
        session.saveStatus("Selftest \(UUID().uuidString.prefix(8))")
        await wait("status live: saved with an end") { account.profile.statusExpiresAt != nil && account.errors.isEmpty }
        let text = account.profile.status
        await account.load()
        check("status live: the server has the end, and it is an hour off",
              account.profile.status == text && session.statusUntil != nil
              && account.profile.statusExpiresAt.flatMap { ServerDate.parse($0, in: session.site.timeZone) }
                  .map { abs($0.timeIntervalSinceNow - 3600) < 120 } == true)
        await account.save(.status, before)?.value
        let restored = try? await client.profile()
        check("status live: and put back", restored?.status == before.text || before.expiresAt != nil && restored?.status == "")
        session.stop()
    }
}
#endif
