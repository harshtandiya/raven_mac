import AVFoundation
import Observation
import RavenKit

/// The one thing that makes a voice note audible. A check puts a silent one in its place.
protocol VoiceSound: AnyObject {
    /// Also changes the speed of one that plays.
    func play(at speed: Double)
    func pause()
    func seek(to seconds: Double)
    /// Stops for good.
    func close()
}

struct VoiceEvents {
    var time: (Double) -> Void
    var end: () -> Void
    var fail: () -> Void
}

/// One for the whole app, so only one voice note plays. It goes on when its row scrolls away.
@Observable
final class VoicePlayer {
    static let shared = VoicePlayer()
    static let speeds: [Double] = [1, 1.5, 2]
    private static let speedKey = "voiceSpeed"

    enum Phase: Equatable { case idle, loading, playing, paused, failed(String), unplayable }

    struct Note: Equatable {
        var phase = Phase.idle
        /// Seconds from the start.
        var position = 0.0
    }

    /// By message id. Only those that were touched.
    private(set) var notes: [String: Note] = [:]
    private(set) var speed: Double

    /// The note that loads, plays or is paused.
    @ObservationIgnored private var current: (id: String, store: AttachmentStore?)?
    @ObservationIgnored private var sound: (any VoiceSound)?
    /// A later start or stop makes an older download or sound say nothing.
    @ObservationIgnored private var generation = 0

    @ObservationIgnored var makeSound: (URL, VoiceEvents) -> any VoiceSound = { FileSound(url: $0, events: $1) }

    private init() {
        let stored = LocalSettings.store.double(forKey: Self.speedKey)
        speed = Self.speeds.contains(stored) ? stored : 1
    }

    /// AVFoundation opens m4a and Ogg Opus, and no WebM.
    static func canPlay(_ name: String) -> Bool { !["weba", "webm"].contains((name as NSString).pathExtension.lowercased()) }

    func note(_ id: String) -> Note { notes[id] ?? Note() }

    /// Play, pause, or load and play.
    func toggle(_ id: String, file: Attachment, store: AttachmentStore) {
        toggle(id, name: file.name, store: store) { try await store.url(for: file) }
    }

    /// A recording of ours that is not sent yet. It stays, whatever the player makes of it.
    func toggle(_ id: String, url: URL) {
        toggle(id, name: url.lastPathComponent, store: nil) { url }
    }

    private func toggle(_ id: String, name: String, store: AttachmentStore?, load: @escaping () async throws -> URL) {
        switch note(id).phase {
        case .playing:
            sound?.pause()
            notes[id]?.phase = .paused
        case .paused where current?.id == id && sound != nil:
            notes[id]?.phase = .playing
            sound?.play(at: speed)
        case .loading:
            release()
        default:
            start(id, name: name, store: store, load: load)
        }
    }

    func seek(_ id: String, to seconds: Double, duration: Double) {
        guard seconds.isFinite else { return }
        let position = min(max(seconds, 0), duration)
        notes[id, default: Note()].position = position
        if current?.id == id { sound?.seek(to: position) }
    }

    func seek(_ id: String, by seconds: Double, duration: Double) {
        seek(id, to: note(id).position + seconds, duration: duration)
    }

    func cycleSpeed() {
        speed = Self.speeds[((Self.speeds.firstIndex(of: speed) ?? 0) + 1) % Self.speeds.count]
        LocalSettings.store.set(speed, forKey: Self.speedKey)
        if let id = current?.id, notes[id]?.phase == .playing { sound?.play(at: speed) }
    }

    /// The message was deleted.
    func forget(_ id: String) {
        if current?.id == id { release() }
        notes[id] = nil
    }

    /// Log out: what came from this login stops.
    func stop(_ store: AttachmentStore) {
        guard current?.store === store else { return }
        release()
        notes = [:]
    }

    /// Lets go of the current note. Its place is kept.
    private func release() {
        generation += 1
        sound?.close()
        sound = nil
        if let id = current?.id, [.loading, .playing].contains(note(id).phase) {
            // Read first: a read inside the assignment to `notes` traps.
            let rested: Phase = note(id).position > 0 ? .paused : .idle
            notes[id]?.phase = rested
        }
        current = nil
    }

    private func start(_ id: String, name: String, store: AttachmentStore?, load: @escaping () async throws -> URL) {
        release()
        guard Self.canPlay(name) else { return notes[id, default: Note()].phase = .unplayable }
        current = (id, store)
        notes[id, default: Note()].phase = .loading
        let turn = generation
        Task {
            do {
                let url = try await load()
                guard turn == generation else { return }
                sound = makeSound(url, events(id, turn: turn, copy: store == nil ? nil : url))
                if note(id).position > 0 { sound?.seek(to: note(id).position) }
                notes[id]?.phase = .playing
                sound?.play(at: speed)
            } catch {
                guard turn == generation else { return }
                release()
                if !(error is CancellationError) { notes[id]?.phase = .failed(AttachmentStore.reason(error)) }
            }
        }
    }

    private func events(_ id: String, turn: Int, copy: URL?) -> VoiceEvents {
        VoiceEvents(
            time: { [weak self] seconds in
                guard let self, turn == generation, notes[id]?.phase == .playing, seconds.isFinite else { return }
                notes[id]?.position = seconds
            },
            end: { [weak self] in
                guard let self, turn == generation else { return }
                release()
                notes[id] = Note()
            },
            fail: { [weak self] in
                guard let self, turn == generation else { return }
                release()
                // It may be a damaged copy, so it does not stay. The card offers the browser.
                if let copy { try? FileManager.default.removeItem(at: copy) }
                notes[id]?.phase = .unplayable
            })
    }

    #if DEBUG
    func setForChecks(_ note: Note?, _ id: String) { notes[id] = note }
    func resetForChecks() {
        release()
        notes = [:]
        makeSound = { FileSound(url: $0, events: $1) }
    }
    #endif
}

/// A downloaded file through AVPlayer, which also plays Ogg Opus where AVAudioPlayer does not. Never a site's URL.
private final class FileSound: VoiceSound {
    private let player: AVPlayer
    private var timeObserver: Any?
    private var endObserver: (any NSObjectProtocol)?
    private var statusObserver: NSKeyValueObservation?

    init(url: URL, events: VoiceEvents) {
        let item = AVPlayerItem(url: url)
        // Keeps the pitch at 2×.
        item.audioTimePitchAlgorithm = .timeDomain
        player = AVPlayer(playerItem: item)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { time in
            MainActor.assumeIsolated { events.time(time.seconds) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { _ in MainActor.assumeIsolated { events.end() } }
        statusObserver = item.observe(\.status) { item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in events.fail() }
        }
    }

    func play(at speed: Double) {
        player.defaultRate = Float(speed)
        player.rate = Float(speed)
    }

    func pause() { player.pause() }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func close() {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        statusObserver = nil
        timeObserver = nil
        endObserver = nil
    }
}
