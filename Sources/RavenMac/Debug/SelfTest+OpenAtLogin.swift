#if DEBUG
import AppKit
import RavenKit
import ServiceManagement
import SwiftUI

extension SelfTest {
    /// Nothing here reaches macOS: the login item is a fake, and no app is launched or hidden.
    static func checkOpenAtLogin() async {
        checkLoginItemState()
        await checkLoginItemPane()
        checkLoginLaunchEvent()
        await checkHiddenIsNotInFront()
        await checkQuietRetry()
    }

    private final class FakeLoginItems {
        var status = SMAppService.Status.notRegistered
        var isFailing = false
        var calls: [String] = []

        var system: LoginItem.System {
            LoginItem.System(
                status: { self.status }, register: { try self.change("register", to: .enabled) },
                unregister: { try self.change("unregister", to: .notRegistered) }, openSettings: { self.calls.append("settings") })
        }

        private func change(_ call: String, to new: SMAppService.Status) throws {
            calls.append(call)
            if isFailing { throw CocoaError(.featureUnsupported) }
            status = new
        }
    }

    private static func checkLoginItemState() {
        let untouched = LoginItem()
        untouched.set(true)
        check("open at login: a test run never reaches macOS", !untouched.isOn && untouched.error == nil)

        let fake = FakeLoginItems(), item = LoginItem()
        item.system = fake.system
        func isOn(_ status: SMAppService.Status) -> Bool {
            fake.status = status
            item.read()
            return item.isOn
        }
        check("open at login: on when enabled or waiting for approval, else off",
              [SMAppService.Status.enabled, .requiresApproval, .notRegistered, .notFound].map(isOn) == [true, true, false, false])
        check("open at login: reading registers nothing", fake.calls.isEmpty)
        fake.status = .notRegistered
        item.set(true)
        let wasOn = item.isOn
        item.set(false)
        check("open at login: on and off", wasOn && !item.isOn && fake.calls == ["register", "unregister"])
        fake.isFailing = true
        item.set(true)
        check("open at login: an error leaves it off, and is said", !item.isOn && item.error != nil)
        item.read()
        check("open at login: reading again drops the error", item.error == nil)
    }

    /// The real switch and button, in a window that is never shown.
    private static func checkLoginItemPane() async {
        let fake = FakeLoginItems(), model = AppModel()
        model.loginItem.system = fake.system
        fake.status = .enabled
        let window = offscreenWindow(SettingsPane(kind: .general, model: model, session: nil), width: 500, height: 420)
        defer { window.contentView = nil }
        guard let content = window.contentView else { return }
        /// The topmost switch.
        func toggle() -> NSSwitch? {
            views(NSSwitch.self, in: content).min { $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY }
        }
        await wait("open at login: the pane shows what macOS says") { toggle()?.state == .on }
        toggle()?.performClick(nil)
        await wait("open at login: the switch turns it off") { fake.calls == ["unregister"] && toggle()?.state == .off }
        fake.isFailing = true
        toggle()?.performClick(nil)
        await wait("open at login: after an error the switch goes back") {
            fake.calls == ["unregister", "register"] && model.loginItem.error != nil && toggle()?.state == .off
        }

        fake.status = .requiresApproval
        model.loginItem.read()
        // SwiftUI has no view for this button, so asked and pressed as VoiceOver does.
        askAsVoiceOver()
        func button() -> NSObject? {
            accessibilityElements(content).first { element in
                ["accessibilityTitle", "accessibilityLabel"].contains { key in
                    element.responds(to: NSSelectorFromString(key)) && element.value(forKey: key) as? String == "Open System Settings"
                }
            }
        }
        await wait("open at login: waiting for approval offers System Settings") { button() != nil }
        _ = button()?.perform(NSSelectorFromString("accessibilityPerformPress"))
        await wait("open at login: and the button opens it") { fake.calls.last == "settings" }
    }

    private static func checkLoginLaunchEvent() {
        func launch(_ property: OSType?, _ id: AEEventID = AEEventID(kAEOpenApplication)) -> Bool {
            let event = NSAppleEventDescriptor.appleEvent(
                withEventClass: AEEventClass(kCoreEventClass), eventID: id, targetDescriptor: nil,
                returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if let property { event.setParam(NSAppleEventDescriptor(enumCode: property), forKeyword: AEKeyword(keyAEPropData)) }
            return event.isLoginItemLaunch
        }
        check("open at login: the launch event of a login item is known", launch(OSType(keyAELaunchedAsLogInItem)))
        check("open at login: an ordinary launch is not one",
              !launch(nil) && !launch(OSType(keyAELaunchedAsServiceItem))
                  && !launch(OSType(keyAELaunchedAsLogInItem), AEEventID(kAEReopenApplication)))
    }

    /// A hidden app has no key window, as this one that is never shown.
    private static func checkHiddenIsNotInFront() async {
        let model = AppModel()
        let (session, _) = seededSession()
        session.select("dm1")
        model.showForChecks(session)
        session.isWindowActive = true
        let window = offscreenWindow(RootView(model: model), width: 1000, height: 600)
        defer {
            window.contentView = nil
            session.stop()
        }
        await wait("open at login: a window nobody sees is not in front") { !session.isWindowActive && !session.isInFront("dm1") }
    }

    private static func checkQuietRetry() async {
        let credentials = Credentials(siteURL: URL(string: "http://127.0.0.1:9")!, apiKey: "k", apiSecret: "s")
        var tries = 0
        var shownWhileTrying: [Bool] = []
        /// Fails until try number `good`.
        func model(failing error: RavenError = .offline, good: Int = .max, then last: RavenError? = nil) -> AppModel {
            let model = AppModel()
            model.retryPause = .milliseconds(10)
            tries = 0
            shownWhileTrying = []
            model.openSession = { [weak model] _, _ in
                tries += 1
                if tries > 1, case .failed = model?.phase { shownWhileTrying.append(true) } else if tries > 1 { shownWhileTrying.append(false) }
                if tries >= good {
                    if let last { throw last }
                    return syntheticSession()
                }
                throw error
            }
            return model
        }
        func isFailed(_ model: AppModel) -> Bool { if case .failed = model.phase { true } else { false } }

        let back = model(good: 3)
        await back.connect(credentials)
        let failedFirst = isFailed(back)
        await wait("retry: a site that comes back is logged in to") { back.session != nil }
        check("retry: the screen stays on Can't Connect meanwhile", failedFirst && shownWhileTrying == [true, true])
        back.logOut()

        let out = model()
        await out.connect(credentials)
        await wait("retry: it keeps trying") { tries >= 3 }
        out.logOut()
        let atLogOut = tries
        // Another one, as the clock: when it has tried three times, the first had its chances.
        let clock = AppModel()
        var ticks = 0
        clock.retryPause = .milliseconds(10)
        clock.openSession = { _, _ in
            ticks += 1
            throw RavenError.offline
        }
        await clock.connect(credentials)
        await wait(until: { ticks >= 4 })
        check("retry: logging out ends it", tries == atLogOut && ticks >= 4 && out.session == nil && !isFailed(out))
        clock.logOut()

        let refused = model(good: 2, then: .notAuthorized)
        await refused.connect(credentials)
        await wait("retry: a refused login asks to log in again") {
            if case .loggedOut(let message) = refused.phase { message != nil && refused.rejectedLogin != nil } else { false }
        }
    }
}
#endif
