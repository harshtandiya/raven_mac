import RavenKit
import SwiftUI

struct LoginView: View {
    let message: String?
    let logIn: (Credentials) async throws -> Void

    @ViewState private var site = ""
    @ViewState private var key = ""
    @ViewState private var secret = ""
    @ViewState private var socket = ""
    @ViewState private var showsSocket = false
    @ViewState private var error: String?
    @ViewState private var isBusy = false

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.tint)
                    .padding(.bottom, 6)
                Text("Log in to Raven").font(.title2.weight(.semibold))
                Text("Use an API key from your Frappe site.").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 12) {
                field("Site address") { TextField("chat.example.com", text: $site).textContentType(.URL) }
                field("API key") { TextField("", text: $key) }
                field("API secret") { SecureField("", text: $secret) }
                if isLocal {
                    DisclosureGroup("Local bench", isExpanded: $showsSocket) {
                        field("Socket address") { TextField("http://localhost:9000", text: $socket) }
                            .padding(.top, 6)
                    }
                    .font(.callout)
                }
            }
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)
            .disabled(isBusy)

            if let text = error ?? message {
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: submit) {
                ZStack {
                    Text("Log In").opacity(isBusy ? 0 : 1)
                    if isBusy { ProgressView().controlSize(.small) }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(isBusy || [site, key, secret].contains { $0.allSatisfy(\.isWhitespace) })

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

    private var isLocal: Bool { site.contains("localhost") || site.contains("127.0.0.1") }

    private func field(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary).accessibilityHidden(true)
            content().accessibilityLabel(title)
        }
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
