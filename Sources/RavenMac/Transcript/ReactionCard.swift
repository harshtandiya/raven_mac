import AppKit
import RavenKit
import SwiftUI

extension TranscriptModel {
    static let namedReactors = 10

    /// What VoiceOver reads for a chip: it cannot rest a pointer on one.
    func chipLabel(_ reaction: Reaction) -> String {
        "\(reaction.key), \(reaction.userIDs.count), \(reactorNames(reaction))"
    }

    /// "You, Alice and Bob": me first, and no more names than fit a small card.
    func reactorNames(_ reaction: Reaction) -> String {
        var ids = reaction.userIDs
        if let mine = ids.firstIndex(of: currentUserID) { ids.insert(ids.remove(at: mine), at: 0) }
        var names = ids.prefix(Self.namedReactors).map(reactorName)
        if ids.count > names.count { names.append("\(ids.count - names.count) more") }
        guard let last = names.popLast() else { return "" }
        return names.isEmpty ? last : names.joined(separator: ", ") + " and " + last
    }

    func reactorName(_ id: String) -> String {
        if id == currentUserID { return "You" }
        if let name = name(of: id), !name.isEmpty { return name }
        // A person the site did not list. Not the whole address.
        return id.split(separator: "@").first.map(String.init) ?? id
    }
}

/// Lies behind a chip: it says where the chip is, and the card hangs on it.
struct ChipAnchor: NSViewRepresentable {
    let messageID: String
    let reaction: Reaction
    let model: TranscriptModel

    func makeNSView(context: Context) -> ChipAnchorView { ChipAnchorView() }

    func updateNSView(_ view: ChipAnchorView, context: Context) {
        let isChanged = view.reaction != reaction || view.messageID != messageID
        view.messageID = messageID
        view.reaction = reaction
        view.model = model
        // Later: SwiftUI is in the middle of an update.
        if isChanged { DispatchQueue.main.async { [weak view] in view.map { $0.model?.card?.changed($0) } } }
    }
}

final class ChipAnchorView: NSView {
    var messageID = ""
    var reaction: Reaction?
    weak var model: TranscriptModel?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        guard window == nil else { return }
        DispatchQueue.main.async { [weak self] in
            if let self, self.window == nil { model?.card?.removed(self) }
        }
    }
}

/// Who reacted, in a small popover above the chip the pointer rests on. One for a transcript.
///
/// Not `.help`: its tooltip does not appear in the transcript.
final class ReactionCardPresenter {
    static let delay = Duration.milliseconds(300)
    /// Long enough to cross the gap to the next chip.
    private static let warmth = Duration.milliseconds(300)

    let popover = NSPopover()
    private unowned let model: TranscriptModel
    /// The chip the card is on, or waits for.
    private(set) weak var anchor: ChipAnchorView?
    /// A clicked chip stays quiet until the pointer has left it.
    private weak var clicked: ChipAnchorView?
    private var waiting: Task<Void, Never>?
    private var warmUntil = ContinuousClock.now
    private var clickMonitor: Any?
    private(set) var isShown = false
    /// Puts the card over the chip, or takes it away with nil. Tests replace this: theirs open no popover,
    /// which AppKit would move onto a screen even from a window that is off it.
    var present: (ReactionCard?, ChipAnchorView?) -> Void = { _, _ in }

    init(model: TranscriptModel) {
        self.model = model
        // It closes only when we say so, so a click goes to the chip and not to closing it.
        popover.behavior = .applicationDefined
        popover.animates = false
        present = { [unowned self] in popUp($0, over: $1) }
    }

    /// The chip under the pointer, or nil.
    func hover(_ chip: ChipAnchorView?) {
        if chip !== clicked { clicked = nil }
        guard let chip, chip !== clicked else {
            if isShown { warmUntil = .now + Self.warmth }
            return hide()
        }
        guard chip !== anchor else { return }
        waiting?.cancel()
        anchor = chip
        watchClicks()
        guard !isShown, ContinuousClock.now >= warmUntil else { return show() }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            if !Task.isCancelled { self?.show() }
        }
    }

    /// For a scroll, a click, another channel or a window left behind: the next card waits again.
    func close() {
        warmUntil = .now
        hide()
    }

    /// The reactions changed under an open card.
    func changed(_ chip: ChipAnchorView) {
        if chip === anchor, isShown { show() }
    }

    func removed(_ chip: ChipAnchorView) {
        if chip === anchor { close() }
    }

    private func show() {
        guard let anchor, anchor.window != nil, let reaction = anchor.reaction, !reaction.userIDs.isEmpty else { return close() }
        isShown = true
        present(ReactionCard(reaction: reaction, names: model.reactorNames(reaction), model: model), anchor)
    }

    private func popUp(_ card: ReactionCard?, over chip: ChipAnchorView?) {
        guard let card, let chip else { return popover.close() }
        // Clicks and the pointer go to what is under it.
        popover.show(card, over: chip.bounds, of: chip)?.ignoresMouseEvents = true
    }

    private func hide() {
        waiting?.cancel()
        waiting = nil
        anchor = nil
        if isShown {
            isShown = false
            present(nil, nil)
        }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    /// Sees a click and lets it through.
    private func watchClicks() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let chip = self?.anchor
            self?.close()
            self?.clicked = chip
            return event
        }
    }

    static func fadeDuration(reduceMotion: Bool) -> TimeInterval { reduceMotion ? 0 : 0.12 }
}

extension NSPopover {
    /// Shows the content above a part of a view, and returns the window it is in.
    @discardableResult func show(_ content: some View, over rect: NSRect, of view: NSView) -> NSWindow? {
        // Only over a window the user can see: a popover from any other would land on the screen by itself.
        guard let window = view.window, window.isVisible, NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) })
        else { return nil }
        let isNew = !isShown
        let content = NSHostingController(rootView: content)
        content.sizingOptions = .preferredContentSize
        contentViewController = content
        show(relativeTo: rect, of: view, preferredEdge: view.isFlipped ? .minY : .maxY)
        guard let shown = content.view.window else { return nil }
        if isNew { fadeIn(shown) }
        return shown
    }

    private func fadeIn(_ window: NSWindow) {
        let duration = ReactionCardPresenter.fadeDuration(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        guard duration > 0 else { return }
        window.alphaValue = 0
        NSAnimationContext.runAnimationGroup {
            $0.duration = duration
            window.animator().alphaValue = 1
        }
    }
}

/// The emoji large, and under it who reacted with it.
struct ReactionCard: View {
    static let maxWidth: CGFloat = 260
    private static let side: CGFloat = 14

    let reaction: Reaction
    let names: String
    let model: TranscriptModel

    var body: some View {
        VStack(spacing: 4) {
            if reaction.isCustom {
                CustomEmoji(path: reaction.value, name: reaction.key, model: model, size: 32)
            } else {
                Text(reaction.value).font(.system(size: 30))
            }
            CappedWidth(limit: Self.maxWidth - 2 * Self.side) {
                Text(names).font(.system(size: 13)).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, Self.side)
        .padding(.vertical, 10)
    }
}
