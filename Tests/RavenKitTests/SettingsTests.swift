import Foundation
import Testing
@testable import RavenKit

/// My own `Raven User`: what Settings reads and writes.
struct SettingsTests {
    private static let document = """
        {"name": "a@x.test", "full_name": "Alice", "user_image": "/files/a.png", "availability_status": "Do not disturb",
         "custom_status": "At lunch", "custom_status_expires_at": "2027-01-02 15:30:00", "contact_number": "123", "time_format": "24-hour", "hide_read_receipts": 1,
         "open_channel_automatically": 0, "open_direct_message_automatically": 0, "filter_recent_activity": 1,
         "filter_joined_channels": 1, "sort_channels_by": "Alphabetical Order"}
        """

    private func client(_ host: String, status: Int = 200, _ message: String = document) -> RavenClient {
        StubProtocol.answer(host) { _ in
            .init(status: status, body: status == 200 ? #"{"message": \#(message)}"# : #"{"exception": "frappe.ValidationError: No"}"#)
        }
        let credentials = Credentials(siteURL: URL(string: "https://\(host)")!, apiKey: "key", apiSecret: "s")
        return RavenClient(credentials: credentials, session: StubProtocol.session)
    }

    private func body(_ host: String, _ index: Int = 0) throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: Data(StubProtocol.seen(host)[index].body.utf8)) as? NSDictionary)
    }

    @Test func everyValueIsRead() async throws {
        let profile = try await client("read.settings.test").profile()
        #expect(profile == Profile(
            id: "a@x.test", fullName: "Alice", imagePath: "/files/a.png", availability: .doNotDisturb,
            status: "At lunch", statusExpiresAt: "2027-01-02 15:30:00", phone: "123", is24Hour: true, sendsReadReceipts: false, opensChannel: false,
            opensDirectMessage: false, onlyRecentChannels: true, onlyJoinedChannels: true, sortsByName: true))
    }

    @Test func aBareDocumentHasTheServersMeaningOfEmpty() async throws {
        let profile = try await client("bare.settings.test", #"{"name": "b@x.test", "availability_status": ""}"#).profile()
        // Raven's web app sorts by activity unless it says alphabetical.
        #expect(profile == Profile(id: "b@x.test", fullName: "b@x.test", sortsByName: false))
    }

    @Test func theLoginGetsUserAndProfileInOneRequest() async throws {
        let (user, profile, _) = try await client("open.settings.test").currentUserState()
        #expect(user.id == "a@x.test" && user.fullName == "Alice" && profile.is24Hour == true)
        #expect(StubProtocol.seen("open.settings.test").count == 1)
        await #expect(throws: RavenError.notAuthorized) {
            try await client("refused.settings.test", status: 403).currentUserState()
        }
        await #expect(throws: RavenError.ravenUnavailable) {
            try await client("noraven.settings.test", status: 417).currentUserState()
        }
    }

    @Test func theLoginGetsUserProfileAndPinsInOneRequest() async throws {
        let pinned = #"{"name": "a@x.test", "full_name": "Alice", "pinned_channels": [{"channel_id": "general"}]}"#
        let state = try await client("pins.settings.test", pinned).currentUserState()
        #expect(state.user.id == "a@x.test" && state.profile.id == "a@x.test" && state.pinnedIDs == ["general"])
        #expect(StubProtocol.seen("pins.settings.test").count == 1)
    }

    @Test func aRecapIsOfferedOnlyByAClearYes() async throws {
        let yes = client("yes.recap.test", #"{"available": true, "year": 2026, "qualifies": false}"#)
        #expect(try await yes.recapYear() == 2026)
        #expect(yes.recapURL.absoluteString == "https://yes.recap.test/raven/recap")
        let seen = StubProtocol.seen("yes.recap.test")
        #expect(seen.map(\.method) == ["POST"] && seen[0].url.hasSuffix("/api/method/raven.api.year_recap.get_year_recap"))
        for (index, answer) in [#"{"available": false}"#, #"{"available": true}"#, #"{"year": 2026}"#, #""yes""#, "null", "[]"]
            .enumerated()
        {
            #expect(try await client("no\(index).recap.test", answer).recapYear() == nil)
        }
        // An older Raven, without the method.
        await #expect(throws: RavenError.self) { try await client("old.recap.test", status: 417).recapYear() }
    }

    @Test func aChangeSendsOnlyItsFields() async throws {
        func sent<Value: Sendable>(_ field: ProfileField<Value>, _ value: Value, host: String) async throws -> NSDictionary {
            _ = try await client(host).update(field, to: value, of: "a@x.test")
            let body = try body(host)
            #expect(body["doctype"] as? String == "Raven User" && body["name"] as? String == "a@x.test")
            #expect(StubProtocol.seen(host)[0].url.hasSuffix("/api/method/frappe.client.set_value"))
            return try #require(body["fieldname"] as? NSDictionary)
        }
        #expect(try await sent(.fullName, "A B", host: "w1.settings.test") == ["full_name": "A B"])
        #expect(try await sent(.phone, "", host: "w2.settings.test") == ["contact_number": ""])
        #expect(try await sent(.status, .init("Out"), host: "w3.settings.test")
            == ["custom_status": "Out", "custom_status_expires_at": NSNull()])
        #expect(try await sent(.status, .init("Out", expiresAt: "2027-01-02 15:30:00"), host: "w13.settings.test")
            == ["custom_status": "Out", "custom_status_expires_at": "2027-01-02 15:30:00"])
        #expect(try await sent(.availability, .invisible, host: "w4.settings.test")
            == ["availability_status": "Invisible", "availability_expires_at": NSNull()])
        #expect(try await sent(.timeFormat, false, host: "w5.settings.test") == ["time_format": "12-hour"])
        #expect(try await sent(.timeFormat, true, host: "w6.settings.test") == ["time_format": "24-hour"])
        #expect(try await sent(.readReceipts, false, host: "w7.settings.test") == ["hide_read_receipts": 1])
        #expect(try await sent(.opensChannel, true, host: "w8.settings.test") == ["open_channel_automatically": 1])
        #expect(try await sent(.opensDirectMessage, false, host: "w9.settings.test") == ["open_direct_message_automatically": 0])
        #expect(try await sent(.onlyRecentChannels, true, host: "w10.settings.test") == ["filter_recent_activity": 1])
        #expect(try await sent(.onlyJoinedChannels, false, host: "w11.settings.test") == ["filter_joined_channels": 0])
        #expect(try await sent(.sortsByName, false, host: "w12.settings.test") == ["sort_channels_by": "Recent Activity"])
    }

    @Test func thePhotoIsAttachedAsAPublicFileAndReadBack() async throws {
        let profile = try await client("photo.settings.test").setPhoto(Data([1, 2, 3]), named: "avatar.jpg", of: "a@x.test")
        #expect(profile.imagePath == "/files/a.png")
        let body = try body("photo.settings.test")
        #expect(body["docfield"] as? String == "user_image" && body["is_private"] as? Int == 0)
        #expect(body["filedata"] as? String == "AQID" && body["decode_base64"] as? Int == 1)
        #expect(StubProtocol.seen("photo.settings.test").map { URL(string: $0.url)!.lastPathComponent }
            == ["frappe.client.attach_file", "raven.api.raven_users.get_current_raven_user"])
    }

    @Test func removingThePhotoAndLoggingOutOtherDevices() async throws {
        let client = client("other.settings.test")
        _ = try await client.removePhoto(of: "a@x.test")
        try await client.logOutOtherDevices()
        #expect(try body("other.settings.test")["fieldname"] as? NSDictionary == ["user_image": ""])
        let last = try #require(StubProtocol.seen("other.settings.test").last)
        #expect(last.method == "POST" && last.url.hasSuffix("/api/method/raven.api.account.log_out_other_devices"))
    }

    @Test func thePagesForTheBrowserAreOnTheSite() {
        let client = client("pages.settings.test")
        #expect(client.webAppURL.absoluteString == "https://pages.settings.test/raven")
        #expect(client.changePasswordURL.absoluteString == "https://pages.settings.test/update-password")
    }
}
