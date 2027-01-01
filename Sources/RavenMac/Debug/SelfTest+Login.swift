#if DEBUG
import AppKit
import RavenKit
import SwiftUI

extension SelfTest {
    /// What needs no server. The tokens themselves are checked in RavenKit's `LoginTests`.
    static func checkBrowserLogin() async {
        let url = URL(string: "raven.thecommit.company://oauth?code=c&state=s")!
        let site = URL(string: "http://127.0.0.1:9")!

        let info = URL(filePath: #filePath).appending(path: "../../../../scripts/Info.plist").standardized
        let types = NSDictionary(contentsOf: info)?["CFBundleURLTypes"] as? [[String: Any]]
        check("login: the app takes the redirect address",
              types?.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] } == [OAuth.scheme])

        checkOtherCopies()
        await checkWaiting(site)

        let model = AppModel()
        model.openURL(url)
        check("login: a callback nobody waits for changes nothing", model.browserStep == .idle && model.session == nil)
        model.logInInBrowser(site, socketURL: nil)
        await wait("login: a site that cannot be reached is said in the form") {
            model.browserStep == .failed("Can't reach the site. Check the address and your connection.")
        }
        model.logInInBrowser(site, socketURL: nil)
        model.openURL(url)
        model.cancelBrowserLogin()
        try? await Task.sleep(for: .milliseconds(300))
        check("login: Cancel leaves a clean form", model.browserStep == .idle)
        await checkSettingsCloses()

        let browserLogin = Credentials(tokens: OAuthTokens(
            siteURL: site, clientID: "c", accessToken: "a", refreshToken: "r", expiresAt: .now + 3600))

        func fields(_ step: AppModel.BrowserStep, previous: Credentials? = nil) async -> Int {
            let view = LoginView(message: nil, previous: previous, logIn: { _ in }, step: step)
            let window = offscreenWindow(view, width: 640, height: 600)
            try? await Task.sleep(for: .milliseconds(200))
            defer { window.contentView = nil }
            return window.contentView.map { views(NSTextField.self, in: $0).filter(\.isEditable).count } ?? -1
        }
        check("login: the browser needs only the address", await fields(.idle) == 1)
        check("login: a site without browser login gets the key form", await fields(.unsupported) == 3)
        check("login: waiting for the browser shows no form", await fields(.waiting) == 0)
        check("login: after a browser login the form is the browser's", await fields(.idle, previous: browserLogin) == 1)
    }

    private static func checkOtherCopies() {
        let callback = URL(string: "raven.thecommit.company://oauth?code=c&state=s")!
        let mine = URL(filePath: "/Applications/Raven.app"), other = URL(filePath: "/tmp/build-dev/Raven Dev.app")
        let release = URL(filePath: "/tmp/new/Raven.app"), stranger = URL(filePath: "/Applications/Other.app"), old = URL(filePath: "/tmp/old/Raven.app")
        let running = [
            OtherCopies.Running(bundleID: "github.harshtandiya.frappe-raven", bundleURL: mine, processID: 1),
            OtherCopies.Running(bundleID: "local.raven-mac" + ".dev", bundleURL: other, processID: 2),
            OtherCopies.Running(bundleID: "github.harshtandiya.frappe-raven", bundleURL: release, processID: 6),
            OtherCopies.Running(bundleID: "github.harshtandiya.frappe-ravener", bundleURL: stranger, processID: 7),
            OtherCopies.Running(bundleID: "com.example.other", bundleURL: stranger, processID: 3),
            OtherCopies.Running(bundleID: "local.raven-macros", bundleURL: stranger, processID: 4),
            // Runs, and does not take the scheme.
            OtherCopies.Running(bundleID: "local.raven-mac", bundleURL: old, processID: 5),
        ]
        func to(_ url: URL, passedOn: URL? = nil) -> [URL] {
            OtherCopies.recipients(of: url, passedOn: passedOn, claiming: [mine, other, release, stranger], running: running, me: 1)
        }
        check("login: a callback for another copy goes to the other running ones of ours only", to(callback) == [other, release])
        check("login: one that comes back is dropped", to(callback, passedOn: callback).isEmpty)
        check("login: a foreign address is never passed on",
              to(URL(string: "https://oauth?code=c&state=s")!).isEmpty && to(URL(string: "other.app://oauth")!).isEmpty)

        let model = AppModel()
        var handed: [URL] = []
        model.findCopies = { to($0, passedOn: $1) }
        model.handOver = { url, _ in handed.append(url) }
        model.openURL(callback)
        model.openURL(callback)
        check("login: it is passed on once to each and not twice", handed == [callback, callback])
    }

    /// The wait for the browser, without a site: the request is made here.
    private static func checkWaiting(_ site: URL) async {
        guard let request = OAuth.Request(siteURL: site, clientID: "c") else { return check("login: a request", false) }
        let model = AppModel()
        var opened: [URL] = []
        var handed = 0
        model.openInBrowser = { url in
            opened.append(url)
            return true
        }
        model.findCopies = { _, _ in [URL(filePath: "/tmp/Raven.app")] }
        model.handOver = { _, _ in handed += 1 }
        model.awaitCallback(of: request, socketURL: nil)
        model.openLoginPage()
        check("login: opening the page again opens the same request", opened == [request.url, request.url] && model.browserStep == .waiting)
        let state = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value
        model.openURL(URL(string: "raven.thecommit.company://oauth?error=access_denied&state=\(state ?? "")")!)
        await wait("login: its own callback ends the wait") { model.browserStep == .failed("You didn't allow the login in the browser.") }
        check("login: its own callback is not passed on", handed == 0)
        model.openLoginPage()
        check("login: after the wait there is no page to open", opened.count == 2)

        model.openInBrowser = { _ in false }
        model.awaitCallback(of: request, socketURL: nil)
        check("login: a browser that does not open is said in the form",
              model.browserStep == .failed("Couldn't open the login page in your browser. Try again."))
    }

    private static func checkSettingsCloses() async {
        func window(for model: AppModel) async -> NSWindow {
            let window = OffscreenWindow(
                contentRect: NSRect(x: -30000, y: -30000, width: 500, height: 400), styleMask: [.titled, .closable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(model: model))
            window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
            window.orderFrontRegardless()
            await wait(until: { window.isVisible && model.settingsWindow === window })
            return window
        }
        let model = AppModel()
        var mainOpened = 0
        model.openMainWindow = { mainOpened += 1 }
        let settings = await window(for: model)
        guard settings.screen == nil else {
            settings.orderOut(nil)
            return check("settings: the window stays off screen", false)
        }
        check("settings: opened logged out, it stays", settings.isVisible && model.settingsWindow === settings && mainOpened == 0)

        // As when the confirmation that holds the button is still there.
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        settings.beginSheet(sheet, completionHandler: nil)
        model.logOut()
        await wait("settings: logging out closes it, sheet and all, and brings the main window") {
            !settings.isVisible && settings.attachedSheet == nil && mainOpened == 1
        }
        model.logOut()
        try? await Task.sleep(for: .milliseconds(100))
        check("settings: a closed window is left alone", mainOpened == 1)
        settings.contentView = nil
    }

    // MARK: Live server

    /// The whole browser login against the test server, with the browser's part done by hand: Alice's password goes
    /// to the site's login, never to the app.
    static func checkBrowserLoginLive(_ aliceLogin: Credentials, _ bobLogin: Credentials) async {
        let repo = URL(filePath: #filePath).appending(path: "../../../..").standardized
        guard let password = try? String(contentsOf: repo.appending(path: ".local/alice.pw"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
            let bob = try? await Session.open(bobLogin, notifier: Notifier())
        else { return check("login live: Alice's password and Bob's session", false) }
        let browser = Browser(site: aliceLogin.siteURL)
        let form = [("usr", "alice@example.com"), ("pwd", password)]
        check("login live: the browser is logged in on the site", await browser.post("/api/method/login", form).status == 200)

        let model = AppModel()
        var opened: URL?
        model.openInBrowser = { url in
            opened = url
            return true
        }
        model.logInInBrowser(aliceLogin.siteURL, socketURL: aliceLogin.socketURL)
        await wait("login live: the app waits for the browser") { model.browserStep == .waiting }
        guard let authorize = opened, let callback = await browser.allow(authorize) else {
            return check("login live: the site sends the browser back with a code", false)
        }
        var forged = URLComponents(url: callback, resolvingAgainstBaseURL: false)!
        forged.queryItems = [URLQueryItem(name: "code", value: "x"), URLQueryItem(name: "state", value: "y")]
        model.openURL(forged.url!)
        check("login live: a callback with another state is ignored", model.browserStep == .waiting)
        model.openURL(callback)
        await wait("login live: the app is logged in") { model.session != nil }
        guard let session = model.session, let oauth = session.credentials.oauth else {
            return check("login live: with tokens, \(model.browserStep)", false)
        }
        check("login live: as Alice, with tokens and no key",
              session.me.id == "alice@example.com" && session.credentials.apiKey.isEmpty && oauth.tokens.refreshToken != nil)

        guard let dm = session.channels.values.first(where: { $0.isDirectMessage && $0.peerID == bob.me.id })?.id,
              let room = session.channels.values.first(where: {
                  !$0.isDirectMessage && $0.isMember && bob.channels[$0.id]?.isMember == true
              })?.id
        else { return check("login live: a DM and a channel", false) }

        // A connection of its own: the app also fetches a channel with news, which would hide a room never joined.
        let live = RealtimeConnection(credentials: session.credentials, siteName: session.site.siteName)
        var joins = 0
        var heard: Set<String> = []
        let listening = Task {
            for await event in live.events {
                if case .connected = event { joins += 1 }
                if case .messageCreated(let message) = event { heard.insert(message.plainText) }
            }
        }
        await live.start()
        await wait("login live: the live connection opens with the token") { joins == 1 }
        func arrivesLive(_ channel: String, _ name: String) async {
            await live.subscribe(to: channel)
            // Subscriptions have no confirmation.
            try? await Task.sleep(for: .seconds(2))
            let text = "selftest login \(UUID().uuidString)"
            _ = try? await bob.client.send(html: MessageHTML.escape(text), to: channel)
            await wait(name) { heard.contains(text) }
        }
        await arrivesLive(dm, "login live: and brings what the other person writes")

        let old = oauth.tokens
        let renewed = try? await oauth.accessToken(replacing: old.accessToken)
        check("login live: a refresh gives a new pair",
              renewed != nil && renewed != old.accessToken && oauth.tokens.refreshToken != old.refreshToken)
        check("login live: the old access token is refused", await browser.status(bearer: old.accessToken) == 401)
        check("login live: the new one is taken", await browser.status(bearer: oauth.tokens.accessToken) == 200)
        let spent = await browser.post(
            "/api/method/frappe.integrations.oauth2.get_token",
            [("grant_type", "refresh_token"), ("refresh_token", old.refreshToken ?? ""), ("client_id", old.clientID)],
            bare: true)
        check("login live: the old refresh token is refused", spent.status == 400)
        check("login live: a refresh leaves the connection alone", joins == 1)
        await arrivesLive(room, "login live: a channel joined after the refresh is heard too")
        await live.stop()
        listening.cancel()

        // The site ends this login, as "Log out other devices" does.
        let last = oauth.tokens
        _ = await browser.post(
            "/api/method/frappe.integrations.oauth2.revoke_token",
            [("token", last.refreshToken ?? ""), ("token_type_hint", "refresh_token"), ("client_id", last.clientID)], bare: true)
        _ = try? await session.client.users()
        await wait("login live: an ended login goes back to the form") { model.session == nil }
        let message = if case .loggedOut(let text) = model.phase { text ?? "" } else { "" }
        check("login live: with the address filled in and a clear line",
              model.rejectedLogin?.siteURL == aliceLogin.siteURL && model.rejectedLogin?.oauth != nil && message.contains("has ended"))

        // And once more, to log out by hand.
        model.logInInBrowser(aliceLogin.siteURL, socketURL: aliceLogin.socketURL)
        await wait("login live: a second login waits") { model.browserStep == .waiting }
        if let authorize = opened, let callback = await browser.allow(authorize) { model.openURL(callback) }
        await wait("login live: a second login") { model.session != nil }
        let tokens = model.session?.credentials.oauth?.tokens
        model.logOut()
        var status = 200
        for _ in 0..<100 where status != 401 {
            try? await Task.sleep(for: .milliseconds(100))
            status = await browser.status(bearer: tokens?.accessToken ?? "")
        }
        check("login live: logging out revokes the tokens", status == 401)

        _ = await browser.get("/api/method/logout")
        for channel in [dm, room] { await deleteTestMessages(of: bob, in: channel) }
    }
}

/// The browser's part: it keeps the cookie of the site's login and does not follow redirects.
private final class Browser: NSObject, URLSessionTaskDelegate {
    private let site: URL
    private let cookies = URLSession(configuration: .ephemeral)
    private let bare: URLSession

    init(site: URL) {
        self.site = site
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        bare = URLSession(configuration: configuration)
    }

    nonisolated func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    struct Reply {
        var status = 0
        var location: URL?
        var text = ""
    }

    func get(_ path: String) async -> Reply { await send(URLRequest(url: URL(string: path, relativeTo: site)!), over: cookies) }

    /// `bare`: without the cookie, as the app or a thief would ask.
    func post(_ path: String, _ form: [(String, String)], bare isBare: Bool = false) async -> Reply {
        var request = URLRequest(url: URL(string: path, relativeTo: site)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var safe = CharacterSet.alphanumerics
        safe.insert(charactersIn: "-._~")
        request.httpBody = Data(form.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: safe) ?? "")" }
            .joined(separator: "&").utf8)
        return await send(request, over: isBare ? bare : cookies)
    }

    func status(bearer token: String) async -> Int {
        var request = URLRequest(url: URL(string: "/api/method/frappe.auth.get_logged_user", relativeTo: site)!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return await send(request, over: bare).status
    }

    /// Opens the authorize page, presses Allow when the site asks, and returns the address it sends us to.
    func allow(_ authorize: URL) async -> URL? {
        var reply = await send(URLRequest(url: authorize), over: cookies)
        if let token = reply.text.firstMatch(of: /name="csrf_token" value="([^"]+)"/)?.1,
           let action = reply.text.firstMatch(of: /method="POST" action="([^"]+)"/)?.1 {
            let path = String(action).replacingOccurrences(of: "&amp;", with: "&")
            reply = await post(path, [("csrf_token", String(token))])
        }
        return reply.location?.scheme == OAuth.scheme ? reply.location : nil
    }

    private func send(_ request: URLRequest, over session: URLSession) async -> Reply {
        guard let (data, response) = try? await session.data(for: request, delegate: self),
              let response = response as? HTTPURLResponse
        else { return Reply() }
        return Reply(
            status: response.statusCode, location: response.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:)),
            text: String(decoding: data, as: UTF8.self))
    }
}
#endif
