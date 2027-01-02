#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// The composer's part of a voice note. The recorder is set by hand and `VoiceControl` only writes down what was asked,
/// so nothing reaches the microphone, and `SilentSound` plays.
extension SelfTest {
    enum VoiceSceneKind { case recording, requesting, review, played, blocked }

    static let sampleLevels: [Double] = (0..<256).map { (tick: Int) -> Double in Double(8 + (tick * 29 + tick * tick * 7) % 85) / 100 }

    static func sampleClip(duration: Double = 42) -> VoiceClip {
        VoiceClip(url: URL(filePath: "/tmp/raven-selftest-voice.m4a"), note: VoiceNote(duration: duration, waveform: sampleWaveform))
    }

    static func record(_ session: Session, in id: String, _ phase: VoiceRecorder.Phase = .recording, elapsed: Double = 83) {
        session.recorder.setForChecks(phase, in: id, elapsed: elapsed, levels: sampleLevels)
    }

    static func voiceComposerScene(_ kind: VoiceSceneKind) -> some View {
        VoiceControl.canRecord = { _, _ in true }
        let session = syntheticSession()
        session.seed([], in: "general")
        session.drafts["general"] = .init(text: "A draft that waits")
        let clip = sampleClip()
        switch kind {
        case .recording: record(session, in: "general", elapsed: 600)
        case .requesting: record(session, in: "general", .requesting, elapsed: 0)
        case .review: record(session, in: "general", .review(clip))
        case .played:
            record(session, in: "general", .review(clip))
            VoicePlayer.shared.setForChecks(.init(phase: .playing, position: 21), Session.voiceNoteID(clip))
        case .blocked: session.recorder.setForChecks(.idle, in: "general", problem: .blocked)
        }
        // The player is one for the whole app.
        if kind == .review { VoicePlayer.shared.setForChecks(nil, Session.voiceNoteID(clip)) }
        return ComposerView(session: session, channelID: "general")
    }

    static func checkVoiceComposer() async {
        let real = (VoiceControl.canRecord, VoiceControl.start, VoiceControl.stop, VoiceControl.cancel, VoiceControl.send)
        let realOpen = AttachmentScreen.open
        var log: [String] = []
        var sounds: [SilentSound] = []
        VoiceControl.canRecord = { _, _ in true }
        VoiceControl.start = { session, id in
            log.append("start \(id)")
            record(session, in: id, elapsed: 3)
        }
        VoiceControl.stop = { session in
            log.append("stop")
            record(session, in: session.recorder.channelID ?? "", .review(sampleClip()))
        }
        VoiceControl.cancel = { session in
            log.append("cancel")
            session.recorder.setForChecks(.idle, in: nil)
        }
        VoiceControl.send = { session, id, silently in
            log.append(silently ? "send silently \(id)" : "send \(id)")
            session.recorder.setForChecks(.idle, in: nil)
        }
        VoicePlayer.shared.makeSound = { _, events in
            let sound = SilentSound(events)
            sounds.append(sound)
            return sound
        }
        VoiceQuestion.isHeldForChecks = true
        var opened: [URL] = []
        AttachmentScreen.open = { opened.append($0); return true }
        let session = syntheticSession()
        defer {
            (VoiceControl.canRecord, VoiceControl.start, VoiceControl.stop, VoiceControl.cancel, VoiceControl.send) = real
            AttachmentScreen.open = realOpen
            VoicePlayer.shared.resetForChecks()
            VoiceQuestion.shared.ask = nil
            VoiceQuestion.isHeldForChecks = false
            session.stop()
        }
        session.seed([], in: "general")
        session.seed([], in: "design")
        // On screen, as its composer is: the input only takes the focus there.
        session.go(to: "general")
        session.drafts["general"] = .init(text: "Keep me")

        let host = NSHostingView(rootView: ComposerView(session: session, channelID: "general").frame(width: 560))
        let window = OffscreenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 300), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.layoutIfNeeded()
        defer { window.contentView = nil }
        func input() -> InputTextView? { host.input(for: "general") }
        func row() -> VoiceKeysView? { views(VoiceKeysView.self, in: host).first }
        func height() -> CGFloat {
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        func hasKeyboard(_ view: NSView?) -> Bool { view != nil && window.firstResponder === view }
        func key(_ code: CGKeyCode) {
            guard let view = row(),
                  let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: code)
            else { return check("voice: the row takes keys", false) }
            view.keyDown(with: event)
        }
        let (returnKey, space, escape): (CGKeyCode, CGKeyCode, CGKeyCode) = (36, 49, 53)

        await wait("voice: the composer is up") { input() != nil }
        let usual = height()

        session.startVoice(in: "general")
        await wait("voice: the row takes the input's place and the keyboard") { input() == nil && hasKeyboard(row()) }
        check("voice: the height does not jump", height() == usual)
        check("voice: the draft is kept", session.drafts["general"]?.text == "Keep me")
        check("voice: Send is on while recording", session.canSendVoice(in: "general"))

        key(space)
        check("voice: Space stops", log.last == "stop")
        await wait("voice: review keeps the keyboard") { hasKeyboard(row()) }
        check("voice: and the height", height() == usual)
        guard case .review(let clip) = session.recorder.phase else { return check("voice: there is a clip", false) }
        let id = Session.voiceNoteID(clip)
        key(space)
        await wait("voice: Space plays") { VoicePlayer.shared.note(id).phase == .playing }
        key(space)
        check("voice: and pauses", VoicePlayer.shared.note(id).phase == .paused && sounds.last?.log.last == "pause")
        key(space)

        key(returnKey)
        check("voice: Return sends once", log.filter { $0.hasPrefix("send") } == ["send general"])
        check("voice: it stops playing first", sounds.last?.log.last == "close")
        check("voice: the draft is still there", session.drafts["general"]?.text == "Keep me")
        await wait("voice: after send the input has the focus") { hasKeyboard(input()) }
        check("voice: and the height is as before", height() == usual)

        session.startVoice(in: "general")
        await wait("voice: recording again") { hasKeyboard(row()) }
        log = []
        key(escape)
        check("voice: Esc discards a short take without asking", log == ["cancel"] && VoiceQuestion.shared.ask == nil)
        await wait("voice: after discard the input has the focus") { hasKeyboard(input()) }

        session.startVoice(in: "general")
        record(session, in: "general", elapsed: 11)
        await wait("voice: a long take") { row() != nil }
        log = []
        key(escape)
        check("voice: a long take asks first", log.isEmpty && VoiceQuestion.shared.ask?.title == "Discard this voice note?")
        VoiceQuestion.shared.ask?.confirm()
        check("voice: and is gone after Discard", log == ["cancel"] && session.recorder.phase == .idle)
        VoiceQuestion.shared.ask = nil

        record(session, in: "general", .review(sampleClip(duration: 11)), elapsed: 0)
        log = []
        session.discardVoice(in: "general")
        check("voice: a long clip asks too", log.isEmpty && VoiceQuestion.shared.ask != nil)
        VoiceQuestion.shared.ask = nil

        log = []
        session.startVoice(in: "design")
        check("voice: a take elsewhere is named first",
              log.isEmpty && VoiceQuestion.shared.ask?.title == "Discard the voice note in #general?"
                  && VoiceQuestion.shared.ask?.composerID == "design")
        VoiceQuestion.shared.ask?.confirm()
        check("voice: then the new one starts", log == ["cancel", "start design"])
        VoiceQuestion.shared.ask = nil

        log = []
        session.sendTake(in: "design", silently: true)
        session.sendTake(in: "design", silently: true)
        check("voice: send without notification, once", log == ["send silently design"])

        session.recorder.setForChecks(.finishing, in: "general")
        log = []
        session.voiceKey(.send, in: "general")
        check("voice: nothing to send while it finishes", log.isEmpty && !session.canSendVoice(in: "general"))
        check("voice: no Send Later for a take", session.showsVoiceRow(in: "general"))

        session.recorder.setForChecks(.idle, in: "general", problem: .blocked)
        await wait("voice: a problem brings the input back") { input() != nil }
        check("voice: the problem is a line over it", height() > usual)
        check("voice: the draft came back", input()?.string == "Keep me")
        check("voice: nothing was opened by itself", opened.isEmpty)
    }
}
#endif
