import AppKit
import Network
import Observation
import RavenKit

/// Which screen the app is on: starting, logged out, or in a session.
@Observable
final class AppModel {
    enum Phase {
        case connecting
        case loggedOut(message: String?)
        case failed(message: String, Credentials)
        case ready(Session)
    }

    private(set) var phase = Phase.connecting
    var session: Session? { if case .ready(let session) = phase { session } else { nil } }

    /// Set by the main window. Opens it again after the user closed it.
    @ObservationIgnored var openMainWindow: () -> Void = {}
    @ObservationIgnored let notifier = Notifier()
    /// A clicked notification can start the app, before there is a session to show it in.
    @ObservationIgnored private var channelToOpen: String?

    func start() {
        notifier.onOpenChannel = { [weak self] in self?.showChannel($0) }
        watchSystem()
        Task {
            do {
                if let credentials = TestMode.isOn ? TestMode.credentials : try await CredentialStore.load() {
                    await connect(credentials)
                } else {
                    phase = .loggedOut(message: nil)
                }
            } catch {
                phase = .loggedOut(message: "macOS didn't allow access to your saved login. Please log in again.")
            }
        }
    }

    /// Uses a saved login.
    func connect(_ credentials: Credentials) async {
        phase = .connecting
        do {
            begin(try await Session.open(credentials, notifier: notifier))
        } catch RavenError.notAuthorized {
            phase = .loggedOut(message: "The site no longer accepts your key. Please log in again.")
        } catch {
            phase = .failed(message: error.userText, credentials)
        }
    }

    /// Checks a new login and saves it. Throws text for the login form.
    func logIn(_ credentials: Credentials) async throws {
        let session = try await Session.open(credentials, notifier: notifier)
        begin(session)
        guard !TestMode.isOn else { return }
        do {
            try await CredentialStore.save(credentials)
        } catch {
            session.show(notice: "Couldn't save your login in the Keychain. You will have to log in again next time.")
        }
        notifier.requestPermission()
    }

    func logOut() {
        session?.stop()
        notifier.clearAll()
        URLCache.shared.removeAllCachedResponses()
        AvatarCache.clear()
        phase = .loggedOut(message: nil)
        guard !TestMode.isOn else { return }
        Task {
            do { try await CredentialStore.delete() } catch {
                phase = .loggedOut(message: "Your login is still in the Keychain. Remove the item \"Raven\" in Keychain Access.")
            }
        }
    }

    private func begin(_ session: Session) {
        phase = .ready(session)
        session.start()
        if let channelToOpen { session.open(channelToOpen) }
        channelToOpen = nil
    }

    private func showChannel(_ id: String) {
        openMainWindow()
        NSApplication.shared.activate()
        if let session { session.open(id) } else { channelToOpen = id }
    }

    private func watchSystem() {
        Task {
            for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didWakeNotification).map({ _ in }) {
                networkMayBeBack()
            }
        }
        Task {
            var wasSatisfied = true
            for await path in NWPathMonitor() {
                let isSatisfied = path.status == .satisfied
                if isSatisfied, !wasSatisfied { networkMayBeBack() }
                wasSatisfied = isSatisfied
            }
        }
    }

    private func networkMayBeBack() {
        switch phase {
        case .ready(let session): session.reconnectNow()
        case .failed(_, let credentials): Task { await connect(credentials) }
        case .connecting, .loggedOut: break
        }
    }
}
