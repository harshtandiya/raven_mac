import AppKit

/// Where the system's emoji picker types to, for one reaction.
///
/// The picker writes into the first responder, so this view takes the focus for the pick and then gives it back.
/// It draws nothing and lies in the transcript's scroll view, at the button that was clicked. The hover toolbar
/// cannot do this: it hides, and moves to other rows, while the pointer travels to the picker.
final class ReactionPickerView: NSView, NSTextInputClient {
    /// Opens the picker at this view. Tests replace this: theirs must not put one on the screen.
    var present: () -> Void = {}
    /// Takes the emoji. Nil when no pick is waited for.
    private var pick: ((String) -> Void)?
    private weak var previous: NSResponder?
    private var clickMonitor: Any?

    override init(frame: NSRect) {
        super.init(frame: frame)
        focusRingType = .none
        present = { [weak self] in
            // Only for a window the user can see: the picker lands on the screen wherever its window is.
            guard let window = self?.window, window.isVisible, NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) })
            else { return }
            NSApp.orderFrontCharacterPalette(nil)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { pick != nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func open(_ pick: @escaping (String) -> Void) {
        guard let window else { return }
        // A second open keeps the place the first one came from.
        if window.firstResponder !== self { previous = window.firstResponder }
        self.pick = pick
        guard window.makeFirstResponder(self) else { return end() }
        watchClicks()
        // Later, so that the text input system has seen the new first responder.
        DispatchQueue.main.async { [weak self] in
            if self?.pick != nil { self?.present() }
        }
    }

    /// No pick is waited for any more. The focus stays where it is.
    func cancel() {
        pick = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    /// Cancels, and gives the focus back if this view still has it.
    private func end() {
        cancel()
        guard let window, window.firstResponder === self else { return }
        window.makeFirstResponder((previous as? NSView)?.window === window ? previous : nil)
    }

    /// A click in the transcript's window means the picker was left. Clicks in the picker come to its own window.
    private func watchClicks() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            if event.window === self?.window { self?.end() }
            return event
        }
    }

    override func resignFirstResponder() -> Bool {
        cancel()
        return true
    }

    override func viewDidMoveToWindow() {
        if window == nil { cancel() }
    }

    // MARK: Keys

    /// The picker takes its own keys, so a key that comes here is for where the focus was.
    override func keyDown(with event: NSEvent) {
        let window = window
        end()
        if window?.firstResponder !== self { window?.sendEvent(event) }
    }

    /// A shortcut such as ⌘V is for where the focus was too: hand it back before the menus look for a target.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self { end() }
        return false
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        let pick = pick
        end()
        if text.count == 1, text.first?.isEmoji == true { pick?(text) }
    }

    /// The picker opens beside this.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        window?.convertToScreen(convert(bounds, to: nil)) ?? .zero
    }

    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { false }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {}
    func unmarkText() {}
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { 0 }
    override func doCommand(by selector: Selector) {}
}
