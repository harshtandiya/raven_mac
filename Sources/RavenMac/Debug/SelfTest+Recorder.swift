#if DEBUG
import AVFoundation
@testable import RavenKit
import SwiftUI

/// Stands in for the microphone in every test run. What it "records" is a short real m4a that AVAudioFile makes.
final class FakeMicrophone: Microphone {
    var isAllowed = true
    /// The dialog stays open until `answer`.
    var holdsPermission = false
    var startError: (any Error)?
    /// The length of the file.
    var seconds = 1.0
    /// What `elapsed` says. Nil: the real time since the start.
    var claimed: Double?
    var level = 0.5
    private(set) var isRecording = false
    private(set) var url: URL?
    private(set) var asked = 0, starts = 0, stops = 0
    private var startedAt: ContinuousClock.Instant?
    private var pending: CheckedContinuation<Bool, Never>?
    private(set) var interrupted: (@MainActor () -> Void)?

    func allow() async -> Bool {
        asked += 1
        guard holdsPermission else { return isAllowed }
        return await withCheckedContinuation { pending = $0 }
    }

    var isAsking: Bool { pending != nil }

    func answer(_ allowed: Bool) {
        pending?.resume(returning: allowed)
        pending = nil
    }

    func start(writingTo url: URL, interrupted: @escaping @MainActor () -> Void) throws {
        if let startError { throw startError }
        starts += 1
        self.url = url
        self.interrupted = interrupted
        try Self.write(seconds: seconds, to: url)
        startedAt = .now
        isRecording = true
    }

    var elapsed: Double {
        if let claimed { return claimed }
        guard let startedAt else { return 0 }
        let passed = (ContinuousClock.now - startedAt).components
        return Double(passed.seconds) + Double(passed.attoseconds) / 1e18
    }

    func stop() {
        if isRecording { stops += 1 }
        isRecording = false
    }

    /// The recorder gives up by itself.
    func die() { isRecording = false }

    /// A tone that gets louder.
    private static func write(seconds: Double, to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
        ])
        let frames = AVAudioFrameCount(seconds * 44_100)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
              let samples = buffer.floatChannelData?[0]
        else { return }
        buffer.frameLength = frames
        for index in 0..<Int(frames) {
            samples[index] = Float(index) / Float(frames) * sin(Float(index) * 0.06)
        }
        try file.write(from: buffer)
    }
}

extension SelfTest {
    /// Puts `microphone` behind every recorder while `body` runs.
    private static func with(_ microphone: FakeMicrophone, _ body: () async -> Void) async {
        let before = VoiceRecorder.microphoneForChecks
        VoiceRecorder.microphoneForChecks = { microphone }
        await body()
        VoiceRecorder.microphoneForChecks = before
    }

    /// For what must not happen: time for it to.
    private static func settle() async { try? await Task.sleep(for: .milliseconds(300)) }

    private static func recorderSession() -> Session {
        let session = syntheticSession(client: FilesFakeSite.client())
        session.seed([message(1, by: "u1", "Hello")], in: "general")
        session.seed([], in: "design")
        session.select("general")
        return session
    }

    /// Starts a take and waits until it runs.
    private static func record(_ session: Session, in id: String = "general") async {
        session.recorder.start(in: id)
        await wait(until: { session.recorder.phase == .recording }, for: .seconds(10))
    }

    private static func clip(of session: Session) -> VoiceClip? {
        if case .review(let clip) = session.recorder.phase { clip } else { nil }
    }

    private static func exists(_ url: URL?) -> Bool {
        url.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false
    }

    static func checkRecorder() async {
        await checkTakes()
        await checkRefusals()
        await checkRaces()
        await checkVoiceSend()
        await checkVoiceSendRules()
    }

    private static func checkTakes() async {
        let session = recorderSession()
        let recorder = session.recorder
        let mic = FakeMicrophone()
        await with(mic) {
            check("recorder: can record where files go", session.canRecord(in: "general") && !session.canRecord(in: "nowhere"))
            recorder.start(in: "general")
            check("recorder: requesting at once", recorder.phase == .requesting && recorder.channelID == "general")
            recorder.start(in: "general")
            await wait("recorder: then recording") { recorder.phase == .recording }
            check("recorder: a second press starts nothing new", mic.asked == 1 && mic.starts == 1)
            await wait("recorder: levels and time come in") { recorder.levels.count >= 3 && recorder.elapsed > 0 }
            check("recorder: levels are the microphone's", recorder.levels.allSatisfy { $0 == 0.5 })
            session.select("design")
            check("recorder: another conversation does not end the take",
                  recorder.phase == .recording && recorder.channelID == "general")
            mic.claimed = 2
            recorder.stop()
            check("recorder: stop lets go of the microphone at once", recorder.phase == .finishing && !mic.isRecording)
            await wait("recorder: then review") { clip(of: session) != nil }
            let made = clip(of: session)
            check("recorder: the clip has its length and 48 bars, the loudest 100",
                  abs((made?.note.duration ?? 0) - 1) < 0.1 && made?.note.waveform.count == 48
                      && made?.note.waveform.max() == 100 && (made?.note.waveform.first ?? 100) < 20)
            check("recorder: named like the web's", made?.url.lastPathComponent
                .wholeMatch(of: /[0-9A-F-]+_voice-note-\d{8}-\d{6}\.m4a/) != nil && exists(made?.url))
            recorder.cancel()
            check("recorder: cancel deletes it", recorder.phase == .idle && recorder.channelID == nil && !exists(made?.url)
                  && recorder.levels.isEmpty && recorder.elapsed == 0)

            await record(session)
            mic.claimed = 0.3
            let short = mic.url
            recorder.stop()
            check("recorder: under half a second is thrown away", recorder.phase == .idle && !exists(short) && !mic.isRecording)

            mic.claimed = 1
            await record(session)
            mic.claimed = 600.2
            await wait("recorder: stops by itself at ten minutes") { clip(of: session) != nil }
            check("recorder: and says so", recorder.hitLimit && recorder.elapsed == 600 && !mic.isRecording)

            mic.claimed = 3
            await record(session)
            check("recorder: a new take forgets the limit", !recorder.hitLimit)
            mic.interrupted?()
            await wait("recorder: an interruption ends for review") { clip(of: session) != nil }
            await record(session)
            mic.die()
            await wait("recorder: a recorder that gave up ends for review") { clip(of: session) != nil }

            let old = clip(of: session)?.url
            await record(session, in: "design")
            check("recorder: a take elsewhere replaces the clip", recorder.channelID == "design" && !exists(old))
            let running = mic.url
            await record(session)
            check("recorder: and a running take", recorder.channelID == "general" && !exists(running) && mic.stops > 0)
            let last = mic.url
            session.stop()
            check("recorder: log out releases and deletes", recorder.phase == .idle && !mic.isRecording && !exists(last))
            recorder.start(in: "general")
            check("recorder: and nothing starts after it", recorder.phase == .idle)
        }
    }

    private static func checkRefusals() async {
        let session = recorderSession()
        let recorder = session.recorder
        let mic = FakeMicrophone()
        await with(mic) {
            for (label, problem) in [
                ("denied", VoiceRecorder.Problem.blocked), ("no device", .noMicrophone), ("other", .failed),
            ] {
                mic.isAllowed = problem != .blocked
                mic.startError = problem == .noMicrophone ? MissingMicrophone() : problem == .failed ? CocoaError(.fileWriteUnknown) : nil
                recorder.start(in: "general")
                await wait("recorder: \(label) says so") { recorder.problem == problem }
                check("recorder: \(label) leaves it idle, in its conversation",
                      recorder.phase == .idle && recorder.channelID == "general" && !mic.isRecording)
                recorder.cancel()
                check("recorder: cancel forgets \(label)", recorder.problem == nil && recorder.channelID == nil)
            }

            // A voice note that plays goes quiet.
            final class Silence: VoiceSound {
                var pauses = 0
                func play(at speed: Double) {}
                func pause() { pauses += 1 }
                func seek(to seconds: Double) {}
                func close() {}
            }
            let sound = Silence()
            let player = VoicePlayer.shared
            player.resetForChecks()
            player.makeSound = { _, _ in sound }
            let root = FileManager.default.temporaryDirectory.appending(path: "raven-selftest-recorder-\(UUID().uuidString)")
            let store = AttachmentStore(client: session.client, root: root)
            let file = Attachment(path: "/private/files/n.m4a", name: "n.m4a", id: "playing")
            let place = store.destination(file)
            try? FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("x".utf8).write(to: place)
            player.toggle(file.id, file: file, store: store)
            await wait("recorder: a note plays") { player.note(file.id).phase == .playing }
            (mic.isAllowed, mic.startError) = (true, nil)
            recorder.start(in: "general")
            check("recorder: starting pauses it", player.note(file.id).phase == .paused && sound.pauses == 1)
            recorder.cancel()
            player.resetForChecks()
            try? FileManager.default.removeItem(at: root)
        }
        session.stop()
    }

    private static func checkRaces() async {
        let session = recorderSession()
        let recorder = session.recorder
        let mic = FakeMicrophone()
        mic.holdsPermission = true
        mic.claimed = 1
        await with(mic) {
            for (label, end) in [("cancel", { recorder.cancel() }), ("stop", { recorder.stop() }), ("log out", { session.stop() })] {
                recorder.start(in: "general")
                await wait("recorder: the dialog is open (\(label))") { mic.isAsking }
                end()
                mic.answer(true)
                await settle()
                check("recorder: \(label) while macOS asks starts nothing", recorder.phase == .idle && mic.starts == 0)
            }
        }

        let other = recorderSession()
        let late = FakeMicrophone()
        late.claimed = 1
        await with(late) {
            await record(other)
            let url = late.url
            other.recorder.stop()
            other.recorder.cancel()
            await settle()
            check("recorder: a clip measured after cancel does not come back", other.recorder.phase == .idle && !exists(url))
            await record(other)
            FilesFakeSite.handle("upload_file") { _ in .init(status: 500, json: "{}") }
            other.sendVoice(in: "general")
            other.recorder.cancel()
            await settle()
            check("recorder: a send cancelled while measuring sends nothing",
                  other.outbox["general"]?.isEmpty != false && FilesFakeSite.calls(matching: "upload_file").isEmpty)
        }
        other.stop()
    }

    private static func rows(_ session: Session, _ id: String = "general") -> [TranscriptItem] {
        session.items(in: id).filter { $0.message.kind == .voice }
    }

    private nonisolated static let upload =
        #"{"message":{"name":"vf","file_url":"/private/files/v.m4a","file_name":"v.m4a","file_size":2}}"#

    private static func answer(_ batchID: String?) -> String {
        #"{"message":[{"name":"vm","channel_id":"general","owner":"u0","creation":"2026-12-31 12:00:01","message_type":"Voice","file":"/private/files/v.m4a","file_size":2,"message_batch_id":"\#(batchID ?? "")","json":{"duration":1,"waveform":[1,2]}}]}"#
    }

    private static func checkVoiceSend() async {
        let session = recorderSession()
        let recorder = session.recorder
        let mic = FakeMicrophone()
        mic.claimed = 1
        await with(mic) {
            FilesFakeSite.handle("upload_file") { _ in .init(status: 403, json: "{}") }
            let quoted = session.windows["general"]!.items[0].message
            let text = "half a thought @Bob Builder"
            let mention = Mention(kind: .user, id: "u1", label: "Bob Builder", range: (text as NSString).range(of: "@Bob Builder"))
            session.drafts["general"] = .init(text: text, replyTo: quoted, mentions: [mention])
            await record(session)
            session.sendVoice(in: "design")
            check("recorder: send for another conversation does nothing", recorder.phase == .recording)
            session.sendVoice(in: "general", silently: true)
            session.sendVoice(in: "general", silently: true)
            await wait("recorder: the clip is handed over") { !rows(session).isEmpty }
            check("recorder: idle at once, one row", recorder.phase == .idle && rows(session).count == 1)
            let local = rows(session).first
            check("recorder: a voice row from the start, with the reply",
                  local?.message.voice?.waveform.count == 48 && local?.message.hasVoiceCard == true
                      && local?.message.quote?.messageID == quoted.id && local?.message.html == "")
            check("recorder: the typed text and mention stay, the reply is gone",
                  session.drafts["general"] == .init(text: text, mentions: [mention]))
            let kept = session.transfers.tempFiles.values.first
            await wait("recorder: a failed upload shows on the row") {
                if case .failed = rows(session).first?.state { true } else { false }
            }
            check("recorder: the file stays for a retry", exists(kept))

            FilesFakeSite.handle("upload_file") { _ in .init(status: 200, json: upload) }
            FilesFakeSite.hold("send_message_with_attachments")
            session.retry(rows(session)[0])
            await wait("recorder: retry sends") { !FilesFakeSite.calls(matching: "send_message_with_attachments").isEmpty }
            let body = FilesFakeSite.calls(matching: "send_message_with_attachments")[0].body
            let sent = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
            let voice = (sent?["files"] as? [[String: Any]])?.first?["voice"] as? [String: Any]
            check("recorder: sent with duration, bars, reply and silently, and no text",
                  (voice?["waveform"] as? [Int])?.count == 48 && voice?["duration"] is Double && sent?["content"] as? String == ""
                      && sent?["linked_message"] as? String == quoted.id && sent?["send_silently"] as? Bool == true)
            FilesFakeSite.release("send_message_with_attachments", .init(status: 200, json: answer(sent?["client_id"] as? String)))
            await wait("recorder: confirmed") { session.outbox["general"]?.isEmpty != false }
            check("recorder: one row, with the same id, and the file is gone",
                  rows(session).map(\.id) == [local?.id].compactMap { $0 } && rows(session).first?.message.filePath == "/private/files/v.m4a"
                      && !exists(kept))
        }
        session.stop()
    }

    private static func checkVoiceSendRules() async {
        let session = recorderSession()
        let recorder = session.recorder
        let mic = FakeMicrophone()
        mic.claimed = 1
        await with(mic) {
            FilesFakeSite.handle("upload_file") { _ in .init(status: 500, json: "{}") }
            // From review, then discard.
            await record(session)
            recorder.stop()
            await wait("recorder: under review") { clip(of: session) != nil }
            let url = clip(of: session)?.url
            session.edits["general"] = .init(
                messageID: "m1", channelID: "general", hasOtherContent: false, originalDraft: .init(), originalText: "",
                originalMentions: [], message: message(1))
            session.sendVoice(in: "general")
            check("recorder: not while a message is edited, and the clip is kept",
                  !session.canRecord(in: "general") && clip(of: session) != nil && exists(url) && rows(session).isEmpty)
            session.edits["general"] = nil
            session.transfers.maxFileSize = 10
            session.sendVoice(in: "general")
            check("recorder: too large for the site keeps the clip", clip(of: session) != nil && session.notice != nil)
            session.transfers.maxFileSize = nil
            session.sendVoice(in: "general")
            session.sendVoice(in: "general")
            check("recorder: review sends once", recorder.phase == .idle && rows(session).count == 1 && session.drafts["general"] == nil)
            check("recorder: recording can go on meanwhile", session.canRecord(in: "general"))
            session.discard(rows(session)[0])
            check("recorder: discard deletes the file", rows(session).isEmpty && !exists(url))

            // A thread that is only here so far is made by the send, as for a file.
            FilesFakeSite.handle("upload_file") { _ in .init(status: 200, json: upload) }
            let root = session.windows["general"]!.items[0].message
            FilesFakeSite.handle("create_thread") { _ in .init(status: 200, json: #"{"message":{"thread_id":"m1"}}"#) }
            session.replyInThread(on: root)
            check("recorder: can record in a thread still to be made", session.canRecord(in: root.id))
            await record(session, in: root.id)
            session.sendVoice(in: root.id)
            await wait("recorder: the thread is made, then the voice note sent") {
                !FilesFakeSite.calls(matching: "send_message_with_attachments").isEmpty
            }
            let writes = FilesFakeSite.calls(matching: "/api/").map(\.path).filter {
                $0.contains("create_thread") || $0.contains("send_message_with_attachments")
            }
            check("recorder: in that order", writes.first?.contains("create_thread") == true && writes.count == 2)
            FilesFakeSite.handle("upload_file") { _ in .init(status: 500, json: "{}") }

            // Pressed while the clip is still being measured.
            await record(session)
            recorder.stop()
            session.sendVoice(in: "general")
            await wait("recorder: send during finishing goes out") { rows(session).count == 1 }
            let waiting = session.transfers.tempFiles.values.first
            session.stop()
            check("recorder: log out deletes a clip on its way", !exists(waiting))
        }
    }

    // MARK: Live server

    /// Alice records with the fake microphone, the first upload fails, Bob gets one voice note.
    static func checkRecorderLive(_ aliceLogin: Credentials, _ bob: Session, dm: String) async {
        // Her own session: an earlier group logs the shared one out, and a recorder does not start after that.
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()) else {
            return check("recorder live: Alice's session opens", false)
        }
        defer { alice.stop() }
        let mic = FakeMicrophone()
        mic.claimed = 2
        mic.seconds = 2
        await with(mic) {
            alice.select(dm)
            await wait("recorder live: the DM loads") { alice.windows[dm]?.isLoaded == true }
            let before = Set(rows(alice, dm).map(\.message.id))
            await record(alice, in: dm)
            alice.recorder.stop()
            await wait("recorder live: under review") { clip(of: alice) != nil }
            guard let made = clip(of: alice)?.url else { return }
            alice.sendVoice(in: dm)
            // A file that is not there makes the first upload fail. It starts on a later turn than the send.
            let aside = made.appendingPathExtension("aside")
            try? FileManager.default.moveItem(at: made, to: aside)
            @MainActor func mine() -> [TranscriptItem] { rows(alice, dm).filter { !before.contains($0.message.id) } }
            await wait("recorder live: the upload fails") {
                if case .failed = mine().first?.state { true } else { false }
            }
            try? FileManager.default.moveItem(at: aside, to: made)
            if let item = mine().first { alice.retry(item) }
            await wait("recorder live: retry goes through") { mine().first?.state == .sent }
            check("recorder live: once, and the file is gone", mine().count == 1 && !exists(made))
            let sentID = mine().first?.message.id ?? ""
            await settle()
            let page = (try? await bob.client.messages(in: dm).messages) ?? []
            let got = page.filter { $0.kind == .voice && !before.contains($0.id) }
            check("recorder live: Bob gets one voice message with duration and 48 bars",
                  got.count == 1 && abs((got.first?.voice?.duration ?? 0) - 2) < 0.2 && got.first?.voice?.waveform.count == 48)
            await delete([sentID].filter { !$0.isEmpty }, as: alice)
        }
    }
}
#endif
