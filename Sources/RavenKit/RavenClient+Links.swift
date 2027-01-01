import Darwin
import Foundation
import os

/// A stored link preview returned by Raven (`get_messages` side-car, `get_previews`, or `link_previews_updated`).
/// Never fetched from the linked site by this app: Raven fetches the metadata and hands it out.
public struct LinkPreview: Sendable, Hashable {
    public enum Status: String, Sendable, Hashable {
        case pending = "Pending"
        case fetched = "Fetched"
        case failed = "Failed"
        case blocked = "Blocked"
    }

    /// The server's normalized spelling (used to match `link_previews_updated` events).
    public var url: String
    public var provider: String
    public var status: Status
    public var title: String
    public var description: String
    public var image: String?
    public var imageWidth: Double?
    public var imageHeight: Double?
    public var siteName: String

    public init(
        url: String, provider: String = "Other", status: Status = .fetched, title: String,
        description: String = "", image: String? = nil, imageWidth: Double? = nil, imageHeight: Double? = nil,
        siteName: String = ""
    ) {
        self.url = url
        self.provider = provider
        self.status = status
        self.title = title
        self.description = description
        self.image = image
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.siteName = siteName
    }

    /// Whether the card should be drawn: fetched with a non-empty cleaned title, matching the web app.
    public var isDisplayable: Bool {
        status == .fetched && !Self.cleanText(title).isEmpty
    }

    /// First non-empty line of a message's newline-separated `links` field (matches web `firstLink`).
    public static func firstLink(in links: String?) -> String? {
        links?.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    /// The link a click opens: always the message's own raw link through `MessageHTML.safeLink`,
    /// never the preview's own `url` if its host differs.
    public static func safeOpenURL(messageLink: String, previewURL: String? = nil) -> URL? {
        guard let target = MessageHTML.safeLink(messageLink),
              let scheme = target.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return nil }
        return target
    }

    /// Mirrors what the web app skips for generic link preview cards:
    /// non-http(s) links (mailto, etc.), Raven's own internal app paths on the site origin, and the one skipped video.
    public static func isSafePreviewLink(_ rawURL: String, siteURL: URL? = nil) -> Bool {
        guard let url = safeOpenURL(messageLink: rawURL) else { return false }
        if isNeverPreviewYouTube(url) { return false }
        if let siteOrigin = siteURL?.origin, url.origin == siteOrigin {
            let path = url.path(percentEncoded: false).lowercased()
            if pathIsUnder(path, "/raven") { return false }
            if siteAppPrefixes.contains(where: { pathIsUnder(path, $0) }) { return false }
        }
        return true
    }

    /// Fallback when a message came from an endpoint that omits the `links` column (e.g. `get_all_threads`).
    /// Reads only `<a href="...">` outside code spans and `<pre>` blocks.
    public static func extractLinks(from html: String) -> String {
        guard !html.isEmpty else { return "" }
        var found: [String] = []
        collectLinks(in: MessageHTML.parse(html), into: &found)
        return found.joined(separator: "\n")
    }

    /// Treats preview text as untrusted: strips C0/C1 control characters and bidi override/isolate marks,
    /// collapses excessive whitespace runs, and caps length.
    public static func cleanText(_ text: String, maxLength: Int = 500) -> String {
        guard !text.isEmpty else { return "" }
        var out = String.UnicodeScalarView()
        out.reserveCapacity(min(text.unicodeScalars.count, maxLength))
        var count = 0
        for scalar in text.unicodeScalars {
            if count >= maxLength { break }
            let value = scalar.value
            // Drop control chars (keep newline and space) and bidi embedding/override/isolate controls.
            if value < 0x20 && value != 0x0A && value != 0x09 { continue }
            if (0x7F...0x9F).contains(value) { continue }
            if (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value) { continue }
            out.append(value == 0x09 ? " " : scalar)
            count += 1
        }
        return String(out).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns a safe image URL string for display/loading, or nil if disallowed.
    /// Allows site-relative `/...` (not `//`) and public `https://` URLs.
    public static func safeImageURL(_ raw: String?, siteURL: URL? = nil) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("/"), !raw.hasPrefix("//") { return raw }
        guard let url = URL(string: raw) else { return nil }
        if let siteOrigin = siteURL?.origin, url.origin == siteOrigin { return raw }
        return PreviewImagePolicy.isAllowedForeignURL(url) ? raw : nil
    }

    private static let siteAppPrefixes = [
        "/app", "/desk", "/api", "/private", "/files", "/assets", "/login", "/crm", "/helpdesk",
    ]

    private static func pathIsUnder(_ path: String, _ prefix: String) -> Bool {
        path == prefix || path.hasPrefix(prefix + "/")
    }

    private static func isNeverPreviewYouTube(_ url: URL) -> Bool {
        guard let rawHost = url.host(percentEncoded: false)?.lowercased() else { return false }
        let host = rawHost.replacing(/^(www|m|music)\./, with: "")
        let id: String?
        if host == "youtu.be" {
            id = url.pathComponents.dropFirst().first
        } else if host == "youtube.com" || host == "youtube-nocookie.com" {
            let path = url.path(percentEncoded: false)
            if path == "/watch" {
                id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
            } else if let match = path.firstMatch(of: /^\/(?:embed|shorts|live|v)\/([\w-]+)/) {
                id = String(match.1)
            } else {
                id = nil
            }
        } else {
            return false
        }
        return id == "dQw4w9WgXcQ"
    }

    private static func collectLinks(in blocks: [MessageHTML.Block], into out: inout [String]) {
        for block in blocks {
            switch block {
            case .paragraph(let inlines), .heading(_, let inlines):
                collectLinks(in: inlines, into: &out)
            case .quote(let inner):
                collectLinks(in: inner, into: &out)
            case .list(_, _, let items):
                items.forEach { collectLinks(in: $0, into: &out) }
            case .table(let header, let rows):
                header.forEach { collectLinks(in: $0, into: &out) }
                rows.forEach { row in row.forEach { collectLinks(in: $0, into: &out) } }
            case .code, .image, .divider:
                break
            }
        }
    }

    private static func collectLinks(in inlines: [MessageHTML.Inline], into out: inout [String]) {
        for inline in inlines where !inline.isCode {
            if case .link(let url) = inline.target {
                let raw = url.absoluteString
                if raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://") {
                    out.append(raw)
                }
            }
        }
    }
}

extension LinkPreview {
    /// Decodes a stored preview object. `defaultStatus` fills in for `link_previews_updated`,
    /// which omits `status` and only publishes fetched previews.
    init?(_ row: WireObject, defaultStatus: Status? = nil) {
        guard let url = row.string("url") else { return nil }
        let status = row.string("status").flatMap(Status.init) ?? defaultStatus
        guard let status else { return nil }
        let width = row.number("image_width").flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let height = row.number("image_height").flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.init(
            url: url,
            provider: row.string("provider") ?? "Other",
            status: status,
            title: row.string("title") ?? "",
            description: row.string("description") ?? "",
            image: row.string("image"),
            imageWidth: width,
            imageHeight: height,
            siteName: row.string("site_name") ?? ""
        )
    }

    /// Decodes `{rawURL: previewObject | null}` returned by `get_previews` and the `get_messages` side-car.
    static func map(_ value: Any?) -> [String: LinkPreview?] {
        guard let object = WireObject(value) else { return [:] }
        var result: [String: LinkPreview?] = [:]
        result.reserveCapacity(object.fields.count)
        for (raw, entry) in object.fields {
            if entry is NSNull {
                result[raw] = .some(nil)
            } else if let row = WireObject(entry) {
                result[raw] = LinkPreview(row)
            } else {
                result[raw] = .some(nil)
            }
        }
        return result
    }
}

// MARK: - Foreign preview image policy & fetcher

/// Strict boundary for third-party preview images: HTTPS only, no credentials, no local/private hosts,
/// 5 MB limit, short timeout.
public enum PreviewImagePolicy {
    public static let maxBytes = 5 * 1024 * 1024
    public static let timeout: TimeInterval = 10
    public static let maxRedirects = 5

    public static func isAllowedForeignURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              let rawHost = url.host(percentEncoded: false), !rawHost.isEmpty
        else { return false }
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let cleaned = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard !cleaned.isEmpty, !isLocalOrPrivateHost(cleaned) else { return false }
        // Reject single-label hostnames (e.g. intranet) that aren't IP literals.
        if !cleaned.contains("."), !cleaned.contains(":") { return false }
        return true
    }

    public static func isLocalOrPrivateHost(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let cleaned = host.hasSuffix(".") ? String(host.dropLast()) : host
        if cleaned == "localhost" || cleaned.hasSuffix(".localhost")
            || cleaned.hasSuffix(".local") || cleaned.hasSuffix(".internal") {
            return true
        }
        // Standard IPv4 literal (also covers inet_aton shorthand like 127.1, 0x7f000001, 2130706433).
        var addr4 = in_addr()
        if inet_pton(AF_INET, cleaned, &addr4) == 1 || inet_aton(cleaned, &addr4) == 1 {
            return isPrivateIPv4(UInt32(bigEndian: addr4.s_addr))
        }
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, cleaned, &addr6) == 1 {
            return isPrivateIPv6(addr6)
        }
        return false
    }

    private static func isPrivateIPv4(_ ip: UInt32) -> Bool {
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF
        let b2 = (ip >> 8) & 0xFF
        if b0 == 0 { return true }                          // 0.0.0.0/8
        if b0 == 10 { return true }                         // 10.0.0.0/8
        if b0 == 100 && (64...127).contains(b1) { return true } // 100.64.0.0/10 (CGNAT)
        if b0 == 127 { return true }                        // 127.0.0.0/8
        if b0 == 169 && b1 == 254 { return true }           // 169.254.0.0/16 (link-local)
        if b0 == 172 && (16...31).contains(b1) { return true }  // 172.16.0.0/12
        if b0 == 192 && b1 == 0 && b2 == 0 { return true }  // 192.0.0.0/24
        if b0 == 192 && b1 == 168 { return true }           // 192.168.0.0/16
        if b0 == 198 && (18...19).contains(b1) { return true }  // 198.18.0.0/15
        if b0 >= 224 { return true }                        // multicast + reserved
        return false
    }

    private static func isPrivateIPv6(_ addr: in6_addr) -> Bool {
        var bytes = addr.__u6_addr.__u6_addr8
        return withUnsafeBytes(of: &bytes) { raw in
            let b = Array(raw)
            // :: (unspecified) and ::1 (loopback)
            if b[0..<15].allSatisfy({ $0 == 0 }) && (b[15] == 0 || b[15] == 1) { return true }
            // fc00::/7 (unique local)
            if (b[0] & 0xFE) == 0xFC { return true }
            // fe80::/10 (link-local)
            if b[0] == 0xFE && (b[1] & 0xC0) == 0x80 { return true }
            // ff00::/8 (multicast)
            if b[0] == 0xFF { return true }
            // IPv4-mapped (::ffff:a.b.c.d) or IPv4-compatible (::a.b.c.d)
            let isMapped = b[0..<10].allSatisfy { $0 == 0 } && b[10] == 0xFF && b[11] == 0xFF
            let isCompat = b[0..<12].allSatisfy { $0 == 0 }
            if isMapped || isCompat {
                let ip = (UInt32(b[12]) << 24) | (UInt32(b[13]) << 16) | (UInt32(b[14]) << 8) | UInt32(b[15])
                return isPrivateIPv4(ip)
            }
            return false
        }
    }
}

/// Fetches foreign HTTPS preview images without cookies, credentials, referrer, or unsafe redirects,
/// enforcing a hard streaming byte limit and short timeout.
final class PreviewImageFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum FetchError: Error, Sendable, Equatable {
        case blockedURL
        case tooLarge
        case badStatus(Int)
        case badContentType
        case tooManyRedirects
    }

    private struct Transfer {
        var continuation: CheckedContinuation<Data, any Error>
        var data = Data()
        var redirects = 0
        var failure: (any Error)?
    }

    static let shared = PreviewImageFetcher()

    private let state = OSAllocatedUnfairLock(initialState: [Int: Transfer]())
    private let maxBytes: Int
    private let timeout: TimeInterval
    private var session: URLSession!

    init(
        maxBytes: Int = PreviewImagePolicy.maxBytes,
        timeout: TimeInterval = PreviewImagePolicy.timeout,
        protocolClasses: [AnyClass]? = nil
    ) {
        self.maxBytes = maxBytes
        self.timeout = timeout
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 5
        if let protocolClasses { config.protocolClasses = protocolClasses }
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func data(from url: URL) async throws -> Data {
        guard PreviewImagePolicy.isAllowedForeignURL(url) else { throw FetchError.blockedURL }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        request.setValue(nil, forHTTPHeaderField: "Cookie")
        request.setValue(nil, forHTTPHeaderField: "Referer")
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { $0[task.taskIdentifier] = Transfer(continuation: continuation) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard request.httpMethod == "GET", let dest = request.url, PreviewImagePolicy.isAllowedForeignURL(dest) else {
            state.withLock { $0[task.taskIdentifier]?.failure = FetchError.blockedURL }
            completionHandler(nil)
            return
        }
        let tooMany = state.withLock { transfers -> Bool in
            guard var t = transfers[task.taskIdentifier] else { return true }
            t.redirects += 1
            if t.redirects > PreviewImagePolicy.maxRedirects {
                t.failure = FetchError.tooManyRedirects
                transfers[task.taskIdentifier] = t
                return true
            }
            transfers[task.taskIdentifier] = t
            return false
        }
        if tooMany {
            completionHandler(nil)
            return
        }
        var clean = request
        clean.setValue(nil, forHTTPHeaderField: "Authorization")
        clean.setValue(nil, forHTTPHeaderField: "Cookie")
        clean.setValue(nil, forHTTPHeaderField: "Referer")
        completionHandler(clean)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            state.withLock { $0[dataTask.taskIdentifier]?.failure = RavenError.badResponse }
            return completionHandler(.cancel)
        }
        guard (200..<300).contains(http.statusCode) else {
            state.withLock {
                if $0[dataTask.taskIdentifier]?.failure == nil {
                    $0[dataTask.taskIdentifier]?.failure = FetchError.badStatus(http.statusCode)
                }
            }
            return completionHandler(.cancel)
        }
        if http.expectedContentLength > Int64(maxBytes) {
            state.withLock { $0[dataTask.taskIdentifier]?.failure = FetchError.tooLarge }
            return completionHandler(.cancel)
        }
        if let mime = http.mimeType?.lowercased(),
           mime.hasPrefix("text/") || mime == "application/json" || mime == "image/svg+xml" {
            state.withLock { $0[dataTask.taskIdentifier]?.failure = FetchError.badContentType }
            return completionHandler(.cancel)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let overflow = state.withLock { transfers -> Bool in
            guard var t = transfers[dataTask.taskIdentifier] else { return false }
            if t.data.count + chunk.count > maxBytes {
                t.failure = FetchError.tooLarge
                t.data = Data()
                transfers[dataTask.taskIdentifier] = t
                return true
            }
            t.data.append(chunk)
            transfers[dataTask.taskIdentifier] = t
            return false
        }
        if overflow { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let transfer = state.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let failure = transfer.failure {
            transfer.continuation.resume(throwing: failure)
        } else if let error {
            transfer.continuation.resume(throwing: SiteHTTP.readable(error))
        } else {
            transfer.continuation.resume(returning: transfer.data)
        }
    }
}

// MARK: - RavenClient

extension RavenClient {
    public static let maxPreviewBatch = 50

    /// Looks up stored link previews for raw URLs (at most 50 per server call). Never fetches the target site.
    public func linkPreviews(for urls: [String]) async throws -> [String: LinkPreview?] {
        let batch = Array(urls.prefix(Self.maxPreviewBatch))
        guard !batch.isEmpty else { return [:] }
        let reply = try await http.post("raven.api.preview_links.get_previews", ["urls": batch])
        return LinkPreview.map(reply)
    }

    /// Removes or restores a message's link preview for everyone. Only the sender is allowed (else 403).
    public func setLinkPreviewHidden(_ hidden: Bool, on messageID: String) async throws {
        try await http.post("raven.api.preview_links.hide_link_preview", ["message_id": messageID, "hide": hidden])
    }

    /// Downloads a link preview image. Site-relative and same-origin URLs go through `SiteHTTP`
    /// (sending the token only for the site's own `/private/files/`). Foreign URLs use `PreviewImageFetcher`
    /// with HTTPS-only, no cookies/token/referrer, no local redirects, 5 MB cap, and short timeout.
    public func previewImageData(at path: String) async throws -> Data {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/"), !trimmed.hasPrefix("//") {
            let data = try await http.data(at: trimmed)
            guard data.count <= PreviewImagePolicy.maxBytes else { throw PreviewImageFetcher.FetchError.tooLarge }
            return data
        }
        guard let url = URL(string: trimmed) else { throw PreviewImageFetcher.FetchError.blockedURL }
        if let siteOrigin = credentials.siteURL.origin, url.origin == siteOrigin {
            let data = try await http.data(at: trimmed)
            guard data.count <= PreviewImagePolicy.maxBytes else { throw PreviewImageFetcher.FetchError.tooLarge }
            return data
        }
        return try await PreviewImageFetcher.shared.data(from: url)
    }
}
