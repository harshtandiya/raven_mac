import RavenKit
import SwiftUI

/// A voice note: one height in every state, so a row never jumps.
struct VoiceCard: View {
    static let height: CGFloat = 48

    let message: Message
    let note: VoiceNote
    let source: CardSource

    private var player: VoicePlayer { .shared }

    var body: some View {
        let state = player.note(message.id)
        let canPlay = VoicePlayer.canPlay(message.safeFileName) && state.phase != .unplayable
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let shown = state.position > 0 || state.phase == .playing ? note.duration - state.position : note.duration
        HStack(spacing: 10) {
            VoicePlayButton(phase: state.phase, canPlay: canPlay, action: canPlay ? toggle : source.openInBrowser)
            Waveform(bars: note.waveform, progress: state.position / note.duration) { fraction in
                player.seek(message.id, to: fraction * note.duration, duration: note.duration)
            }
            .frame(height: 24)
            .accessibilityElement()
            .accessibilityLabel("Position in the voice message")
            .accessibilityValue("\(Self.time(state.position)) of \(Self.time(note.duration))")
            .accessibilityAdjustableAction { step($0 == .increment ? 5 : -5) }
            Text(Self.time(shown)).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                .lineLimit(1).fixedSize()
            Button { player.cycleSpeed() } label: {
                Text("\(player.speed.formatted())×").font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .frame(width: 34, height: 20)
                    .background(Theme.fill, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(PressStyle())
            .help("Playback speed")
            .accessibilityLabel("Playback speed, \(player.speed.formatted()) times")
        }
        .padding(.leading, 8).padding(.trailing, 10)
        .frame(height: Self.height)
        .frame(maxWidth: 420)
        .overlay { shape.strokeBorder(Theme.border).allowsHitTesting(false) }
        .focusable()
        .onKeyPress(.space) { toggle(); return .handled }
        .onKeyPress(.leftArrow) { step(-5); return .handled }
        .onKeyPress(.rightArrow) { step(5); return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Voice message, \(Self.time(note.duration))")
        .hasOwnClick()
    }

    private func toggle() {
        guard let store = source.files, let file = Attachment(message) else { return }
        player.toggle(message.id, file: file, store: store)
    }

    private func step(_ seconds: Double) { player.seek(message.id, by: seconds, duration: note.duration) }

    static func time(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Play and pause, also for a recording that is not sent yet.
struct VoicePlayButton: View {
    let phase: VoicePlayer.Phase
    var canPlay = true
    /// With `canPlay` false it is "Open in Browser".
    let action: () -> Void

    var body: some View {
        let (symbol, label): (String, String) =
            if !canPlay { ("safari", "This Mac can't play this format. Open in Browser") }
            else if case .failed(let reason) = phase { ("arrow.clockwise", "\(reason) Click to try again.") }
            else if phase == .playing { ("pause.fill", "Pause") }
            else { ("play.fill", "Play") }
        let isFailed = if case .failed = phase { true } else { false }
        Button(action: action) {
            ZStack {
                Circle().fill(phase == .playing ? Theme.button : Theme.fill)
                if phase == .loading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isFailed ? AnyShapeStyle(.red)
                            : AnyShapeStyle(phase == .playing ? Theme.buttonInk : Color.primary))
                }
            }
            .frame(width: 32, height: 32)
            .contentShape(.circle)
        }
        .buttonStyle(PressStyle())
        .help(label)
        .accessibilityLabel(phase == .loading ? "Loading, cancel" : label)
    }
}

/// Apple has no control for a waveform. A click or a drag seeks.
struct Waveform: View {
    let bars: [Double]
    let progress: Double
    let seek: (Double) -> Void

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let heights = bars.isEmpty ? [Double](repeating: 0, count: 48) : bars
                let step = size.width / CGFloat(heights.count)
                let path = Self.path(heights.map { $0 / 100 }, in: size, from: 0, step: step, width: max(1, min(3, step * 0.6)))
                context.fill(path, with: .color(.secondary.opacity(0.35)))
                context.clip(to: Path(CGRect(x: 0, y: 0, width: size.width * min(max(progress, 0), 1), height: size.height)))
                context.fill(path, with: .color(Theme.ownInk))
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard geometry.size.width > 0 else { return }
                seek(min(max(value.location.x / geometry.size.width, 0), 1))
            })
        }
        // Sound runs from left to right in every language.
        .environment(\.layoutDirection, .leftToRight)
    }

    /// The bars of every waveform, also the one that is being recorded. Heights are 0…1.
    static func path(_ heights: [Double], in size: CGSize, from start: CGFloat, step: CGFloat, width: CGFloat) -> Path {
        var path = Path()
        for (index, value) in heights.enumerated() {
            let height = max(3, size.height * min(max(value, 0), 1))
            path.addRoundedRect(
                in: CGRect(x: start + CGFloat(index) * step, y: (size.height - height) / 2, width: width, height: height),
                cornerSize: CGSize(width: width / 2, height: width / 2))
        }
        return path
    }
}
