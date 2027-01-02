#if DEBUG
import AppKit
@testable import RavenKit
import SwiftUI

/// The menu on my avatar, built from the view it shows.
extension SelfTest {
    /// What the menu asked the window to do.
    private final class Asked {
        var settings = 0
        var urls: [URL] = []
        var logOut = 0
    }

    /// The notification switch goes to the test's own store: runs side by side share the standard one.
    private static func userMenu(_ session: Session, _ asked: Asked) -> NSMenu {
        NSHostingMenu(rootView: UserMenuItems(
            session: session, openSettings: { asked.settings += 1 }, openURL: { asked.urls.append($0) },
            askLogOut: { asked.logOut += 1 }
        ).defaultAppStorage(LocalSettings.store))
    }

    private static func choose(_ title: String, of menu: NSMenu) async {
        await wait(until: { items(menu).contains { $0.title == title } })
        guard let item = items(menu).first(where: { $0.title == title }), item.isEnabled else {
            return check("user menu: \"\(title)\" can be chosen", false)
        }
        menu.performActionForItem(at: menu.index(of: item))
    }

    static func checkUserMenu() async {
        await checkUserMenuItems()
        await checkUserMenuStatus()
        await checkUserMenuAppearance()
        await checkUserMenuRecap()
        await checkUserMenuButton()
        LocalSettings.store.removeObject(forKey: Notifier.enabledKey)
        LocalSettings.store.removeObject(forKey: LocalSettings.paneKey)
    }

    private static func checkUserMenuItems() async {
        LocalSettings.store.removeObject(forKey: Notifier.enabledKey)
        let session = syntheticSession(client: FakeSite.client())
        defer { session.stop() }
        let asked = Asked()
        let menu = userMenu(session, asked)
        let titles = ["Alice Tester", "Status", "Settings… ⌘,", "Appearance", "Turn Off Notifications", "Log Out…"]
        await wait(until: { listed(menu) == titles })
        check("user menu: the items and their order", listed(menu) == titles)
        if listed(menu) != titles { print("      listed: \(listed(menu))") }
        check("user menu: a line under me, and one before Log Out",
              menu.items.map(\.isSeparatorItem) == [false, true, false, false, false, false, true, false])
        check("user menu: my user id under my name", menu.items.first?.subtitle == "u0")

        let pane = { LocalSettings.store.string(forKey: LocalSettings.paneKey) }
        LocalSettings.store.set("channels", forKey: LocalSettings.paneKey)
        await choose("Settings…", of: menu)
        check("user menu: Settings opens where it was last", asked.settings == 1 && pane() == "channels")
        await choose("Alice Tester", of: menu)
        check("user menu: my name opens Profile", asked.settings == 2 && pane() == "profile")

        await choose("Log Out…", of: menu)
        check("user menu: Log Out asks", asked.logOut == 1 && !session.isStopped)
        let sure = session.logOutMessage
        session.outbox["general"] = [PendingSend(item: TranscriptItem(message: message(1), id: "p"), sentAfter: "")]
        check("user menu: and says what would be lost", session.logOutMessage == "Messages that were not sent will be lost. \(sure)")
        session.outbox = [:]

        await choose("Turn Off Notifications", of: menu)
        await wait(until: { items(menu).contains { $0.title == "Turn On Notifications" } })
        check("user menu: notifications turn off", !LocalSettings.store.bool(forKey: Notifier.enabledKey)
            && items(menu).contains { $0.title == "Turn On Notifications" })
        await choose("Turn On Notifications", of: menu)
        await wait(until: { items(menu).contains { $0.title == "Turn Off Notifications" } })
        check("user menu: and on again, without Settings when macOS allows them",
              LocalSettings.store.bool(forKey: Notifier.enabledKey) && asked.settings == 2)
        LocalSettings.store.set(false, forKey: Notifier.enabledKey)
        session.notifier.isDeniedForChecks = true
        await choose("Turn On Notifications", of: menu)
        await wait("user menu: denied in System Settings opens Notifications") {
            asked.settings == 3 && pane() == "notifications"
        }
    }

    private static func checkUserMenuStatus() async {
        let session = syntheticSession(client: FakeSite.client())
        defer { session.stop() }
        let menu = userMenu(session, Asked())
        func status() -> NSMenuItem? { items(menu).first { $0.title == "Status" } }
        func submenu() -> NSMenu { status()?.submenu ?? NSMenu() }
        func checked() -> [String] { items(submenu()).filter { $0.state == .on }.map(\.title) }

        await wait(until: { checked() == ["Available"] })
        let titles = ["Available", "Away", "Do not disturb", "Invisible", "Set Status Message…"]
        check("user menu: the status choices", items(submenu()).map(\.title) == titles)
        check("user menu: the current one has the check mark", checked() == ["Available"])
        check("user menu: no line under Status without a message", status()?.subtitle?.isEmpty != false)
        session.account.profile.availability = .invisible
        await wait("user menu: the check mark follows the account") { checked() == ["Invisible"] }
        session.account.profile.status = String(repeating: "a", count: 80)
        await wait("user menu: a long status message is cut") { status()?.subtitle == String(repeating: "a", count: 39) + "…" }

        FakeSite.answer("set_value", #"{"name": "u0", "availability_status": "Away"}"#)
        await choose("Away", of: submenu())
        await wait("user menu: choosing saves") { FakeSite.count("set_value") == 1 && checked() == ["Away"] }
        check("user menu: what was chosen is sent", FakeSite.bodies("set_value").last?.contains(#""availability_status":"Away""#) == true)
        check("user menu: and no notice", session.notice == nil)

        FakeSite.answer("set_value", nil)
        await choose("Do not disturb", of: submenu())
        await wait("user menu: a failed save is said") { session.notice?.hasPrefix("Couldn't set your status. ") == true }
        await wait("user menu: and the mark goes back") { checked() == ["Away"] }

        // A look at the account when the window comes back, which says nothing when the site is out of reach.
        FakeSite.answer("get_current_raven_user", nil)
        await session.account.load(isQuiet: true)
        check("user menu: a quiet load that fails shows no error", session.account.loadError == nil)
        FakeSite.answer("get_current_raven_user", #"{"name": "u0", "availability_status": "Invisible"}"#)
        session.lastPresenceLoad = .now - .seconds(200)
        session.refreshStale()
        await wait("user menu: coming back brings a change from the web") { checked() == ["Invisible"] }
    }

    private static func checkUserMenuAppearance() async {
        let before = NSApp.appearance
        defer {
            LocalSettings.store.removeObject(forKey: LocalSettings.appearanceKey)
            NSApp.appearance = before
        }
        LocalSettings.store.removeObject(forKey: LocalSettings.appearanceKey)
        let session = syntheticSession(client: FakeSite.client())
        defer { session.stop() }
        let menu = userMenu(session, Asked())
        func submenu() -> NSMenu { items(menu).first { $0.title == "Appearance" }?.submenu ?? NSMenu() }
        func checked() -> [String] { items(submenu()).filter { $0.state == .on }.map(\.title) }

        await wait("user menu: appearance starts at Automatic") { checked() == ["Automatic"] }
        check("user menu: the appearance choices", items(submenu()).map(\.title) == ["Automatic", "Light", "Dark"])
        for (title, name) in [("Dark", NSAppearance.Name.darkAqua), ("Light", .aqua), ("Automatic", nil)] {
            await choose(title, of: submenu())
            await wait("user menu: \(title) is applied, kept and has the check mark") {
                NSApp.appearance?.name == name && checked() == [title]
                    && LocalSettings.store.string(forKey: LocalSettings.appearanceKey) == title.lowercased()
            }
        }
    }

    private static func checkUserMenuRecap() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
        }
        let days = [(2026, 12, 19), (2026, 12, 20), (2026, 12, 31), (2027, 1, 1), (2027, 1, 6), (2027, 1, 7), (2027, 6, 25)]
        check("user menu: the recap season is Dec 20 to Jan 6",
              days.map { Session.isRecapSeason(date($0.0, $0.1, $0.2), calendar: calendar) }
                  == [false, true, true, true, true, false, false])

        let session = syntheticSession(client: FakeSite.client())
        defer { session.stop() }
        let asked = Asked()
        let menu = userMenu(session, asked)
        func offered() -> Bool { items(menu).contains { $0.title.hasSuffix("Recap") } }
        let inSeason = date(2027, 1, 2)
        FakeSite.answer("get_year_recap", #"{"available": true, "year": 2026}"#)
        await session.loadRecap(now: date(2026, 11, 2))
        check("user menu: the site is not asked out of season", FakeSite.count("get_year_recap") == 0)

        await session.loadRecap(now: inSeason)
        check("user menu: no recap before the site's page has said", session.recapYear == 2026 && !offered())
        session.siteShowsRecap = true
        await wait("user menu: the recap is offered") { offered() }
        check("user menu: after Status", Array(listed(menu).prefix(3)) == ["Alice Tester", "Status", "Your 2026 Recap"])
        await choose("Your 2026 Recap", of: menu)
        check("user menu: and opens in the browser",
              asked.urls.map(\.absoluteString) == [session.client.recapURL.absoluteString] && asked.urls.first?.path == "/raven/recap")

        session.siteShowsRecap = false
        await wait("user menu: none when the site switched it off") { !offered() }
        session.siteShowsRecap = true
        for (name, answer) in [("none is there", #"{"available": false}"#), ("of an odd answer", #""yes""#), ("of an error", nil)] {
            session.recapYear = 2026
            FakeSite.answer("get_year_recap", answer)
            await session.loadRecap(now: inSeason)
            await wait(until: { !offered() })
            check("user menu: no recap when \(name)", !offered() && session.notice == nil)
        }

        // The switch comes with the page that names the GIF key.
        func page(_ shows: Int) -> String {
            let boot = #"{"raven_show_year_recap": \#(shows), "user": {"name": "u0"}}"#
            let literal = try! JSONSerialization.data(withJSONObject: boot, options: .fragmentsAllowed)
            return "frappe.boot = JSON.parse(\(String(decoding: literal, as: UTF8.self)));"
        }
        for shows in [1, 0] {
            let other = syntheticSession(client: FakeSite.client())
            FakeSite.answer("raven", page(shows))
            other.fetchGifConfig()
            await other.gifs.fetch?.value
            check("user menu: the page's switch at \(shows) is read", other.gifs.isAnswered && other.siteShowsRecap == (shows == 1))
            other.stop()
        }
    }

    /// The avatar on the rail, as VoiceOver finds it.
    private static func checkUserMenuButton() async {
        askAsVoiceOver()
        let session = syntheticSession(client: FakeSite.client())
        defer { session.stop() }
        let window = offscreenWindow(AreaList(session: session), width: AreaList.width, height: 600)
        func button() -> NSObject? {
            accessibilityElements(window.contentView!).first {
                $0.responds(to: NSSelectorFromString("accessibilityRole"))
                    && $0.value(forKey: "accessibilityRole") as? String == NSAccessibility.Role.menuButton.rawValue
            }
        }
        func label() -> String? {
            let title = button()?.value(forKey: "accessibilityTitle")
            return (title as? NSAttributedString)?.string ?? title as? String
        }
        await wait("user menu: the avatar is a menu button named for me") { label() == "Alice Tester, Away" }
        session.setOnline("u0", true)
        await wait("user menu: and says when I am online") { label() == "Alice Tester, Online" }
        window.orderOut(nil)
    }
}
#endif
