import Foundation

/// My own `Raven User`: what Raven keeps about me, so that the web app shows the same.
public struct Profile: Sendable, Equatable {
    public enum Availability: String, Sendable, CaseIterable {
        case available = "Available", away = "Away", doNotDisturb = "Do not disturb", invisible = "Invisible"
    }

    /// The name of the document.
    public var id: String
    public var fullName: String
    public var imagePath: String?
    public var availability: Availability
    public var status: String
    /// When the status goes away: the site's time, without a zone. nil keeps it.
    public var statusExpiresAt: String?
    public var phone: String
    /// nil follows this Mac.
    public var is24Hour: Bool?
    public var sendsReadReceipts: Bool
    public var opensChannel: Bool
    public var opensDirectMessage: Bool
    public var onlyRecentChannels: Bool
    public var onlyJoinedChannels: Bool
    /// By name, or the latest message first.
    public var sortsByName: Bool

    public init(
        id: String, fullName: String, imagePath: String? = nil, availability: Availability = .available,
        status: String = "", statusExpiresAt: String? = nil, phone: String = "", is24Hour: Bool? = nil, sendsReadReceipts: Bool = true,
        opensChannel: Bool = true, opensDirectMessage: Bool = true, onlyRecentChannels: Bool = false,
        onlyJoinedChannels: Bool = false, sortsByName: Bool = true
    ) {
        self.id = id
        self.fullName = fullName
        self.imagePath = imagePath
        self.availability = availability
        self.status = status
        self.statusExpiresAt = statusExpiresAt
        self.phone = phone
        self.is24Hour = is24Hour
        self.sendsReadReceipts = sendsReadReceipts
        self.opensChannel = opensChannel
        self.opensDirectMessage = opensDirectMessage
        self.onlyRecentChannels = onlyRecentChannels
        self.onlyJoinedChannels = onlyJoinedChannels
        self.sortsByName = sortsByName
    }

    init?(_ row: WireObject) {
        guard let id = row.string("name") else { return nil }
        self.init(
            id: id, fullName: row.string("full_name") ?? id, imagePath: row.string("user_image"),
            availability: row.string("availability_status").flatMap(Availability.init) ?? .available,
            status: row.string("custom_status") ?? "", statusExpiresAt: row.string("custom_status_expires_at"),
            phone: row.string("contact_number") ?? "",
            is24Hour: row.string("time_format").map { $0 == "24-hour" },
            sendsReadReceipts: row.flag("hide_read_receipts") != true,
            opensChannel: row.flag("open_channel_automatically") ?? true,
            opensDirectMessage: row.flag("open_direct_message_automatically") ?? true,
            onlyRecentChannels: row.flag("filter_recent_activity") ?? false,
            onlyJoinedChannels: row.flag("filter_joined_channels") ?? false,
            // Anything else, and nothing, is "Recent Activity" to the web app.
            sortsByName: row.string("sort_channels_by") == "Alphabetical Order"
        )
    }
}

extension Profile {
    /// The status and its end, which are saved together.
    public struct Written: Sendable, Equatable {
        public var text: String
        public var expiresAt: String?

        public init(_ text: String, expiresAt: String? = nil) {
            self.text = text
            self.expiresAt = expiresAt
        }
    }

    public var written: Written {
        get { Written(status, expiresAt: statusExpiresAt) }
        set { (status, statusExpiresAt) = (newValue.text, newValue.expiresAt) }
    }
}

/// One value of `Profile`, and what to send to change it.
public struct ProfileField<Value: Sendable & Equatable>: Sendable {
    public let name: String
    public let path: any WritableKeyPath<Profile, Value> & Sendable
    let fields: @Sendable (Value) -> [String: any Sendable]
}

extension ProfileField where Value == String {
    public static var fullName: Self { .init(name: "full_name", path: \.fullName) { ["full_name": $0] } }
    public static var phone: Self { .init(name: "contact_number", path: \.phone) { ["contact_number": $0] } }
}

extension ProfileField where Value == Profile.Written {
    /// The end always goes along, so that one set elsewhere "for an hour" does not take a new status with it.
    public static var status: Self {
        .init(name: "custom_status", path: \.written) {
            ["custom_status": $0.text, "custom_status_expires_at": $0.expiresAt as (any Sendable)? ?? NSNull()]
        }
    }
}

extension ProfileField where Value == Profile.Availability {
    public static var availability: Self {
        .init(name: "availability_status", path: \.availability) {
            ["availability_status": $0.rawValue, "availability_expires_at": NSNull()]
        }
    }
}

extension ProfileField where Value == Bool? {
    public static var timeFormat: Self {
        .init(name: "time_format", path: \.is24Hour) { ["time_format": $0 == true ? "24-hour" : "12-hour"] }
    }
}

extension ProfileField where Value == Bool {
    /// Raven stores the opposite.
    public static var readReceipts: Self {
        .init(name: "hide_read_receipts", path: \.sendsReadReceipts) { ["hide_read_receipts": $0 ? 0 : 1] }
    }
    public static var opensChannel: Self { check("open_channel_automatically", \.opensChannel) }
    public static var opensDirectMessage: Self { check("open_direct_message_automatically", \.opensDirectMessage) }
    public static var onlyRecentChannels: Self { check("filter_recent_activity", \.onlyRecentChannels) }
    public static var onlyJoinedChannels: Self { check("filter_joined_channels", \.onlyJoinedChannels) }
    public static var sortsByName: Self {
        .init(name: "sort_channels_by", path: \.sortsByName) {
            ["sort_channels_by": $0 ? "Alphabetical Order" : "Recent Activity"]
        }
    }

    private static func check(_ name: String, _ path: any WritableKeyPath<Profile, Bool> & Sendable) -> Self {
        .init(name: name, path: path) { [name] in [name: $0 ? 1 : 0] }
    }
}

extension RavenClient {
    /// `currentUser`, `profile` and `pinned_channels` in one request: the login needs all three before it can draw.
    public func currentUserState() async throws -> (user: User, profile: Profile, pinnedIDs: Set<String>) {
        do {
            let row = try decoded(await http.get("raven.api.raven_users.get_current_raven_user")) { $0 }
            guard let user = User(row), let profile = Profile(row) else { throw RavenError.badResponse }
            return (user, profile, Self.pinnedIDs(in: row))
        } catch RavenError.server(403, _) {
            throw RavenError.notAuthorized
        } catch RavenError.server(let status, _) where status == 404 || status == 417 {
            // As in `currentUser`.
            throw RavenError.ravenUnavailable
        }
    }

    public func profile() async throws -> Profile {
        try decoded(await http.get("raven.api.raven_users.get_current_raven_user"), Profile.init)
    }

    /// Saves one value and returns the profile as the server has it after that.
    public func update<Value>(_ field: ProfileField<Value>, to value: Value, of id: String) async throws -> Profile {
        try await setValues(field.fields(value), of: id)
    }

    /// The photo is public, as the web app makes it: everybody's avatar list has to load it.
    public func setPhoto(_ data: Data, named name: String, of id: String) async throws -> Profile {
        try await http.post("frappe.client.attach_file", [
            "doctype": "Raven User", "docname": id, "docfield": "user_image", "filename": name,
            "filedata": data.base64EncodedString(), "decode_base64": 1, "is_private": 0,
        ])
        return try await profile()
    }

    public func removePhoto(of id: String) async throws -> Profile {
        try await setValues(["user_image": ""], of: id)
    }

    /// Ends Raven's app logins (OAuth tokens) and their push notifications, this app's own included
    /// when it logged in through the browser. API keys and browser sessions stay.
    public func logOutOtherDevices() async throws {
        try await http.post("raven.api.account.log_out_other_devices", [:])
    }

    /// The year the site has a recap of for me, or nil. It offers one around the turn of the year.
    public func recapYear() async throws -> Int? {
        let reply = WireObject(try await http.post("raven.api.year_recap.get_year_recap", [:]))
        guard reply?.flag("available") == true, let year = reply?.count("year"), year > 0 else { return nil }
        return year
    }

    public var recapURL: URL { page("raven/recap") }

    /// Raven on the web. Its settings are a dialog there, with no address of its own.
    public var webAppURL: URL { page("raven") }
    public var changePasswordURL: URL { page("update-password") }

    private func page(_ path: String) -> URL {
        credentials.siteURL.origin.flatMap { URL(string: "\($0)/\(path)") } ?? credentials.siteURL
    }

    private func setValues(_ values: [String: any Sendable], of id: String) async throws -> Profile {
        let reply = try await http.post(
            "frappe.client.set_value", ["doctype": "Raven User", "name": id, "fieldname": values])
        return try decoded(reply, Profile.init)
    }
}
