import RavenKit
import SwiftUI

/// Logging in: the site's address and the browser, or an API key.
struct LoginView: View {
    let message: String?
    let logIn: (Credentials) async throws -> Void
    let step: AppModel.BrowserStep
    let continueInBrowser: (URL, URL?) -> Void
    let openAgain: () -> Void
    /// Ends a wait for the browser, and takes away what the last try said.
    let cancel: () -> Void

    private enum Field { case site, key, secret }

    @ViewState private var site: String
    @ViewState private var key = ""
    @ViewState private var secret = ""
    @ViewState private var socket: String
    @ViewState private var showsSocket: Bool
    @ViewState private var usesKey: Bool
    @ViewState private var error: String?
    @ViewState private var isBusy = false
    @FocusState private var focus: Field?

    /// `previous` gives its addresses and its kind of login only, never its key, secret or tokens.
    init(
        message: String?, previous: Credentials? = nil, logIn: @escaping (Credentials) async throws -> Void,
        step: AppModel.BrowserStep = .idle, continueInBrowser: @escaping (URL, URL?) -> Void = { _, _ in },
        openAgain: @escaping () -> Void = {}, cancel: @escaping () -> Void = {}
    ) {
        self.message = message
        self.logIn = logIn
        self.step = step
        self.continueInBrowser = continueInBrowser
        self.openAgain = openAgain
        self.cancel = cancel
        _site = ViewState(initialValue: previous?.siteURL.absoluteString ?? "")
        _socket = ViewState(initialValue: previous?.socketURL?.absoluteString ?? "")
        _showsSocket = ViewState(initialValue: previous?.socketURL != nil)
        _usesKey = ViewState(initialValue: previous.map { $0.oauth == nil } ?? false)
    }

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 6) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                Text("Log in to Raven").font(.title2.weight(.semibold))
                if !isAway {
                    Text(usesKey ? "Use an API key from your Frappe site." : "You log in on your site, in your browser.")
                        .foregroundStyle(.secondary)
                }
            }
            if isAway { waiting } else { form }
        }
        .frame(width: 340)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: step, initial: true) { if step == .unsupported { usesKey = true } }
    }

    /// The form makes way while the browser has the login.
    private var isAway: Bool { step == .waiting || step == .finishing }

    @ViewBuilder private var waiting: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(step == .waiting ? "Finish logging in in your browser" : "Logging in…").font(.headline)
        }
        if step == .waiting {
            Text("Ended up on your site, for example after an email link? Open the page again. You are logged in already.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 10) {
                Button("Cancel", action: cancel)
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
                Button("Open the Page Again", action: openAgain)
                    .buttonStyle(.link)
            }
        }
    }

    @ViewBuilder private var form: some View {
        Form {
            TextField("Site address", text: $site, prompt: Text("chat.example.com")).textContentType(.URL)
                .focused($focus, equals: .site)
            if usesKey {
                TextField("API key", text: $key).focused($focus, equals: .key)
                SecureField("API secret", text: $secret).focused($focus, equals: .secret)
            }
            if isLocal {
                DisclosureGroup("Local bench", isExpanded: $showsSocket) {
                    // The disclosure group cuts off the field's outline without this room.
                    TextField("Socket address", text: $socket, prompt: Text(socketGuess))
                        .padding(.vertical, 2)
                        .padding(.trailing, 1)
                }
            }
        }
        .formStyle(.columns)
        .textFieldStyle(.roundedBorder)
        .controlSize(.large)
        .disabled(isWorking)
        // The first empty one.
        .onAppear { focusFirstEmpty() }
        .onChange(of: usesKey) { focusFirstEmpty() }

        if let text = failure {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        } else if step == .unsupported {
            Label("This site doesn't offer browser login. Use an API key.", systemImage: "info.circle")
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }

        VStack(spacing: 10) {
            Button(action: submit) {
                ZStack {
                    Text(usesKey ? "Log In" : "Continue")
                        .buttonInk(isEnabled: !isIncomplete)
                        .opacity(isWorking ? 0 : 1)
                    if isWorking { ProgressView().controlSize(.small) }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(isIncomplete ? Theme.fill : Theme.button)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(isWorking || isIncomplete)

            Button(usesKey ? "Log in with your browser instead" : "Use an API key instead") {
                error = nil
                cancel()
                usesKey.toggle()
            }
            .buttonStyle(.link)
            .disabled(isBusy)
        }

        if usesKey {
            Text("To make a key, open your user profile on the site, then **Settings → API Access → Generate Keys**. The secret is shown only once.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var isWorking: Bool { isBusy || step == .checking }

    private var failure: String? {
        if let error { return error }
        if case .failed(let text) = step { return text }
        return step == .unsupported ? nil : message
    }

    private var isIncomplete: Bool { (usesKey ? [site, key, secret] : [site]).contains { $0.allSatisfy(\.isWhitespace) } }

    private var isLocal: Bool { site.contains("localhost") || site.contains("127.0.0.1") }

    /// Where the live server is looked for while the field is empty.
    private var socketGuess: String {
        guard let url = RavenClient.normalizedSiteURL(site) else { return "http://localhost:9000" }
        return Credentials(siteURL: url, apiKey: "", apiSecret: "").liveURL.absoluteString
    }

    private func focusFirstEmpty() { focus = usesKey && !site.isEmpty ? .key : .site }

    private func submit() {
        guard !isWorking else { return }
        guard let siteURL = RavenClient.normalizedSiteURL(site) else {
            error = "Enter a site address such as chat.example.com. The site must use https."
            return
        }
        let socketText = isLocal ? socket.trimmingCharacters(in: .whitespaces) : ""
        let socketURL = RavenClient.normalizedSiteURL(socketText)
        guard socketText.isEmpty || socketURL != nil else {
            error = "Enter a socket address such as http://localhost:9000, or leave it empty."
            return
        }
        error = nil
        guard usesKey else { return continueInBrowser(siteURL, socketURL) }
        cancel()
        let credentials = Credentials(
            siteURL: siteURL,
            apiKey: key.trimmingCharacters(in: .whitespacesAndNewlines),
            apiSecret: secret.trimmingCharacters(in: .whitespacesAndNewlines),
            socketURL: socketURL
        )
        isBusy = true
        Task {
            do {
                try await logIn(credentials)
            } catch RavenError.notAuthorized {
                error = "The site didn't accept this key and secret. Check both and try again."
            } catch {
                self.error = error.userText
            }
            isBusy = false
        }
    }
}
