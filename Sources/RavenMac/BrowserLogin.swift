import AuthenticationServices
import RavenKit

/// One wait for the browser. It ends once: with the callback address, with nil when the user gives up, or with an error.
///
/// The system's own browser session, not a web view: Google refuses those, and the app must not see the password.
/// It is not ephemeral, so a login that the browser already has counts.
final class BrowserLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
    let request: OAuth.Request
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL?, any Error>?

    init(_ request: OAuth.Request) { self.request = request }

    /// `opening` is false in a test run, which must not open a browser: the answer then comes through `finish`.
    func callback(opening: Bool) async throws -> URL? {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            if opening { open() }
        }
    }

    /// Also ends the browser session, when the answer came another way.
    func finish(_ result: Result<URL?, any Error>) {
        guard let continuation else { return }
        self.continuation = nil
        session?.cancel()
        session = nil
        continuation.resume(with: result)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first { $0.isVisible } ?? ASPresentationAnchor()
    }

    private func open() {
        // The system does not say on which thread it calls this.
        let session = ASWebAuthenticationSession(url: request.url, callback: .customScheme(OAuth.scheme)) { @Sendable url, error in
            let isCancel = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
            Task { @MainActor in
                // Closing the browser window is a cancel, not an error.
                if url != nil || isCancel { self.finish(.success(url)) } else { self.fail() }
            }
        }
        session.presentationContextProvider = self
        self.session = session
        if !session.start() { fail() }
    }

    private func fail() {
        finish(.failure(RavenError.server(status: 0, message: "Couldn't open the login page in your browser. Try again.")))
    }
}
