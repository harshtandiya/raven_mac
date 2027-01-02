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

    /// Where a browser login stands. Kept here, so closing the window does not lose a login that waits.
    enum BrowserStep: Equatable {
        case idle, checking, waiting, finishing
        /// The site has no client for this app.
        case unsupported
        case failed(String)
    }

    private(set) var phase = Phase.connecting
    var session: Session? { if case .ready(let session) = phase { session } else { nil } }
    /// The login the site turned down, so the form can start with its addresses.
    private(set) var rejectedLogin: Credentials?
    private(set) var browserStep = BrowserStep.idle
    /// The browser login that waits for its callback.
    @ObservationIgnored private var pending: (request: OAuth.Request, socketURL: URL?)?
    @ObservationIgnored private var browserTask: Task<Void, Never>?
    /// The tokens of the current browser login. What an earlier one still does is ignored.
    @ObservationIgnored private var oauth: OAuthLogin?
    /// The last callback handed to another copy, so that it does not go round.
    @ObservationIgnored private var passedOn: URL?
    /// Set by the Settings window, which logging out closes.
    @ObservationIgnored weak var settingsWindow: NSWindow?
    let settingsNavigation = SettingsNavigation()

    // What leaves the app. A test run opens no browser and no other app.
    /// The default browser, in a normal tab. False when there is none to open.
    @ObservationIgnored var openInBrowser: (URL) -> Bool = { isTestRun || NSWorkspace.shared.open($0) }
    @ObservationIgnored var findCopies: (URL, URL?) -> [URL] = { isTestRun ? [] : OtherCopies.recipients(of: $0, passedOn: $1) }
    @ObservationIgnored var handOver: (URL, URL) -> Void = { url, app in
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    @ObservationIgnored var openSession: (Credentials, Notifier) async throws -> Session = { try await Session.open($0, notifier: $1) }
    /// Between two quiet tries while the site cannot be reached.
    @ObservationIgnored var retryPause = Duration.seconds(60)

    /// Set by the menu bar and the main window. Opens that window again after the user closed it.
    @ObservationIgnored var openMainWindow: () -> Void = {}
    @ObservationIgnored let notifier = Notifier()
    @ObservationIgnored let updates = Updates()
    @ObservationIgnored let loginItem = LoginItem()
    /// A clicked notification can start the app, before there is a session to show it in.
    @ObservationIgnored private var channelToOpen: String?
    /// For the session that is still opening.
    @ObservationIgnored private var pendingNotice: String?
    /// Goes up with every login and logout. An answer that belongs to an earlier one is dropped.
    @ObservationIgnored private var generation = 0

    #if DEBUG
    func showForChecks(_ session: Session) { phase = .ready(session) }
    #endif

    func start() {
        #if DEBUG
        if FullScreenRun.isOn { return FullScreenRun.startForChecks(self) }
        #endif
        notifier.onOpenChannel = { [weak self] in self?.showChannel($0) }
        notifier.onOpenReminder = { [weak self] channelID, messageID in
            // Before a login is back, as far as the conversation.
            self?.showChannel(channelID)
            self?.session?.openReminder(channelID: channelID, messageID: messageID)
        }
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
        watch(credentials)
        do {
            let session = try await openSession(credentials, notifier)
            if started == generation { begin(session) }
        } catch {
            guard started == generation else { return }
            if error as? RavenError == .notAuthorized { return refused(credentials) }
            phase = .failed(message: error.userText, credentials)
            retryQuietly(credentials, since: started)
        }
    }

    private func refused(_ credentials: Credentials) {
        rejectedLogin = credentials
        let what = credentials.oauth == nil ? "key" : "login"
        phase = .loggedOut(message: "The site no longer accepts your \(what). Please log in again.")
    }

    /// A site that was only down must not leave a hidden app silent. The screen stays as it is until a try succeeds,
    /// and a login, a logout or Try Again ends this.
    private func retryQuietly(_ credentials: Credentials, since started: Int) {
        Task {
            while started == generation {
                try? await Task.sleep(for: retryPause)
                guard started == generation else { return }
                do {
                    let session = try await openSession(credentials, notifier)
                    if started == generation { begin(session) }
                    return
                } catch RavenError.notAuthorized {
                    if started == generation { refused(credentials) }
                    return
                } catch {}
            }
        }
    }

    /// Checks a new login and saves it. Throws text for the login form.
    func logIn(_ credentials: Credentials) async throws {
        let started = nextGeneration()
        watch(credentials)
        let session = try await openSession(credentials, notifier)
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

    /// Asks the site for its login client and sends the user to the browser. `openURL` takes it from there.
    func logInInBrowser(_ siteURL: URL, socketURL: URL?) {
        cancelBrowserLogin()
        browserStep = .checking
        runBrowserStep {
            let site = try await RavenClient.siteInfo(for: siteURL)
            try Task.checkCancellation()
            guard let clientID = site.clientID, let request = OAuth.Request(siteURL: siteURL, clientID: clientID) else {
                self.browserStep = .unsupported
                return
            }
            self.awaitCallback(of: request, socketURL: socketURL)
        }
    }

    func awaitCallback(of request: OAuth.Request, socketURL: URL?) {
        pending = (request, socketURL)
        browserStep = .waiting
        openLoginPage()
    }

    /// Also for "Open the Page Again": the same request, so the first tab still counts.
    func openLoginPage() {
        guard let request = pending?.request, !openInBrowser(request.url) else { return }
        pending = nil
        browserStep = .failed("Couldn't open the login page in your browser. Try again.")
    }

    /// Also takes away what the last try left in the form. The only way out of a wait: nobody says that a tab closed.
    func cancelBrowserLogin() {
        browserTask?.cancel()
        pending = nil
        browserStep = .idle
    }

    /// The site sends the browser to our address, and macOS brings that here. A callback this copy does not wait for
    /// may belong to another copy.
    func openURL(_ url: URL) {
        guard let (request, socketURL) = pending, request.isAnswered(by: url) else {
            for copy in findCopies(url, passedOn) {
                passedOn = url
                handOver(url, copy)
            }
            return
        }
        pending = nil
        browserStep = .finishing
        runBrowserStep { try await self.finishLogin(url, of: request, socketURL: socketURL) }
        guard !isTestRun else { return }
        openMainWindow()
        NSApplication.shared.activate()
    }

    private func runBrowserStep(_ work: @escaping () async throws -> Void) {
        browserTask = Task {
            do {
                try await work()
            } catch {
                // A cancelled one says nothing: the form may already belong to the next.
                if !Task.isCancelled { browserStep = .failed(error.userText) }
            }
        }
    }

    private func finishLogin(_ url: URL, of request: OAuth.Request, socketURL: URL?) async throws {
        let failure: String
        switch request.answer(in: url) {
        case .code(let code):
            let credentials = Credentials(tokens: try await request.tokens(for: code), socketURL: socketURL)
            do {
                try Task.checkCancellation()
                try await logIn(credentials)
            } catch {
                // Nothing keeps these tokens. In a task of its own: a cancelled one could not reach the site.
                Task { await credentials.oauth?.revoke() }
                throw error
            }
            if !Task.isCancelled { browserStep = .idle }
            return
        case .denied: failure = "You didn't allow the login in the browser."
        case .wrongState, .foreign: failure = "The browser answered a different login. Try again."
        case .noCode: failure = "The site sent no login code. Try again."
        }
        browserStep = .failed(failure)
    }

    /// A browser login renews its tokens by itself. This stores each new pair and acts when the site ends the login.
    private func watch(_ credentials: Credentials) {
        oauth = credentials.oauth
        guard let login = credentials.oauth else { return }
        let socketURL = credentials.socketURL
        login.setHooks(.init(
            save: { [weak self, weak login] tokens in try await self?.store(tokens, of: login, socketURL: socketURL) },
            saveFailed: { [weak self, weak login] in await self?.storingFailed(login) },
            refused: { [weak self, weak login] in await self?.loginEnded(login, socketURL: socketURL) }))
    }

    /// On the main actor, like `logOut`: a pair that arrives after it is not written back to the Keychain.
    private func store(_ tokens: OAuthTokens, of login: OAuthLogin?, socketURL: URL?) async throws {
        guard let login, login === oauth, !isTestRun else { return }
        try await CredentialStore.save(Credentials(tokens: tokens, socketURL: socketURL))
    }

    private func storingFailed(_ login: OAuthLogin?) {
        guard let login, login === oauth else { return }
        let notice = "Couldn't save your login in the Keychain. You will have to log in again next time."
        if let session { session.show(notice: notice) } else { pendingNotice = notice }
    }

    private func loginEnded(_ login: OAuthLogin?, socketURL: URL?) {
        guard let login, login === oauth else { return }
        let site = login.tokens.siteURL
        logOut(message: "Your login on \(site.host() ?? site.absoluteString) has ended. Please log in again.")
        // For the form: the addresses, and that it was a browser login.
        rejectedLogin = Credentials(tokens: login.tokens, socketURL: socketURL)
    }

    func logOut(message: String? = nil) {
        let started = nextGeneration()
        let ended = oauth
        oauth = nil
        ended?.end()
        cancelBrowserLogin()
        pendingNotice = nil
        session?.stop()
        UserDefaults.standard.removeObject(forKey: Session.lastChannelKey)
        UserDefaults.standard.removeObject(forKey: Session.lastAreaKey)
        LocalSettings.store.removeObject(forKey: QuickSearch.recentsKey)
        LocalSettings.store.removeObject(forKey: Session.draftsKey)
        notifier.clearAll()
        URLCache.shared.removeAllCachedResponses()
        AvatarCache.clear()
        TranscriptCache.clear()
        phase = .loggedOut(message: message)
        closeSettings()
        // Gone from this Mac first, then from the site.
        Task {
            if !isTestRun {
                do { try await CredentialStore.delete() } catch {
                    if started == generation {
                        phase = .loggedOut(message: "Your login is still in the Keychain. Remove the item \"Raven\" in Keychain Access.")
                    }
                }
            }
            await ended?.revoke()
        }
    }

    /// Its settings belong to the login that ended. The main window comes forward with the form.
    private func closeSettings() {
        guard let window = settingsWindow else { return }
        // Closed in any case: a hidden app's open window does not say it is visible.
        let wasVisible = window.isVisible
        // In a turn of its own, and the sheet first: the button may sit in a confirmation that is closing right now.
        Task {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
            if wasVisible { openMainWindow() }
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
        if let pendingNotice { session.show(notice: pendingNotice) }
        pendingNotice = nil
    }

    private func showChannel(_ id: String) {
        openMainWindow()
        // Hidden since a launch at login.
        NSApplication.shared.unhide(nil)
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
