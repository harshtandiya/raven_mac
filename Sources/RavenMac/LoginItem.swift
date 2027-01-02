import Observation
import ServiceManagement

/// Whether macOS opens Raven at login. The system keeps that, and we keep no preference of our own.
@Observable
final class LoginItem {
    /// What is asked of macOS. Checks put their own here.
    struct System {
        var status: () -> SMAppService.Status
        var register: () throws -> Void
        var unregister: () throws -> Void
        var openSettings: () -> Void

        /// A test run never reaches the real one: it would add the debug binary to this Mac's login items.
        static var ofThisRun: System {
            if isTestRun { return System(status: { .notRegistered }, register: {}, unregister: {}, openSettings: {}) }
            return System(
                status: { SMAppService.mainApp.status }, register: { try SMAppService.mainApp.register() },
                unregister: { try SMAppService.mainApp.unregister() }, openSettings: { SMAppService.openSystemSettingsLoginItems() })
        }
    }

    @ObservationIgnored var system = System.ofThisRun
    private(set) var status = SMAppService.Status.notRegistered
    /// Why the last change failed.
    private(set) var error: String?
    /// Also while macOS waits for the user's approval: it is registered, and switching off takes that back.
    var isOn: Bool { status == .enabled || status == .requiresApproval }

    func read() {
        status = system.status()
        error = nil
    }

    func set(_ isOn: Bool) {
        read()
        do { try isOn ? system.register() : system.unregister() } catch { self.error = error.userText }
        status = system.status()
    }
}
