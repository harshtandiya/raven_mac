import AppKit
import RavenKit
import SwiftUI

/// What the composer asks of the recorder. Checks put their own in place, so that none of them reaches the microphone.
enum VoiceControl {
    static var canRecord: (Session, String) -> Bool = { $0.canRecord(in: $1) }
    static var start: (Session, String) -> Void = { $0.recorder.start(in: $1) }
    static var stop: (Session) -> Void = { $0.recorder.stop() }
    static var cancel: (Session) -> Void = { $0.recorder.cancel() }
    static var send: (Session, String, Bool) -> Void = { $0.sendVoice(in: $1, silently: $2) }
}

/// "Discard the voice note?", asked by the composer of one conversation.
@Observable final class VoiceQuestion {
    struct Ask {
        let composerID: String
        let title: String
        let confirm: () -> Void
    }

    static let shared = VoiceQuestion()
    var ask: Ask?

    #if DEBUG
    /// A check reads the question and answers it: a dialog would land on a real screen.
    static var isHeldForChecks = false
    #endif
}

enum VoiceKey {
    case send, discard, space, back, forward
}

extension Session {
    /// A longer take is not thrown away without asking.
    static let voiceAskSeconds = 10.0

    func hasVoiceTake(in id: String) -> Bool { recorder.channelID == id && recorder.phase != .idle }

    /// The take stands where the text does. An edit comes first: the row is back after it.
    func showsVoiceRow(in id: String) -> Bool { edits[id] == nil && hasVoiceTake(in: id) }

    func isRecording(_ id: String) -> Bool { recorder.channelID == id && recorder.phase == .recording }

    func canSendVoice(in id: String) -> Bool {
        guard hasVoiceTake(in: id) else { return false }
        return switch recorder.phase {
        case .recording, .review: true
        default: false
        }
    }

    /// The name the player keeps the clip under.
    static func voiceNoteID(_ clip: VoiceClip) -> String { "voice-take:" + clip.url.path }

    func startVoice(in id: String) {
        guard VoiceControl.canRecord(self, id), edits[id] == nil, !hasVoiceTake(in: id) else { return }
        let begin = { [self] in
            VoiceControl.start(self, id)
            focusComposer(id)
        }
        guard recorder.phase != .idle, let other = recorder.channelID else { return begin() }
        VoiceQuestion.shared.ask = .init(composerID: id, title: "Discard the voice note\(voicePlace(other))?") { [self] in
            forgetVoiceClip()
            VoiceControl.cancel(self)
            begin()
        }
    }

    /// The trash and Esc.
    func discardVoice(in id: String) {
        guard hasVoiceTake(in: id) else { return }
        let discard = { [self] in
            guard hasVoiceTake(in: id) else { return }
            forgetVoiceClip()
            VoiceControl.cancel(self)
            focusComposer(id)
        }
        let seconds = if case .review(let clip) = recorder.phase { clip.note.duration } else { recorder.elapsed }
        guard seconds > Self.voiceAskSeconds else { return discard() }
        VoiceQuestion.shared.ask = .init(composerID: id, title: "Discard this voice note?", confirm: discard)
    }

    func sendTake(in id: String, silently: Bool = false) {
        guard canSendVoice(in: id) else { return }
        forgetVoiceClip()
        VoiceControl.send(self, id, silently)
        focusComposer(id)
    }

    func toggleVoiceClip(_ clip: VoiceClip) { VoicePlayer.shared.toggle(Self.voiceNoteID(clip), url: clip.url) }

    func voiceKey(_ key: VoiceKey, in id: String) {
        guard hasVoiceTake(in: id) else { return }
        switch (key, recorder.phase) {
        case (.send, _): sendTake(in: id)
        case (.discard, _): discardVoice(in: id)
        case (.space, .recording): VoiceControl.stop(self)
        case (.space, .review(let clip)): toggleVoiceClip(clip)
        case (.back, .review(let clip)), (.forward, .review(let clip)):
            VoicePlayer.shared.seek(Self.voiceNoteID(clip), by: key == .back ? -5 : 5, duration: clip.note.duration)
        default: break
        }
    }

    /// Stops it playing, before it is sent or thrown away.
    private func forgetVoiceClip() {
        if case .review(let clip) = recorder.phase { VoicePlayer.shared.forget(Self.voiceNoteID(clip)) }
    }

    /// " in #general", for a question about a take somewhere else.
    private func voicePlace(_ id: String) -> String {
        if let channel = channels[id] { return " in \(channel.isDirectMessage ? "" : "#")\(title(of: channel))" }
        guard let parent = parentID(ofThread: id).flatMap({ channels[$0] }) else { return "" }
        return " in a thread in \(parent.isDirectMessage ? "" : "#")\(title(of: parent))"
    }
}

/// The question, and what VoiceOver hears when a take starts and stops.
struct VoiceComposer: ViewModifier {
    let session: Session
    let channelID: String

    func body(content: Content) -> some View {
        let question = VoiceQuestion.shared
        content
            .confirmationDialog(
                question.ask?.title ?? "",
                isPresented: Binding {
                    #if DEBUG
                    if VoiceQuestion.isHeldForChecks { return false }
                    #endif
                    return question.ask?.composerID == channelID
                } set: {
                    if !$0, question.ask?.composerID == channelID { question.ask = nil }
                },
                presenting: question.ask
            ) { ask in
                Button("Discard", role: .destructive, action: ask.confirm)
                Button("Cancel", role: .cancel) { session.focusComposer(channelID) }
            }
            .onChange(of: session.recorder.phase) { old, new in
                // Once, not by each composer on screen.
                guard session.activeComposerID == channelID else { return }
                if new == .recording {
                    AccessibilityNotification.Announcement("Recording").post()
                } else if old == .recording {
                    AccessibilityNotification.Announcement("Recording stopped").post()
                }
            }
    }
}

/// Discard, and the take as far as it is. The composer puts its Send after it.
struct VoiceRow: View {
    let session: Session
    let channelID: String
    let onFocus: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    /// In a narrow pane Send gives up its word before the bars give up this much.
    private static let barsWidth: CGFloat = 60

    var body: some View {
        let recorder = session.recorder
        HStack(spacing: 8) {
            Button("Discard voice note", systemImage: "trash") { session.discardVoice(in: channelID) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(width: 24, height: 24)
                .help("Discard (Esc)")
            switch recorder.phase {
            case .idle:
                EmptyView()
            case .requesting:
                Text("Waiting for the microphone…").foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 0)
            case .recording:
                meter
                Button("Stop and listen", systemImage: "stop.fill") { VoiceControl.stop(session) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(width: 24, height: 24)
                    .help("Stop and listen")
            case .finishing:
                ProgressView().controlSize(.small).accessibilityLabel("Finishing the recording")
                Spacer(minLength: 0)
            case .review(let clip):
                review(clip)
            }
        }
        .frame(maxWidth: .infinity)
        .background(VoiceKeys(
            focus: session.composerFocus.id == channelID ? session.composerFocus.count : nil,
            onKey: { session.voiceKey($0, in: channelID) }, onFocus: onFocus))
        // A clip without its row cannot be stopped, so it does not play on.
        .onDisappear {
            if case .review(let clip) = recorder.phase { VoicePlayer.shared.forget(Session.voiceNoteID(clip)) }
        }
    }

    /// One thing to VoiceOver, not a hundred bars.
    private var meter: some View {
        HStack(spacing: 8) {
            Image(systemName: "circle.fill").font(.system(size: 9)).foregroundStyle(.red)
                .symbolEffect(.pulse, isActive: !reducesMotion)
            LiveBars(levels: session.recorder.levels).frame(minWidth: Self.barsWidth).frame(height: 24)
            time(session.recorder.elapsed)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recording")
        .accessibilityValue(VoiceCard.time(session.recorder.elapsed))
        .accessibilityAddTraits(.updatesFrequently)
    }

    @ViewBuilder private func review(_ clip: VoiceClip) -> some View {
        let player = VoicePlayer.shared
        let id = Session.voiceNoteID(clip)
        let state = player.note(id)
        let duration = clip.note.duration
        VoicePlayButton(phase: state.phase, canPlay: state.phase != .unplayable) { session.toggleVoiceClip(clip) }
            .disabled(state.phase == .unplayable)
        Waveform(bars: clip.note.waveform, progress: state.position / duration) { fraction in
            player.seek(id, to: fraction * duration, duration: duration)
        }
        .frame(minWidth: Self.barsWidth)
        .frame(height: 24)
        .accessibilityElement()
        .accessibilityLabel("Position in the voice note")
        .accessibilityValue("\(VoiceCard.time(state.position)) of \(VoiceCard.time(duration))")
        .accessibilityAdjustableAction { player.seek(id, by: $0 == .increment ? 5 : -5, duration: duration) }
        time(state.position > 0 || state.phase == .playing ? duration - state.position : duration)
    }

    private func time(_ seconds: Double) -> some View {
        Text(VoiceCard.time(seconds)).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
            .lineLimit(1).fixedSize()
    }
}

/// The last moments of the take, coming in from the right.
private struct LiveBars: View {
    let levels: [Double]

    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 5
            let shown = Array(levels.suffix(max(0, Int(size.width / step))))
            let path = Waveform.path(shown, in: size, from: size.width - CGFloat(shown.count) * step, step: step, width: 3)
            context.fill(path, with: .color(Theme.ownInk))
        }
        // Sound runs from left to right in every language.
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// The keyboard of the row. A view of AppKit: it takes the keys when the composer asks for the focus, as the input
/// does, and Esc stops here, so the thread pane stays open.
struct VoiceKeys: NSViewRepresentable {
    let focus: Int?
    let onKey: (VoiceKey) -> Void
    let onFocus: (Bool) -> Void

    func makeNSView(context: Context) -> VoiceKeysView { VoiceKeysView() }

    func updateNSView(_ view: VoiceKeysView, context: Context) {
        view.onKey = onKey
        view.onFocus = onFocus
        guard let focus, focus != view.focus else { return }
        view.focus = focus
        view.take()
    }
}

final class VoiceKeysView: NSView {
    var onKey: (VoiceKey) -> Void = { _ in }
    var onFocus: (Bool) -> Void = { _ in }
    var focus: Int?
    private var isWaiting = false

    override var acceptsFirstResponder: Bool { true }

    /// Later: it is not in a window yet when it is made.
    func take() {
        isWaiting = true
        Task { self.takeNow() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if isWaiting { take() }
    }

    private func takeNow() {
        guard isWaiting, let window else { return }
        isWaiting = false
        window.makeFirstResponder(self)
    }

    // Later: AppKit can say so in the middle of a view update.
    override func becomeFirstResponder() -> Bool {
        Task { self.onFocus(true) }
        return true
    }

    override func resignFirstResponder() -> Bool {
        Task { self.onFocus(false) }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let key: VoiceKey? = switch event.keyCode {
        case 36, 76: .send
        case 53: .discard
        case 49: .space
        case 123: .back
        case 124: .forward
        default: nil
        }
        guard let key, event.modifierFlags.isDisjoint(with: [.control, .option]) else { return super.keyDown(with: event) }
        // A held key does its thing once.
        if !event.isARepeat || key == .back || key == .forward { onKey(key) }
    }

    override func cancelOperation(_ sender: Any?) { onKey(.discard) }
}

/// Why there is no recording, as a quiet line over the composer.
struct VoiceProblemLine: View {
    let session: Session
    let channelID: String
    /// The clip whose "ten minutes" line was closed.
    @ViewState private var closedLimit: URL?

    var body: some View {
        let recorder = session.recorder
        if recorder.channelID == channelID {
            if let problem = recorder.problem {
                line(Self.text(problem), settings: problem == .blocked) { VoiceControl.cancel(session) }
            } else if recorder.hitLimit, case .review(let clip) = recorder.phase, closedLimit != clip.url {
                line("Voice notes can be up to 10 minutes long.") { closedLimit = clip.url }
            }
        }
    }

    static func text(_ problem: VoiceRecorder.Problem) -> String {
        switch problem {
        case .blocked: "Raven can't use the microphone."
        case .noMicrophone: "No microphone found."
        case .failed: "Couldn't record. Try again."
        }
    }

    static let microphoneSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!

    private func line(_ text: String, settings: Bool = false, close: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.slash").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if settings {
                Button("Open System Settings") { _ = AttachmentScreen.open(Self.microphoneSettings) }
                    .controlSize(.small)
            }
            Button("Dismiss", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.composerRadius, style: .continuous))
        .onAppear { AccessibilityNotification.Announcement(text).post() }
    }
}
