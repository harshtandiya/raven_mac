import SwiftUI

/// Plain text input that grows with its content. AppKit, because an `NSTextView` lets the input method
/// handle Return, arrows and Escape first while someone composes Hindi or Japanese.
struct ChatTextView: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    /// A change moves the keyboard focus here.
    var focus = 0
    /// Gets commands such as `insertNewline:`. Returns true when it handled the command.
    let onCommand: (Selector) -> Bool

    private let fontSize: CGFloat = 14
    private let maxHeight: CGFloat = 180

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatTextView
        init(_ parent: ChatTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
        }

        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            let isShiftReturn = selector == #selector(NSResponder.insertNewline)
                && NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            if isShiftReturn {
                view.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            return parent.onCommand(selector)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = InputTextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isContinuousSpellCheckingEnabled = true
        view.drawsBackground = false
        view.font = .systemFont(ofSize: fontSize)
        view.textColor = .labelColor
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.autoresizingMask = .width
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.string = text

        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? InputTextView else { return }
        let hasNewFocus = context.coordinator.parent.focus != focus
        context.coordinator.parent = self
        view.placeholder = placeholder
        view.setAccessibilityLabel(placeholder)
        if view.string != text {
            view.inputContext?.discardMarkedText()
            view.string = text
        }
        // Later, because the view that gives up the focus may still be going away.
        if hasNewFocus { Task { view.takeFocus() } }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let view = nsView.documentView as? NSTextView, let container = view.textContainer, let layout = view.layoutManager,
              let width = proposal.width, width > 0, width.isFinite else { return nil }
        container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let lineHeight = layout.defaultLineHeight(for: .systemFont(ofSize: fontSize))
        return CGSize(width: width, height: min(max(layout.usedRect(for: container).height, lineHeight), maxHeight).rounded(.up))
    }
}

private final class InputTextView: NSTextView {
    var placeholder = "" { didSet { if placeholder != oldValue { needsDisplay = true } } }

    override var string: String { didSet { needsDisplay = true } }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        takeFocus()
    }

    func takeFocus() {
        // Someone who walks through the sidebar with the arrow keys wants to stay there.
        if window?.firstResponder is NSTableView, let event = NSApp.currentEvent, event.type == .keyDown,
           event.specialKey == .upArrow || event.specialKey == .downArrow,
           !event.modifierFlags.contains(.option) { return }
        window?.makeFirstResponder(self)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // `string` includes half-composed text, so the placeholder never sits behind it.
        guard string.isEmpty else { return }
        placeholder.draw(at: textContainerOrigin, withAttributes: [.font: font!, .foregroundColor: NSColor.placeholderTextColor])
    }
}
