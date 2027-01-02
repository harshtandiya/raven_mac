import AppKit
import AVFoundation
import RavenKit

/// A finished recording, in a temporary file of ours until it is sent or thrown away.
struct VoiceClip: Equatable {
    let url: URL
    let note: VoiceNote
}

/// The microphone of one login. One take at a time, and it belongs to one conversation.
@Observable final class VoiceRecorder {
    enum Phase: Equatable {
        case idle
        /// macOS asks for the microphone.
        case requesting
        case recording
        /// Stopped, and the clip's waveform is being measured.
        case finishing
        case review(VoiceClip)
    }

    /// What the composer says in place of a recording.
    enum Problem: Equatable {
        /// The person said no, now or earlier. Only System Settings can change it.
        case blocked
        case noMicrophone
        case failed
    }

    static let maximumSeconds = 600.0
    /// Shorter is a click by mistake.
    static let minimumSeconds = 0.5

    private(set) var phase = Phase.idle
    /// The conversation of the take, or of the problem.
    private(set) var channelID: String?
    private(set) var problem: Problem?
    private(set) var elapsed = 0.0
    /// Loudness 0…1, one for every tenth of a second, the newest last. At most 256.
    private(set) var levels: [Double] = []
    /// It stopped by itself after ten minutes.
    private(set) var hitLimit = false

    /// Before a take: what else makes sound goes quiet.
    @ObservationIgnored var willStart: (() -> Void)?
    @ObservationIgnored private var microphone: (any Microphone)?
    /// The file of the take or clip. Ours to delete until it is handed over.
    @ObservationIgnored private var file: URL?
    /// Every new take, and every end of one, makes what is still on its way say nothing.
    @ObservationIgnored private var turn = 0
    /// Send was pressed before the clip was measured.
    @ObservationIgnored private var whenMeasured: ((VoiceClip) -> Void)?
    /// Logged out.
    @ObservationIgnored private var isShut = false

    static let folder = FileManager.default.temporaryDirectory.appending(path: "raven-voice")

    /// Starts a take. A take or clip elsewhere is thrown away: the composer asks before.
    func start(in channelID: String) {
        guard !isShut else { return }
        // A second press while this one starts or runs.
        if self.channelID == channelID, phase == .requesting || phase == .recording { return }
        cancel()
        Self.sweep
        self.channelID = channelID
        phase = .requesting
        willStart?()
        let turn = self.turn
        let microphone = Self.makeMicrophone()
        Task {
            let allowed = await microphone.allow()
            guard turn == self.turn else { return }
            guard allowed else { return fail(.blocked) }
            let url = Self.folder.appending(path: "\(UUID().uuidString)_\(Self.fileName(for: .now))")
            do {
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                file = url
                try microphone.start(writingTo: url) { [weak self] in
                    guard let self, turn == self.turn else { return }
                    stop()
                }
            } catch {
                microphone.stop()
                return fail(error is MissingMicrophone ? .noMicrophone : .failed)
            }
            self.microphone = microphone
            phase = .recording
            await meter(turn)
        }
    }

    /// Ten times a second, until the take ends.
    private func meter(_ turn: Int) async {
        while turn == self.turn, phase == .recording, let microphone {
            // The recorder gave up by itself.
            guard microphone.isRecording else { return stop() }
            elapsed = min(microphone.elapsed, Self.maximumSeconds)
            if microphone.elapsed >= Self.maximumSeconds {
                hitLimit = true
                return stop()
            }
            levels.append(microphone.level)
            if levels.count > 256 { levels.removeFirst(levels.count - 256) }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Ends the take for review. Too short: idle.
    func stop() {
        if phase == .requesting { return cancel() }
        guard phase == .recording, let microphone, let url = file else { return }
        let seconds = microphone.elapsed
        microphone.stop()
        self.microphone = nil
        guard seconds >= Self.minimumSeconds else { return cancel() }
        elapsed = min(seconds, Self.maximumSeconds)
        phase = .finishing
        let turn = self.turn
        Task {
            let note = try? await Self.measure(url)
            guard turn == self.turn else { return }
            guard let note else { return fail(.failed) }
            let clip = VoiceClip(url: url, note: note)
            phase = .review(clip)
            let send = whenMeasured
            whenMeasured = nil
            send?(clip)
        }
    }

    /// Ends the take if it runs, and gives the clip to `send` once there is one. The last caller wins, so two
    /// presses send once. `send` takes the clip with `handOver`, or leaves it under review.
    func finish(_ send: @escaping (VoiceClip) -> Void) {
        switch phase {
        case .review(let clip): send(clip)
        case .recording, .finishing:
            whenMeasured = send
            stop()
        case .idle, .requesting: break
        }
    }

    /// The clip's file is somebody else's now.
    func handOver() {
        file = nil
        cancel()
    }

    /// Throws the take or the clip away, and forgets the problem.
    func cancel() {
        turn += 1
        microphone?.stop()
        microphone = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        whenMeasured = nil
        phase = .idle
        channelID = nil
        problem = nil
        elapsed = 0
        levels = []
        hitLimit = false
    }

    /// Log out: nothing starts after this.
    func shut() {
        cancel()
        isShut = true
    }

    private func fail(_ problem: Problem) {
        let channelID = self.channelID
        cancel()
        self.channelID = channelID
        self.problem = problem
    }

    /// What a crash left behind, once for each run. The age spares a run beside this one.
    private static let sweep: Void = {
        let old = Date.now - 3600
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now < old {
            try? FileManager.default.removeItem(at: file)
        }
    }()

    static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "voice-note-\(formatter.string(from: date)).m4a"
    }

    /// The length and waveform of a recording, read a piece at a time.
    @concurrent nonisolated private static func measure(_ url: URL) async throws -> VoiceNote {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32_768)
        else { throw CocoaError(.fileReadCorruptFile) }
        var meter = WaveformMeter(frames: Int(file.length))
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { break }
            meter.add(UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)))
        }
        let seconds = Double(file.length) / file.processingFormat.sampleRate
        return VoiceNote(duration: min(seconds, 600), waveform: meter.bars.map(Double.init))
    }

    #if DEBUG
    static var microphoneForChecks: (() -> any Microphone)?
    func setForChecks(_ phase: Phase, in channelID: String?, problem: Problem? = nil, elapsed: Double = 0, levels: [Double] = [], hitLimit: Bool = false) { (self.phase, self.channelID, self.problem, self.elapsed, self.levels, self.hitLimit) = (phase, channelID, problem, elapsed, levels, hitLimit) }
    #endif

    private static func makeMicrophone() -> any Microphone {
        #if DEBUG
        if let microphoneForChecks { return microphoneForChecks() }
        #endif
        return SystemMicrophone()
    }
}

/// The one way to the microphone. Test runs put a fake in its place.
protocol Microphone: AnyObject {
    /// Asks macOS the first time, which shows its dialog.
    func allow() async -> Bool
    /// `interrupted` is called when the recording cannot go on.
    func start(writingTo url: URL, interrupted: @escaping @MainActor () -> Void) throws
    var isRecording: Bool { get }
    /// Seconds recorded.
    var elapsed: Double { get }
    /// Loudness now, 0…1.
    var level: Double { get }
    /// Lets go of the microphone and closes the file.
    func stop()
}

/// This Mac has no input device.
struct MissingMicrophone: Error {}

private final class SystemMicrophone: Microphone {
    private var recorder: AVAudioRecorder?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []

    func allow() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }

    func start(writingTo url: URL, interrupted: @escaping @MainActor () -> Void) throws {
        guard let device = AVCaptureDevice.default(for: .audio) else { throw MissingMicrophone() }
        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ])
        recorder.isMeteringEnabled = true
        guard recorder.record() else { throw CocoaError(.fileWriteUnknown) }
        self.recorder = recorder
        let id = device.uniqueID
        observe(.default, AVCaptureDevice.wasDisconnectedNotification) { gone in
            if gone == id { interrupted() }
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification) { _ in interrupted() }
    }

    /// `run` gets the id of the device the notification is about, if it is about one.
    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ run: @escaping @MainActor (String?) -> Void) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { note in
            let id = (note.object as? AVCaptureDevice)?.uniqueID
            MainActor.assumeIsolated { run(id) }
        }
        observers.append((center, observer))
    }

    var isRecording: Bool { recorder?.isRecording == true }
    var elapsed: Double { recorder?.currentTime ?? 0 }

    var level: Double {
        guard let recorder else { return 0 }
        recorder.updateMeters()
        return min(1, pow(10, Double(recorder.averagePower(forChannel: 0)) / 20))
    }

    func stop() {
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        recorder?.stop()
        recorder = nil
    }
}

extension Session {
    /// Whether the composer shows the microphone.
    func canRecord(in id: String) -> Bool { takesFiles(in: id) && windows[id]?.isLoaded == true }

    /// Sends the clip under review, or ends the take and sends it. The typed draft stays as it is.
    func sendVoice(in id: String, silently: Bool = false) {
        guard recorder.channelID == id else { return }
        recorder.finish { [weak self] clip in self?.send(clip, in: id, silently: silently) }
    }

    /// A batch of one file. Where it cannot go any more, the clip stays under review.
    private func send(_ clip: VoiceClip, in id: String, silently: Bool) {
        guard !isStopped, canRecord(in: id), !laterState.busyConversations.contains(id), let window = windows[id] else { return }
        let size = Int64((try? clip.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        if let limit = transfers.maxFileSize, size > limit {
            return show(notice: "The voice message is too large (max \(Self.formatFileSize(limit))).")
        }
        let fileID = UUID()
        // The part of the name after the id that keeps two takes apart.
        let name = String(clip.url.lastPathComponent.drop { $0 != "_" }.dropFirst())
        let file = StagedFile(
            id: fileID, url: clip.url, name: name, size: size, isImage: false, thumbnail: nil, orientedSize: nil,
            status: .uploading(progress: 0), isTemporaryFile: true, uploadID: nil, voice: clip.note)
        transfers.tempFiles[fileID] = clip.url
        recorder.handOver()
        var rest = drafts[id]
        sendBatch(draft: Draft(replyTo: rest?.replyTo, files: [file]), in: id, window: window, silently: silently)
        // The reply went with it. What is typed, staged and mentioned stays.
        rest?.replyTo = nil
        drafts[id] = rest.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A voice note that plays or loads stops where it is, so it is not recorded.
    func pauseVoiceNotes() {
        let player = VoicePlayer.shared
        for (id, note) in player.notes where note.phase == .playing || note.phase == .loading {
            // Neither of the two reads the file or the store.
            player.toggle(id, file: Attachment(path: "", name: "", id: id), store: attachments)
        }
    }
}
