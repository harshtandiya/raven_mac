import Foundation
import Testing
@testable import RavenKit

struct MediaTests {
    private func message(_ type: String, _ json: Any) -> Message? {
        let row: [String: Any] = [
            "name": "m", "channel_id": "c", "creation": "2026-12-31 10:00:00", "owner": "a", "message_type": type, "json": json,
        ]
        return WireObject(row).flatMap { Message($0) }
    }

    @Test func voiceFromTextAndObject() {
        let note = message("Voice", #"{"duration": 12.5, "waveform": [0, 50, 200, -3, "x", true, 7]}"#)?.voice
        #expect(note == VoiceNote(duration: 12.5, waveform: [0, 50, 100, 0, 7]))
        #expect(message("Voice", ["duration": 3] as [String: Any])?.voice == VoiceNote(duration: 3))
        #expect(message("Voice", ["duration": 3, "waveform": Array(repeating: 1, count: 10_000)] as [String: Any])?.voice?.waveform.count == 64)
    }

    @Test(arguments: [
        "", "null", "[1]", "{", #""text""#, "{}", #"{"duration": 0}"#, #"{"duration": -1}"#, #"{"duration": "5"}"#,
        #"{"duration": true}"#, #"{"duration": NaN}"#, #"{"duration": 1e300}"#, #"{"duration": 1e999}"#,
    ])
    func unusableVoice(_ json: String) {
        #expect(message("Voice", json)?.payload == nil)
    }

    @Test(arguments: [
        #"{"latitude": 91, "longitude": 0}"#, #"{"latitude": 0, "longitude": -181}"#, #"{"latitude": "1", "longitude": 2}"#,
        #"{"latitude": NaN, "longitude": 0}"#, #"{"latitude": 1}"#, #"{"latitude": false, "longitude": 0}"#,
    ])
    func unusableLocation(_ json: String) {
        #expect(message("Location", json)?.payload == nil)
    }

    private func bars(_ samples: [Float], bars: Int = WaveformMeter.barCount, piece: Int = 7) -> [Int] {
        var meter = WaveformMeter(frames: samples.count, bars: bars)
        for start in stride(from: 0, to: samples.count, by: piece) {
            Array(samples[start..<min(start + piece, samples.count)]).withUnsafeBufferPointer { meter.add($0) }
        }
        return meter.bars
    }

    /// The same numbers as `waveformBars` of the web app.
    @Test func waveform() {
        // Loudness 0, 1, 0, 0.5 blends to 0.25, 0.5, 0.375, 0.375.
        #expect(bars([0, 0, -1, 1, 0, 0, 0.5, -0.5], bars: 4) == [50, 100, 75, 75])
        #expect(bars(Array(repeating: 0.2, count: 44_100)) == Array(repeating: 100, count: 48))
        #expect(bars(Array(repeating: 0, count: 1000)) == Array(repeating: 0, count: 48))
        #expect(bars([]) == Array(repeating: 0, count: 48))
        // Fewer samples than bars: neighbours share one.
        #expect(bars([1], bars: 3) == [100, 100, 100])
        #expect(bars([1, 0], bars: 4) == [100, 75, 25, 0])
        let ramp = (0..<1000).map { Float($0) / 1000 }
        #expect(bars(ramp, piece: 1) == bars(ramp, piece: 1000))
        #expect(bars(ramp).first! < 5 && bars(ramp).last == 100)
    }

    @Test func voiceInTheRequestBody() {
        let plain = AttachmentInput(fileURL: "/private/files/a.m4a", fileSize: 9)
        #expect(plain.body["voice"] == nil)
        let voice = AttachmentInput(
            fileURL: "/private/files/a.m4a", fileSize: 9, voice: VoiceNote(duration: 2.5, waveform: [0, 49.6, 100])
        ).body["voice"] as? [String: Any]
        #expect(voice?["duration"] as? Double == 2.5 && voice?["waveform"] as? [Int] == [0, 50, 100])
    }

    @Test func mapsLinks() throws {
        let place = try #require(message("Location", #"{"latitude": 0.00001, "longitude": -77.60659}"#)?.location)
        #expect(place.appleMapsURL?.absoluteString == "https://maps.apple.com/?ll=0.000010,-77.606590&q=Location")
        #expect(place.googleMapsURL?.absoluteString == "https://www.google.com/maps/search/?api=1&query=0.000010,-77.606590")
        #expect(place.coordinates == "0.00001, -77.60659")
    }

    @Test func contactIsCleanedAndCapped() throws {
        let json: [String: Any] = [
            "name": "  प्रिया\u{200D}\nशर्मा\u{202E}\u{0}" + String(repeating: "a", count: 5000),
            "phones": (0..<10_000).map { ["value": "\($0)", "label": "https://evil.example\r\n"] } + [["value": 5], ["label": "x"]],
            "emails": "no list",
        ]
        let card = try #require(message("Contact", json)?.contact)
        #expect(card.name.hasPrefix("प्रिया\u{200D} शर्मा a"))
        #expect(card.name.unicodeScalars.count <= 200)
        #expect(card.phones.count == 100 && card.emails.isEmpty)
        #expect(card.phones[0] == .init(value: "0", label: "https://evil.example"))
    }

    @Test(arguments: [
        #"{"name": "A"}"#, #"{"name": "", "phones": [{"value": "1"}]}"#, #"{"name": "\n", "phones": [{"value": "1"}]}"#,
        #"{"phones": [{"value": "1"}]}"#, #"{"name": 4, "phones": [{"value": "1"}]}"#, #"{"name": "A", "phones": [1, "2", {}]}"#,
    ])
    func unusableContact(_ json: String) {
        #expect(message("Contact", json)?.payload == nil)
    }

    @Test func otherKindsHaveNoPayload() {
        #expect(message("Text", #"{"duration": 5}"#)?.payload == nil)
    }

    @Test func numbersOnlyDial() {
        #expect(SharedContact.telURL("+91 (80) 123-45;6,7*#")?.absoluteString == "tel:+918012345;6,7*%23")
        #expect(SharedContact.telURL("12?body=x&cc=y")?.absoluteString == "tel:12")
        #expect(SharedContact.telURL("call me") == nil)
        #expect(SharedContact.telURL("***") == nil)
    }

    @Test func addressesCannotAddHeaders() {
        #expect(SharedContact.mailURL("a.b+c@example.com")?.absoluteString == "mailto:a.b+c@example.com")
        #expect(SharedContact.mailURL("a@x.com?bcc=b@y.com&body=hi\r\nCc: z")?.absoluteString
            == "mailto:a@x.com%3Fbcc%3Db@y.com%26body%3Dhi%0D%0ACc%3A%20z")
        #expect(SharedContact.mailURL("a@x.com,b@y.com")?.absoluteString == "mailto:a@x.com%2Cb@y.com")
        #expect(SharedContact.mailURL("") == nil)
    }
}
