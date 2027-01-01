import Foundation

/// One Frappe site over HTTP. Every request and every rule about the API secret goes through here.
struct SiteHTTP: Sendable {
    let siteURL: URL
    /// nil for guest calls.
    var credentials: Credentials?
    var session: URLSession = SiteHTTP.sharedSession

    static let sharedSession = makeSession()

    static func makeSession(protocolClasses: [AnyClass]? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        return URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
    }

    /// Returns what Frappe puts under "message"; nil when the method returned nothing.
    func get(_ method: String, _ parameters: [(String, String)] = []) async throws -> Any? {
        let query = parameters.map { "\(Self.encode($0))=\(Self.encode($1))" }.joined(separator: "&")
        return try await call(try request(method, query: query))
    }

    @discardableResult
    func post(_ method: String, _ body: [String: Any]) async throws -> Any? {
        var request = try request(method, query: "")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await call(request)
    }

    @discardableResult
    func putResource(_ doctype: String, name: String, body: [String: Any]) async throws -> Any? {
        let path = "/api/resource/\(Self.encode(doctype))/\(Self.encode(name))"
        guard let url = URL(string: path, relativeTo: siteURL)?.absoluteURL else { throw RavenError.badResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(request)
        guard let reply = WireObject(data) else { throw RavenError.badResponse }
        return reply.fields["data"]
    }

    func getResource(_ doctype: String, name: String) async throws -> Any? {
        let path = "/api/resource/\(Self.encode(doctype))/\(Self.encode(name))"
        guard let url = URL(string: path, relativeTo: siteURL)?.absoluteURL else { throw RavenError.badResponse }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data = try await send(request)
        guard let reply = WireObject(data) else { throw RavenError.badResponse }
        return reply.fields["data"]
    }

    func upload(
        _ method: String, file: URL, boundary: String, timeout: TimeInterval = 180,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Any? {
        var request = try request(method, query: "")
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let data = try await send(request, uploadFile: file, progress: progress)
        return WireObject(data)?.fields["message"]
    }

    func deleteResource(_ doctype: String, name: String) async throws {
        let text = "/api/resource/\(Self.encode(doctype))/\(Self.encode(name))"
        guard let url = URL(string: text, relativeTo: siteURL)?.absoluteURL else { throw RavenError.badResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        _ = try await send(request)
    }

    func data(at path: String) async throws -> Data {
        guard let url = fileURL(path) else { throw RavenError.badResponse }
        return try await send(URLRequest(url: url), withSecret: Self.wantsSecret(url))
    }

    /// The web app's page, for what the API does not say (see `KlipyConfig`). One fixed path of the site itself, with
    /// the login: not through `data(at:)`, whose paths come from messages and get no login for this.
    func webAppPage() async throws -> Data {
        guard let url = URL(string: "/raven", relativeTo: siteURL)?.absoluteURL else { throw RavenError.badResponse }
        return try await send(URLRequest(url: url))
    }

    /// Same rules as `data(at:)`, but the body goes to disk, so a large file never sits in memory.
    func download(at path: String, progress: (@Sendable (Double) -> Void)?) async throws -> URL {
        guard let url = fileURL(path) else { throw RavenError.badResponse }
        return try await authorized(URLRequest(url: url), withSecret: Self.wantsSecret(url)) { request in
            try await performDownload(request, progress: progress)
        }
    }

    /// Adds the secret only for this site's own origin, over TLS or on this Mac. A browser login passes the token
    /// to send as `bearer`; without one, its request goes out bare.
    func authorize(_ request: inout URLRequest, bearer: String? = nil) {
        guard let credentials, mayCarrySecret(request.url) else { return }
        if credentials.oauth == nil {
            request.setValue("token \(credentials.apiKey):\(credentials.apiSecret)", forHTTPHeaderField: "Authorization")
        } else if let bearer {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
    }

    private func mayCarrySecret(_ url: URL?) -> Bool {
        guard let credentials, let url, let origin = url.origin, url.isSafeForSecrets else { return false }
        // Tokens know their own site, and go nowhere else even if the address in the credentials says otherwise.
        if let oauth = credentials.oauth, siteURL.origin != oauth.tokens.siteURL.origin { return false }
        return origin == siteURL.origin || origin == credentials.liveURL.origin
    }

    /// `sent` is the request's own Authorization header: a token that has been renewed since must not show either.
    func redacted(_ text: String, sent: String? = nil) -> String {
        let tokens = credentials?.oauth?.tokens
        let secrets = [
            credentials?.apiSecret, tokens?.accessToken, tokens?.refreshToken,
            sent?.split(whereSeparator: { $0 == " " || $0 == ":" }).last.map(String.init),
        ]
        return secrets.compactMap(\.self).filter { !$0.isEmpty }
            .reduce(text) { $0.replacingOccurrences(of: $1, with: "•••") }
    }

    /// Like JavaScript's encodeURIComponent. URLComponents leaves "+" alone, and Frappe reads that as a space.
    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private func request(_ method: String, query: String) throws -> URLRequest {
        let text = "/api/method/\(method)" + (query.isEmpty ? "" : "?\(query)")
        guard let url = URL(string: text, relativeTo: siteURL)?.absoluteURL else { throw RavenError.badResponse }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func call(_ request: URLRequest) async throws -> Any? {
        let data = try await send(request)
        guard let reply = WireObject(data) else { throw RavenError.badResponse }
        return reply.fields["message"]
    }

    /// A browser login's token is renewed before it runs out, and once after a 401. Then the request goes out a
    /// second time, which is safe even for a message: a 401 means the site did not take it.
    private func send(
        _ request: URLRequest, withSecret: Bool = true, uploadFile: URL? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Data {
        try await authorized(request, withSecret: withSecret) { request in
            try await perform(request, uploadFile: uploadFile, progress: progress)
        }
    }

    private func authorized<T>(
        _ request: URLRequest, withSecret: Bool, _ run: (URLRequest) async throws -> T
    ) async throws -> T {
        var request = request
        guard withSecret, let oauth = credentials?.oauth, mayCarrySecret(request.url) else {
            if withSecret { authorize(&request) }
            return try await run(request)
        }
        let token = try await oauth.accessToken(replacing: nil, over: session)
        authorize(&request, bearer: token)
        do {
            return try await run(request)
        } catch RavenError.notAuthorized {
            let newer = try await oauth.accessToken(replacing: token, over: session)
            guard newer != token else { throw RavenError.notAuthorized }
            authorize(&request, bearer: newer)
            return try await run(request)
        }
    }

    private func perform(
        _ request: URLRequest, uploadFile: URL? = nil, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            if let uploadFile {
                let delegate = TransferDelegate(progress: progress)
                (data, response) = try await session.upload(for: request, fromFile: uploadFile, delegate: delegate)
            } else {
                (data, response) = try await session.data(for: request)
            }
        } catch {
            throw Self.readable(error)
        }
        try check(response, of: request) { data }
        return data
    }

    /// A temporary file with the whole body. The caller moves it away or removes it.
    private func performDownload(_ request: URLRequest, progress: (@Sendable (Double) -> Void)?) async throws -> URL {
        let (file, response): (URL, URLResponse)
        do {
            (file, response) = try await session.download(for: request, delegate: TransferDelegate(progress: progress))
        } catch {
            throw Self.readable(error)
        }
        do {
            // An error page is short. A few KB hold what Frappe has to say.
            try check(response, of: request) {
                let handle = try? FileHandle(forReadingFrom: file)
                defer { try? handle?.close() }
                return (try? handle?.read(upToCount: 64 * 1024)) ?? Data()
            }
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return file
    }

    private func check(_ response: URLResponse, of request: URLRequest, body: () -> Data) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw RavenError.badResponse }
        switch status {
        case 200..<300: return
        case 401 where request.value(forHTTPHeaderField: "Authorization") != nil: throw RavenError.notAuthorized
        default:
            let sent = request.value(forHTTPHeaderField: "Authorization")
            throw RavenError.server(status: status, message: redacted(WireError.text(in: body(), status: status), sent: sent))
        }
    }

    static func readable(_ error: any Error) -> any Error {
        guard let error = error as? URLError else { return error }
        switch error.code {
        case .cancelled:
            return CancellationError()
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .appTransportSecurityRequiresSecureConnection:
            return RavenError.server(status: 0, message: error.localizedDescription)
        case .badServerResponse, .cannotParseResponse, .httpTooManyRedirects, .unsupportedURL, .badURL:
            return RavenError.badResponse
        default:
            return RavenError.offline
        }
    }

    // MARK: Files

    /// File names come from other people and may hold spaces, "#" or a whole foreign URL.
    private func fileURL(_ path: String) -> URL? {
        let text = path.hasPrefix("/") && !path.hasPrefix("//") ? Self.encodedPath(path) : path
        guard let url = URL(string: text, relativeTo: siteURL)?.absoluteURL, let origin = url.origin,
              url.scheme == "https" || origin == siteURL.origin
        else { return nil }
        return url
    }

    /// Frappe stores names both raw ("a b#1.png") and encoded ("a%20b.png"). Both have to end up encoded once.
    private static func encodedPath(_ path: String) -> String {
        let parts = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let raw = parts[0].removingPercentEncoding ?? parts[0]
        let encoded = raw.split(separator: "/", omittingEmptySubsequences: false).map { encode(String($0)) }
        return encoded.joined(separator: "/") + (parts.count > 1 ? "?\(parts[1])" : "")
    }

    /// A message can name any path as its image. Without this check it could call an API method as the user.
    private static func wantsSecret(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: false)
        let query = url.query(percentEncoded: false) ?? ""
        return path.hasPrefix("/private/files/") && !path.contains("..") && !query.contains("cmd")
    }
}

/// Keeps redirect safety on upload and download tasks and reports how far they are.
final class TransferDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let progress: (@Sendable (Double) -> Void)?
    /// Watches a download, which reports no body bytes to a task delegate. Set once, before the task runs.
    private var watch: NSKeyValueObservation?

    init(progress: (@Sendable (Double) -> Void)?) { self.progress = progress }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        guard let progress, task is URLSessionDownloadTask else { return }
        watch = task.progress.observe(\.fractionCompleted) { value, _ in progress(min(1, max(0, value.fractionCompleted))) }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(RedirectGuard.follow(request, from: task.originalRequest?.url))
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        guard let progress, totalBytesExpectedToSend > 0 else { return }
        progress(min(1, max(0, Double(totalBytesSent) / Double(totalBytesExpectedToSend))))
    }
}

/// Drops the secret when a redirect leaves the origin the request was made for.
final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(Self.follow(request, from: task.originalRequest?.url))
    }

    static func follow(_ request: URLRequest, from original: URL?) -> URLRequest? {
        if let origin = request.url?.origin, origin == original?.origin { return request }
        // A 307 repeats the body, and that is the user's message.
        guard request.httpMethod == "GET" else { return nil }
        var request = request
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        return request
    }
}

extension URL {
    /// "scheme://host[:port]" without a default port. ws counts as http. nil for anything that is not web.
    var origin: String? {
        guard let host = host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        let scheme: String
        let defaultPort: Int
        switch self.scheme?.lowercased() {
        case "https", "wss": (scheme, defaultPort) = ("https", 443)
        case "http", "ws": (scheme, defaultPort) = ("http", 80)
        default: return nil
        }
        let name = host.contains(":") ? "[\(host)]" : host
        guard let port, port != defaultPort else { return "\(scheme)://\(name)" }
        return "\(scheme)://\(name):\(port)"
    }

    var isSafeForSecrets: Bool {
        guard let origin else { return false }
        return origin.hasPrefix("https:") || Self.isLocal(host: host(percentEncoded: false) ?? "")
    }

    static func isLocal(host: String) -> Bool {
        let host = host.lowercased()
        return host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1"
    }
}

/// Printing or dumping credentials, or anything that holds them, must not show the secret.
extension Credentials: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "Credentials(\(siteURL.origin ?? "?"))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["siteURL": siteURL]) }
}
