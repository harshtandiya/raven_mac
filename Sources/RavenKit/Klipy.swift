import Foundation

// GIFs from KLIPY, asked straight from this Mac as the web app asks from the browser (its `lib/klipy.ts`). KLIPY's
// rules: no proxy, their order, their media URLs. Nothing of the login goes there: its own session, no header, no
// cookie, no site address. Neither the key nor a search is ever logged.

/// What the site gives its web app for KLIPY. Raven Settings holds the key behind a permission level, so the only
/// place a user can read it is the web app's page.
public struct KlipyConfig: Sendable, Equatable {
    public var apiKey: String
    /// KLIPY's id for this user, made by the site.
    public var customerID: String?

    public init(apiKey: String, customerID: String? = nil) {
        self.apiKey = apiKey
        self.customerID = customerID
    }

    init?(boot: [String: Any]) {
        // "." and ".." would walk up the API's path.
        guard let key = boot["klipy_api_key"] as? String, !key.isEmpty, key.utf8.count <= 512, key != ".", key != ".."
        else { return nil }
        let id = boot["raven_klipy_customer_id"] as? String
        self.init(apiKey: key, customerID: id.flatMap { $0.isEmpty ? nil : $0 })
    }

    static func boot(in page: Data) -> [String: Any]? {
        guard let start = page.range(of: Data("frappe.boot = JSON.parse(".utf8))?.upperBound,
              start < page.endIndex, page[start] == UInt8(ascii: "\"")
        else { return nil }
        var index = start + 1
        while index < page.endIndex, page[index] != UInt8(ascii: "\"") {
            index += page[index] == UInt8(ascii: "\\") ? 2 : 1
        }
        guard index < page.endIndex,
              let text = try? JSONSerialization.jsonObject(with: page[start...index], options: .fragmentsAllowed) as? String
        else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }
}

/// What is taken out of the web app's page. The rest of it, with its CSRF token and personal data, is dropped.
public struct WebBoot: Sendable, Equatable {
    /// Nil when GIFs are off.
    public var klipy: KlipyConfig?
    /// False when the site has switched the year recap off.
    public var showsYearRecap: Bool

    /// Nil for a Guest, a login page, or a page without `frappe.boot`.
    public init?(page: Data) {
        guard let boot = KlipyConfig.boot(in: page), (boot["user"] as? [String: Any])?["name"] as? String != "Guest"
        else { return nil }
        klipy = KlipyConfig(boot: boot)
        showsYearRecap = (boot["raven_show_year_recap"] as? NSNumber)?.boolValue != false
    }
}

public struct KlipyMedia: Sendable, Hashable, Codable {
    /// Exactly as KLIPY sent it.
    public var url: String
    public var width: Double
    public var height: Double
}

/// A GIF that can be sent: both of its files are on KLIPY's media hosts.
public struct KlipyGif: Sendable, Hashable, Codable {
    public var slug: String
    public var title: String
    /// Small, for tiles.
    public var preview: KlipyMedia
    /// What is sent.
    public var media: KlipyMedia

    init?(_ value: Any) {
        guard let row = value as? [String: Any], let slug = row["slug"] as? String, !slug.isEmpty,
              let preview = Self.pick("sm", of: row), let media = Self.pick("md", of: row)
        else { return nil }
        self.slug = slug
        title = row["title"] as? String ?? ""
        self.preview = preview
        self.media = media
    }

    /// WebP is much smaller than GIF at the same dimensions.
    private static func pick(_ size: String, of row: [String: Any]) -> KlipyMedia? {
        let formats = (row["file"] as? [String: Any])?[size] as? [String: Any]
        guard let file = (formats?["webp"] ?? formats?["gif"]) as? [String: Any], let url = file["url"] as? String,
              KlipyClient.mediaURL(url) != nil
        else { return nil }
        return KlipyMedia(url: url, width: number(file["width"]), height: number(file["height"]))
    }

    /// 0 for anything but a plain positive number. JSON's `true` is an NSNumber too.
    private static func number(_ value: Any?) -> Double {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return 0 }
        let value = number.doubleValue
        return value > 0 && value < 1e9 ? value : 0
    }

    /// The message HTML for this GIF, the same as the web app's `buildGifHtml`.
    public var html: String {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        var attributes = [#"data-type="gif""#, "src=\"\(escaped(media.url))\"", "alt=\"\(escaped(title))\""]
        for (name, value) in [("width", media.width), ("height", media.height)] where value > 0 {
            attributes.append("\(name)=\"\(Int(value.rounded()))\"")
        }
        attributes.append("data-klipy-slug=\"\(escaped(slug))\"")
        return "<p><img \(attributes.joined(separator: " "))></p>"
    }
}

public struct KlipyPage: Sendable, Equatable {
    public var items: [KlipyGif]
    public var hasNext: Bool

    public init(items: [KlipyGif], hasNext: Bool) {
        self.items = items
        self.hasNext = hasNext
    }
}

/// `status` is KLIPY's HTTP status; 0 means no answer (offline, timeout). It holds no URL: that has the key in it.
public struct KlipyError: Error, Equatable {
    public var status: Int
    public var isRateLimited: Bool { status == 429 }

    public init(status: Int) { self.status = status }
}

public struct KlipyClient: Sendable {
    public static let perPage = 24
    static let mediaHosts: Set<String> = ["static.klipy.com", "static1.klipy.com", "static2.klipy.com"]
    static let sharedSession = makeSession()

    public let config: KlipyConfig
    let session: URLSession

    public init(_ config: KlipyConfig) { self.init(config, session: Self.sharedSession) }

    init(_ config: KlipyConfig, session: URLSession) {
        self.config = config
        self.session = session
    }

    static func makeSession(protocolClasses: [AnyClass]? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        // Memory only, so tiles that scroll back into view are not fetched again.
        configuration.urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 0)
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 30
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        return URLSession(configuration: configuration, delegate: KlipyRedirects(), delegateQueue: nil)
    }

    /// Trending for an empty query, else the search for it.
    public func gifs(_ query: String, page: Int) async throws -> KlipyPage {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var parameters = [("page", String(page)), ("per_page", String(Self.perPage))]
        if !query.isEmpty { parameters.append(("q", query)) }
        if let id = config.customerID { parameters.append(("customer_id", id)) }
        if let region = Locale.current.region?.identifier { parameters.append(("locale", region.lowercased())) }
        let text = parameters.map { "\($0.0)=\(SiteHTTP.encode($0.1))" }.joined(separator: "&")
        let data = try await load(try request("\(query.isEmpty ? "trending" : "search")?\(text)"))
        // A captive portal or proxy can answer 200 with an HTML page.
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw KlipyError(status: 200) }
        let reply = body["data"] as? [String: Any]
        let items = (reply?["data"] as? [Any] ?? []).compactMap(KlipyGif.init)
        // A page with nothing to show ends the list: with no new last tile, nothing would ask for the next.
        return KlipyPage(items: items, hasNext: reply?["has_next"] as? Bool == true && !items.isEmpty)
    }

    /// Tells KLIPY a GIF was sent, which tunes its ranking. Best effort.
    public func share(_ slug: String, query: String) async {
        var body = ["q": query.trimmingCharacters(in: .whitespacesAndNewlines)]
        body["customer_id"] = config.customerID
        guard var request = try? request("share/\(SiteHTTP.encode(slug))") else { return }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await load(request)
    }

    /// A GIF's bytes, from KLIPY's media hosts and nowhere else.
    public func media(_ url: String) async throws -> Data {
        guard let url = Self.mediaURL(url) else { throw KlipyError(status: 0) }
        return try await load(URLRequest(url: url))
    }

    /// Strict, because the same text goes into a message, where a browser reads it its own way.
    static func mediaURL(_ text: String) -> URL? {
        guard !text.contains("\\"), !text.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F }),
              let url = URL(string: text, encodingInvalidCharacters: false), url.scheme?.lowercased() == "https",
              url.user == nil, url.port == nil, mediaHosts.contains(url.host()?.lowercased() ?? "")
        else { return nil }
        return url
    }

    private func request(_ path: String) throws -> URLRequest {
        let text = "https://api.klipy.com/api/v1/\(SiteHTTP.encode(config.apiKey))/gifs/\(path)"
        guard let url = URL(string: text) else { throw KlipyError(status: 0) }
        return URLRequest(url: url)
    }

    private func load(_ request: URLRequest) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw KlipyError(status: 0)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw KlipyError(status: status) }
        return data
    }
}

/// A redirect stays with KLIPY.
private final class KlipyRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let host = request.url?.host()?.lowercased() ?? ""
        let isKlipy = host == "api.klipy.com" || KlipyClient.mediaHosts.contains(host)
        completionHandler(request.url?.scheme == "https" && isKlipy ? request : nil)
    }
}

extension RavenClient {
    /// The site's KLIPY key and my id there, and its switches. Throws when the page did not come.
    public func webBoot() async throws -> WebBoot? {
        WebBoot(page: try await http.webAppPage())
    }
}
