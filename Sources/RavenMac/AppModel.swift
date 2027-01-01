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
    /// The login the site turned down, so the form can start with its addresses.
    private(set) var rejectedLogin: Credentials?

    /// Set by the main window. Opens it again after the user closed it.
    @ObservationIgnored var openMainWindow: () -> Void = {}
    @ObservationIgnored let notifier = Notifier()
    /// A clicked notification can start the app, before there is a session to show it in.
    @ObservationIgnored private var channelToOpen: String?
    /// Goes up with every login and logout. An answer that belongs to an earlier one is dropped.
    @ObservationIgnored private var generation = 0

    func start() {
        notifier.onOpenChannel = { [weak self] in self?.showChannel($0) }
        watchSystem()
        let started = nextGeneration()
        Task {
            do {
                let credentials = isTestRun ? testLogin : try await CredentialStore.load()
                guard started == generation else { return }
                if let credentials { await connect(credentials) } else { phase = .loggedOut(message: nil) }
            } catch {
                guard started == generation else { return }
                phase = .loggedOut(message: "macOS didn't allow access to your saved login. Please log in again.")
            }
        }
    }

    /// Uses a saved login.
    func connect(_ credentials: Credentials) async {
        let started = nextGeneration()
        session?.stop()
        phase = .connecting
        do {
            let session = try await Session.open(credentials, notifier: notifier)
            if started == generation { begin(session) }
        } catch {
            guard started == generation else { return }
            if error as? RavenError == .notAuthorized { rejectedLogin = credentials }
            phase = error as? RavenError == .notAuthorized
                ? .loggedOut(message: "The site no longer accepts your key. Please log in again.")
                : .failed(message: error.userText, credentials)
        }
    }

    /// Checks a new login and saves it. Throws text for the login form.
    func logIn(_ credentials: Credentials) async throws {
        let started = nextGeneration()
        let session = try await Session.open(credentials, notifier: notifier)
        guard started == generation else { return }
        begin(session)
        guard !isTestRun else { return }
        do {
            try await CredentialStore.save(credentials)
        } catch {
            session.show(notice: "Couldn't save your login in the Keychain. You will have to log in again next time.")
        }
        notifier.requestPermission()
    }

    func logOut() {
        let started = nextGeneration()
        session?.stop()
        UserDefaults.standard.removeObject(forKey: Session.lastChannelKey)
        UserDefaults.standard.removeObject(forKey: Session.lastAreaKey)
        notifier.clearAll()
        URLCache.shared.removeAllCachedResponses()
        AvatarCache.clear()
        TranscriptCache.clear()
        phase = .loggedOut(message: nil)
        guard !isTestRun else { return }
        Task {
            do { try await CredentialStore.delete() } catch {
                guard started == generation else { return }
                phase = .loggedOut(message: "Your login is still in the Keychain. Remove the item \"Raven\" in Keychain Access.")
            }
        }
    }

    private func nextGeneration() -> Int {
        generation += 1
        return generation
    }

    private func begin(_ session: Session) {
        self.session?.stop()
        rejectedLogin = nil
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
            var last: NWPath?
            for await path in NWPathMonitor() {
                // Also a switch between Wi-Fi, cable and VPN: the socket may hang on an address that is gone.
                if path.status == .satisfied, let last, path != last { networkMayBeBack() }
                last = path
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
