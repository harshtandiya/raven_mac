#if DEBUG
import AppKit
import AVFoundation
@testable import RavenKit
import SwiftUI

/// Makes no sound: it only writes down what the player asked for.
final class SilentSound: VoiceSound {
    var log: [String] = []
    let events: VoiceEvents
    init(_ events: VoiceEvents) { self.events = events }
    func play(at speed: Double) { log.append("play \(speed)") }
    func pause() { log.append("pause") }
    func seek(to seconds: Double) { log.append("seek \(seconds)") }
    func close() { log.append("close") }
}

extension SelfTest {
    // MARK: Sample cards for scenes and checks

    static let sampleWaveform: [Double] = (0..<48).map { (bar: Int) -> Double in Double(18 + (bar * 37 + bar * bar * 11) % 83) }

    static func mediaMessage(_ id: String, _ payload: MessagePayload?, file: String? = nil, by author: String = "u1") -> Message {
        let kind: Message.Kind = switch payload {
        case .voice: .voice
        case .location: .location
        default: .contact
        }
        return Message(
            id: id, channelID: "general", authorID: author, kind: kind, createdAt: "2026-12-31 10:15:00.000000",
            filePath: file, payload: payload)
    }

    static func voiceMessage(_ id: String, duration: Double = 42, name: String = "note.m4a") -> Message {
        mediaMessage(id, .voice(VoiceNote(duration: duration, waveform: sampleWaveform)), file: "/private/files/\(id)-\(name)")
    }

    static func locationMessage(_ id: String, picture: String? = nil) -> Message {
        mediaMessage(id, .location(SharedLocation(latitude: 12.97561, longitude: 77.60659)), file: picture)
    }

    static func contactMessage(_ id: String, _ name: String, phones: Int, emails: Int) -> Message {
        let labels = ["Mobile", "Work", nil, "Home", "a very long label that somebody typed into their phone https://example.com"]
        let numbers: [SharedContact.Field] = (0..<phones).map {
            SharedContact.Field(value: "+91 98450 1234\($0)", label: labels[$0 % labels.count])
        }
        let addresses: [SharedContact.Field] = (0..<emails).map {
            SharedContact.Field(value: "person.number\($0)@a-rather-long-domain.example.com", label: labels[$0 % 2])
        }
        return mediaMessage(id, .contact(SharedContact(name: name, phones: numbers, emails: addresses)))
    }

    // MARK: Live server

    /// Alice sends the three kinds, Bob reads them back and gets the voice note to disk. Nothing is played.
    static func checkMediaLive(_ alice: Session, _ bob: Session, dm: String) async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "raven-selftest-media-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var sent: [String] = []
        var uploads: [String] = []
        func send(_ extra: [String: any Sendable]) async -> Message? {
            var body: [String: any Sendable] = ["channel_id": dm, "client_id": UUID().uuidString]
            body.merge(extra) { $1 }
            let reply = try? await alice.client.http.post("raven.api.raven_message.send_message_with_attachments", body)
            guard let id = WireObject.list(reply).first?.string("name") else { return nil }
            sent.append(id)
            return try? await bob.client.message(id, channelID: dm)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let audio = folder.appending(path: "selftest-voice.m4a")
            try writeSilence(to: audio)
            let picture = folder.appending(path: "selftest-map.png")
            try sampleMapPNG().write(to: picture)
            let voiceFile = try await alice.client.uploadFile(at: audio, fileName: audio.lastPathComponent)
            uploads.append(voiceFile.name)
            let mapFile = try await alice.client.uploadFile(at: picture, fileName: picture.lastPathComponent)
            uploads.append(mapFile.name)

            let place = await send([
                "location": ["latitude": 12.97561, "longitude": 77.60659],
                "files": [["file_url": mapFile.fileURL, "file_size": mapFile.fileSize] as [String: any Sendable]],
            ])
            check("media live: a location comes back with its point and picture",
                  place?.location == SharedLocation(latitude: 12.97561, longitude: 77.60659) && place?.sitePath != nil)
            let card = await send(["contact": [
                "name": "प्रिया selftest", "phones": [["value": "+91 98450 12345", "label": "Mobile"]],
                "emails": [["value": "priya@example.com"]],
            ] as [String: any Sendable]])
            check("media live: a contact comes back",
                  card?.contact?.name == "प्रिया selftest" && card?.contact?.phones.first?.label == "Mobile"
                      && card?.contact?.emails.map(\.value) == ["priya@example.com"])
            let voice = await send(["files": [[
                "file_url": voiceFile.fileURL, "file_size": voiceFile.fileSize,
                "voice": ["duration": 1.0, "waveform": [10, 60, 100]] as [String: any Sendable],
            ] as [String: any Sendable]]])
            check("media live: a voice note comes back", voice?.voice == VoiceNote(duration: 1, waveform: [10, 60, 100]))
            let page = (try? await bob.client.messages(in: dm).messages) ?? []
            check("media live: a page of the conversation has all three payloads",
                  sent.allSatisfy { id in page.first { $0.id == id }?.payload != nil })
            if let voice, let file = Attachment(voice) {
                let store = AttachmentStore(client: bob.client, root: folder.appending(path: "cache"))
                let url = try await store.url(for: file)
                let playable = try await AVURLAsset(url: url).load(.isPlayable)
                check("media live: the other side downloads it, and AVFoundation can play it", playable)
            } else {
                check("media live: the voice note has a file", false)
            }
        } catch {
            check("media live: \(error)", false)
        }
        await delete(sent, as: alice)
        for name in uploads { try? await alice.client.deleteFile(name: name) }
    }

    private static func writeSilence(to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
        ])
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100) else { return }
        // A new buffer is all zeros.
        buffer.frameLength = buffer.frameCapacity
        try file.write(from: buffer)
    }

    // MARK: Checks

    static func checkMedia() async {
        let real = (AttachmentScreen.open, AttachmentScreen.chooseDestination)
        var opened: [URL] = []
        AttachmentScreen.open = { opened.append($0); return true }
        AttachmentScreen.chooseDestination = { _, _ in nil }
        var sounds: [SilentSound] = []
        VoicePlayer.shared.makeSound = { _, events in
            let sound = SilentSound(events)
            sounds.append(sound)
            return sound
        }
        let speed = LocalSettings.store.object(forKey: "voiceSpeed")
        defer {
            (AttachmentScreen.open, AttachmentScreen.chooseDestination) = real
            VoicePlayer.shared.resetForChecks()
            LocalSettings.store.set(speed, forKey: "voiceSpeed")
        }
        await checkVoicePlayer { sounds }
        checkContactCard()
        checkCardMenus()
        check("media: nothing was opened by itself", opened.isEmpty)
        CardCommand.list(for: locationMessage("l"))[0].run()
        check("media: the menu opens Apple Maps",
              opened.map(\.absoluteString) == ["https://maps.apple.com/?ll=12.975610,77.606590&q=Location"])
        await checkCardHeights()
        await checkLocationMap()
    }

    /// Nothing here asks Apple: one answer in its place is a plain color, the other none.
    private static func checkLocationMap() async {
        let real = AppleMap.answerForChecks
        AppleMap.clear()
        defer {
            AppleMap.answerForChecks = real
            AppleMap.clear()
        }
        var asked: [Bool] = []
        var answers = true
        AppleMap.answerForChecks = { _, dark in
            asked.append(dark)
            return answers ? NSImage(size: LocationCard.size, flipped: false) { rect in
                NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).setFill()
                rect.fill()
                return true
            } : nil
        }
        let path = "/files/selftest-map-\(UUID().uuidString).png"
        let message = locationMessage("m1", picture: path)
        guard let place = message.location else { return check("media: a location message has a place", false) }
        _ = await ImageStore.image(path, maxPixels: 480) { _ in plainPNG() }

        /// Draws the card until its top left and the corner with the OSM line look as asked.
        func shows(_ name: String, _ appearance: NSAppearance.Name, _ body: (NSColor) -> Bool, corner: (NSColor) -> Bool) async {
            let window = offscreenWindow(
                LocationCard(message: message, location: place, source: CardSource(message, TranscriptModel())),
                width: LocationCard.size.width, height: LocationCard.size.height, appearance: appearance)
            defer { window.contentView = nil }
            var seen: (NSColor, NSColor)?
            await wait(until: {
                guard let view = window.contentView, let picture = bitmap(of: view) else { return false }
                let scale = CGFloat(picture.pixelsWide) / LocationCard.size.width
                func color(_ x: CGFloat, _ y: CGFloat) -> NSColor? {
                    picture.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)
                }
                guard let main = color(30, 30), let edge = color(237, 154) else { return false }
                seen = (main, edge)
                return body(main) && corner(edge)
            }, for: .seconds(5))
            check(name, seen.map { body($0.0) && corner($0.1) } == true)
        }
        let isApple = { (color: NSColor) in color.redComponent > 0.8 && color.greenComponent < 0.2 && color.blueComponent > 0.8 }
        let isServer = { (color: NSColor) in color.greenComponent > 0.8 && color.redComponent < 0.2 && color.blueComponent < 0.2 }
        let isLine = { (color: NSColor) in color.redComponent > 0.7 && color.greenComponent > 0.7 && color.blueComponent > 0.7 }

        await shows("media: a location shows Apple's map, and no OpenStreetMap line", .aqua, isApple, corner: isApple)
        check("media: asked once, for the light map", asked == [false])
        await shows("media: the map is kept", .aqua, isApple, corner: isApple)
        check("media: and Apple is not asked again", asked == [false])
        await shows("media: dark has its own map", .darkAqua, isApple, corner: isApple)
        check("media: asked for it", asked == [false, true])

        AppleMap.clear()
        (asked, answers) = ([], false)
        await shows("media: without Apple's map, the server's picture and its line", .aqua, isServer, corner: isLine)
        await shows("media: a later row is the same", .aqua, isServer, corner: isLine)
        check("media: and asked Apple again", asked == [false, false])

        asked = []
        let hostile: [(Double, Double)] = [
            (91, 0), (-91, 0), (0, 181), (0, -181), (.nan, 0), (0, .nan), (.infinity, 0), (0, -.infinity), (90, 0), (1e300, 1e300),
        ]
        for (latitude, longitude) in hostile {
            _ = await AppleMap.image(of: SharedLocation(latitude: latitude, longitude: longitude), dark: false)
        }
        check("media: a place that is not on the map is not asked for", asked.isEmpty)

        // Two rows of one place, and a request that outlives neither.
        var isHeld = true
        var wasCancelled = false
        AppleMap.answerForChecks = { _, dark in
            asked.append(dark)
            while isHeld, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            wasCancelled = Task.isCancelled
            return nil
        }
        let first = Task { await AppleMap.image(of: place, dark: false) }
        let second = Task { await AppleMap.image(of: place, dark: false) }
        await wait("media: two rows of a place ask once") { asked.count == 1 }
        first.cancel()
        // Lets the first one leave.
        await Task { await Task.yield() }.value
        check("media: one row gone, the request goes on", asked.count == 1 && !wasCancelled)
        second.cancel()
        await wait("media: both gone, it is cancelled") { wasCancelled }
        isHeld = false
        _ = await (first.value, second.value)
    }

    private static func plainPNG() -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 320, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for y in 0..<320 {
            for x in 0..<480 { rep.setColor(NSColor(deviceRed: 0, green: 1, blue: 0, alpha: 1), atX: x, y: y) }
        }
        return rep.representation(using: .png, properties: [:])!
    }

    private static func checkVoicePlayer(_ sounds: () -> [SilentSound]) async {
        let player = VoicePlayer.shared
        let session = syntheticSession()
        let folder = FileManager.default.temporaryDirectory.appending(path: "raven-selftest-media-\(UUID().uuidString)")
        let store = AttachmentStore(client: session.client, root: folder)
        defer {
            try? FileManager.default.removeItem(at: folder)
            session.stop()
        }
        let files = ["v1", "v2"].map { Attachment(voiceMessage($0))! }
        for file in files {
            let url = store.destination(file)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("x".utf8).write(to: url)
        }
        while player.speed != 1 { player.cycleSpeed() }

        player.toggle("v1", file: files[0], store: store)
        check("media: loading shows first", player.note("v1").phase == .loading)
        await wait("media: then it plays") { player.note("v1").phase == .playing }
        sounds().last?.events.time(10)
        player.toggle("v2", file: files[1], store: store)
        await wait("media: the second one plays") { player.note("v2").phase == .playing }
        check("media: and the first stopped, at its place",
              player.note("v1") == .init(phase: .paused, position: 10) && sounds()[0].log.last == "close")
        sounds()[0].events.time(30)
        check("media: a sound that was let go says nothing", player.note("v1").position == 10)

        player.seek("v2", by: 5, duration: 42)
        player.seek("v2", by: -100, duration: 42)
        player.seek("v2", to: 999, duration: 42)
        player.seek("v2", to: .nan, duration: 42)
        check("media: seeking stays inside the note",
              sounds()[1].log.suffix(3) == ["seek 5.0", "seek 0.0", "seek 42.0"] && player.note("v2").position == 42)
        var seen: [Double] = []
        for _ in 0..<3 {
            player.cycleSpeed()
            seen.append(player.speed)
        }
        check("media: speed goes 1.5, 2, 1, and reaches the sound",
              seen == [1.5, 2, 1] && sounds()[1].log.suffix(3) == ["play 1.5", "play 2.0", "play 1.0"])
        player.cycleSpeed()
        check("media: and is kept", LocalSettings.store.double(forKey: "voiceSpeed") == 1.5)

        player.toggle("v2", file: files[1], store: store)
        check("media: pause", player.note("v2").phase == .paused && sounds()[1].log.last == "pause")
        player.toggle("v1", file: files[0], store: store)
        await wait("media: the first goes on from its place") {
            player.note("v1").phase == .playing && sounds().last?.log == ["seek 10.0", "play 1.5"]
        }
        sounds().last?.events.end()
        check("media: at the end it is as new", player.note("v1") == .init())

        player.toggle("v1", file: files[0], store: store)
        await wait("media: plays again") { player.note("v1").phase == .playing }
        player.forget("v1")
        check("media: a deleted message stops", player.note("v1") == .init() && sounds().last?.log.last == "close")
        player.toggle("v2", file: files[1], store: store)
        await wait("media: plays") { player.note("v2").phase == .playing }
        let other = AttachmentStore(client: session.client, root: folder.appending(path: "other"))
        player.stop(other)
        check("media: another login's end leaves it", player.note("v2").phase == .playing)
        player.stop(store)
        check("media: log out stops it", player.note("v2") == .init() && sounds().last?.log.last == "close")

        let missing = Attachment(voiceMessage("v3"))!
        player.toggle("v3", file: missing, store: store)
        await wait("media: a download that fails says so") {
            if case .failed = player.note("v3").phase { true } else { false }
        }
        let count = sounds().count
        player.toggle("v4", file: Attachment(voiceMessage("v4", name: "note.weba"))!, store: store)
        check("media: WebM is not tried", player.note("v4").phase == .unplayable && sounds().count == count)
        player.toggle("v1", file: files[0], store: store)
        await wait("media: plays before a failure") { player.note("v1").phase == .playing }
        sounds().last?.events.fail()
        check("media: a file that cannot be opened offers the browser, and does not stay",
              player.note("v1").phase == .unplayable && store.cached(files[0]) == nil)
    }

    private static func checkContactCard() {
        let contact = SharedContact(
            name: "प्रिया शर्मा; \"P\", Jr.", phones: [.init(value: "+91 98450 12345", label: "Mobile")],
            emails: [.init(value: "priya@example.com", label: "Desk")])
        let text = (try? ContactCard.vCard(contact)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        check("media: the vCard has the name, the number and the address",
              text.hasPrefix("BEGIN:VCARD") && text.contains("प्रिया शर्मा") && text.contains("+91 98450 12345")
                  && text.contains("priya@example.com") && text.contains("CELL"))
        check("media: a name cannot end the card or start a field",
              text.components(separatedBy: "BEGIN:").count == 2 && text.contains("\\;") && text.contains("\\,"))
    }

    private static func checkCardMenus() {
        let message = contactMessage("c1", "Asha", phones: 2, emails: 1)
        func titles(_ hovered: Set<String>) -> [String] { CardCommand.list(for: message, hovered: hovered).map(\.title) }
        check("media: a contact's menu", titles([]) == ["Copy Name", "Save as Contact Card…"])
        check("media: over a number it copies that", titles([TranscriptModel.part("c1", "contact 1")]).first == "Copy Number")
        check("media: over an address too", titles([TranscriptModel.part("c1", "contact 2")]).first == "Copy Address")
        check("media: a location's menu",
              CardCommand.list(for: locationMessage("l")).map(\.title)
                  == ["Open in Apple Maps", "Open in Google Maps", "Copy Coordinates"])
        check("media: no link preview under these", message.previewLink() == nil && locationMessage("l").firstPreviewableLink() == nil)
        var foreign = locationMessage("l", picture: "https://elsewhere.example/map.png")
        check("media: a picture on another host is not asked for", foreign.sitePath == nil)
        foreign.filePath = "//elsewhere.example/map.png"
        check("media: nor one without a scheme", foreign.sitePath == nil)
    }

    /// The rows are as high before anything came as after.
    private static func checkCardHeights() async {
        let model = TranscriptModel()
        let controller = TranscriptController(model: model)
        defer { controller.stop() }
        func height(_ message: Message) -> CGFloat {
            let item = TranscriptItem(message: message, id: message.id)
            let row = TranscriptRow(id: "message \(message.id)", content: .message(item, date: .now, isFirst: true))
            return controller.measureForChecks(row, width: 520, fresh: true)
        }
        let voice = voiceMessage("h1")
        let idle = height(voice)
        var states: [CGFloat] = []
        for phase in [VoicePlayer.Phase.loading, .playing, .failed("Can't reach the site."), .unplayable] {
            VoicePlayer.shared.setForChecks(.init(phase: phase, position: 20), "h1")
            states.append(height(voice))
        }
        VoicePlayer.shared.setForChecks(nil, "h1")
        check("media: a voice row is one height in every state \(idle) \(states)", states.allSatisfy { $0 == idle })
        let bare = height(locationMessage("h2"))
        let path = "/files/selftest-map-\(UUID().uuidString).png"
        let unloaded = height(locationMessage("h2", picture: path))
        await Task { _ = await ImageStore.image(path, maxPixels: 480) { _ in sampleBannerPNG(width: 480, height: 320) } }.value
        check("media: a location row is as high with no picture, before it is there and after \(bare)",
              ImageStore.cached(path, maxPixels: 480) != nil && bare == unloaded && height(locationMessage("h2", picture: path)) == bare)
        let few = height(contactMessage("h3", "A", phones: 3, emails: 3))
        let many = height(contactMessage("h4", String(repeating: "Long name ", count: 20), phones: 100, emails: 100))
        check("media: six contact rows and hundreds are about as high (\(few), \(many))", abs(many - few) <= 2)
    }
}

extension SelfTest {
    static let sampleMapPath = "/files/selftest-map.png"

    /// Streets on a plain ground, in place of the server's picture.
    static func sampleMapPNG() -> Data {
        let image = NSImage(size: NSSize(width: 480, height: 320), flipped: false) { rect in
            NSColor(srgbRed: 0.93, green: 0.91, blue: 0.87, alpha: 1).setFill()
            rect.fill()
            NSColor(srgbRed: 0.75, green: 0.86, blue: 0.70, alpha: 1).setFill()
            NSBezierPath(rect: NSRect(x: 40, y: 190, width: 130, height: 100)).fill()
            NSColor.white.setStroke()
            for (from, to) in [((0, 60), (480, 110)), ((0, 180), (480, 150)), ((200, 0), (250, 320)), ((370, 0), (350, 320))] {
                let street = NSBezierPath()
                street.lineWidth = 14
                street.move(to: NSPoint(x: from.0, y: from.1))
                street.line(to: NSPoint(x: to.0, y: to.1))
                street.stroke()
            }
            return true
        }
        return image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) ?? Data()
    }

    static func mediaThreadHeads() -> AnyView {
        let session = syntheticSession()
        return AnyView(
            VStack(spacing: 0) {
                ForEach([voiceMessage("scene-head"), locationMessage("scene-head-place"),
                         contactMessage("scene-head-card", "प्रिया शर्मा", phones: 2, emails: 1)]) { message in
                    ThreadRoot(session: session, message: message)
                    Divider()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.card))
    }
}
#endif
