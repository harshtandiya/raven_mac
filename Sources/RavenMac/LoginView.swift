import RavenKit
import SwiftUI

struct LoginView: View {
    let message: String?
    let logIn: (Credentials) async throws -> Void

    private enum Field { case site, key, secret }

    @ViewState private var site: String
    @ViewState private var key = ""
    @ViewState private var secret = ""
    @ViewState private var socket: String
    @ViewState private var showsSocket: Bool
    @ViewState private var error: String?
    @ViewState private var isBusy = false
    @FocusState private var focus: Field?

    /// `previous` gives its addresses only, never its key or secret.
    init(message: String?, previous: Credentials? = nil, logIn: @escaping (Credentials) async throws -> Void) {
        self.message = message
        self.logIn = logIn
        _site = ViewState(initialValue: previous?.siteURL.absoluteString ?? "")
        _socket = ViewState(initialValue: previous?.socketURL?.absoluteString ?? "")
        _showsSocket = ViewState(initialValue: previous?.socketURL != nil)
    }

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 6) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                Text("Log in to Raven").font(.title2.weight(.semibold))
                Text("Use an API key from your Frappe site.").foregroundStyle(.secondary)
            }
            Form {
                TextField("Site address", text: $site, prompt: Text("chat.example.com")).textContentType(.URL)
                    .focused($focus, equals: .site)
                TextField("API key", text: $key).focused($focus, equals: .key)
                SecureField("API secret", text: $secret).focused($focus, equals: .secret)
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
            .disabled(isBusy)
            // The first empty one.
            .onAppear { focus = site.isEmpty ? .site : .key }

            if let text = error ?? message {
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: submit) {
                ZStack {
                    Text("Log In")
                        .buttonInk(isEnabled: !isIncomplete)
                        .opacity(isBusy ? 0 : 1)
                    if isBusy { ProgressView().controlSize(.small) }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(isIncomplete ? Theme.fill : Theme.button)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(isBusy || isIncomplete)

            Text("To make a key, open your user profile on the site, then **Settings → API Access → Generate Keys**. The secret is shown only once.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 340)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var isIncomplete: Bool { [site, key, secret].contains { $0.allSatisfy(\.isWhitespace) } }

    private var isLocal: Bool { site.contains("localhost") || site.contains("127.0.0.1") }

    /// Where the live server is looked for while the field is empty.
    private var socketGuess: String {
        guard let url = RavenClient.normalizedSiteURL(site) else { return "http://localhost:9000" }
        return Credentials(siteURL: url, apiKey: "", apiSecret: "").liveURL.absoluteString
    }

    private func submit() {
        guard !isBusy else { return }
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
        let credentials = Credentials(
            siteURL: siteURL,
            apiKey: key.trimmingCharacters(in: .whitespacesAndNewlines),
            apiSecret: secret.trimmingCharacters(in: .whitespacesAndNewlines),
            socketURL: socketURL
        )
        error = nil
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
