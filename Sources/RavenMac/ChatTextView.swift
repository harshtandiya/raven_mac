import RavenKit
import SwiftUI

/// Plain text input that grows with its content. AppKit, because an `NSTextView` lets the input method
/// handle Return, arrows and Escape first while someone composes Hindi or Japanese.
struct ChatTextView: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    /// Not nil when this input should have the keyboard focus. A new value moves it here again.
    var focus: Int?
    var channelID = ""
    var onFocus: () -> Void = {}
    var onBlur: () -> Void = {}
    var onPasteFiles: ([URL]) -> Void = { _ in }
    var onPasteImage: (InputTextView.PastedImage) -> Void = { _ in }
    /// Whether a new or delayed input should still take the focus.
    var isActive: () -> Bool = { true }
    /// Gets commands such as `insertNewline:`. Returns true when it handled the command.
    let onCommand: (Selector) -> Bool

    private let fontSize: CGFloat = 14
    private let maxHeight: CGFloat = 180

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatTextView
        /// The draft as the view and the session last agreed on it.
        var draft: String
        init(_ parent: ChatTextView) {
            self.parent = parent
            draft = parent.text
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            draft = view.string
            parent.text = view.string
        }

        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            // Shift-Return adds a line, and Return does too when Settings says so. ⌘Return then sends.
            let addsLine = selector == #selector(NSResponder.insertNewline)
                && (LocalSettings.returnAddsLine || NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
            if addsLine {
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
        view.channelID = channelID
        view.onFocus = onFocus
        view.onBlur = onBlur
        view.onPasteFiles = onPasteFiles
        view.onPasteImage = onPasteImage
        view.wantsFocus = isActive
        view.isAskedFor = focus != nil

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
        let hasNewFocus = focus != nil && context.coordinator.parent.focus != focus
        context.coordinator.parent = self
        view.channelID = channelID
        view.onFocus = onFocus
        view.onBlur = onBlur
        view.onPasteFiles = onPasteFiles
        view.onPasteImage = onPasteImage
        view.wantsFocus = isActive
        view.isAskedFor = focus != nil
        view.placeholder = placeholder
        view.setAccessibilityLabel(placeholder)
        // Text being composed is in the view and not yet in the draft. Only a change from outside replaces it.
        if view.string != text, !view.hasMarkedText() || text != context.coordinator.draft {
            view.inputContext?.discardMarkedText()
            view.string = text
        }
        context.coordinator.draft = text
        // Later, because the view that gives up the focus may still be going away.
        if hasNewFocus { Task { if view.wantsFocus() { view.takeFocus() } } }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let view = nsView.documentView as? NSTextView,
              let width = proposal.width, width > 0, width.isFinite else { return nil }
        // Measured aside: SwiftUI also asks for widths it does not use, and the view's own text must not wrap at those.
        let storage = NSTextStorage(string: view.string, attributes: [.font: NSFont.systemFont(ofSize: fontSize)])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let lineHeight = layout.defaultLineHeight(for: .systemFont(ofSize: fontSize))
        return CGSize(width: width, height: min(max(layout.usedRect(for: container).height, lineHeight), maxHeight).rounded(.up))
    }
}

final class InputTextView: NSTextView {
    var placeholder = "" { didSet { if placeholder != oldValue { needsDisplay = true } } }

    override var string: String { didSet { needsDisplay = true } }

    var channelID = ""
    var onFocus: () -> Void = {}
    var onBlur: () -> Void = {}
    var onPasteFiles: ([URL]) -> Void = { _ in }
    var onPasteImage: (PastedImage) -> Void = { _ in }
    var pasteboardProvider: () -> NSPasteboard = { .general }
    var wantsFocus: () -> Bool = { false }
    /// The session asked for this input by name: a click, ⌘K, ⌥↑ and ⌥↓ do.
    var isAskedFor = false

    enum PastedImage {
        /// Raw PNG bytes from the pasteboard, written without decode/re-encode.
        case png(Data)
        case image(NSImage)
    }

    enum PasteAction {
        case files([URL])
        case text
        case image(PastedImage)
        case none

        var isAvailable: Bool {
            if case .none = self { false } else { true }
        }
    }

    static func pasteAction(for pasteboard: NSPasteboard) -> PasteAction {
        // Finder puts file URLs alongside text (file name) and TIFF (icon), so check file URLs first.
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            return .files(urls)
        }
        // Browsers put HTML/RTF/string alongside snapshot images, so prefer text over image.
        if let types = pasteboard.types,
           types.contains(.string) || types.contains(.rtf) || types.contains(.rtfd) || types.contains(.html) {
            return .text
        }
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            return .image(.png(png))
        }
        if let tiff = pasteboard.data(forType: .tiff), let image = NSImage(data: tiff) {
            return .image(.image(image))
        }
        if let images = pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage], let first = images.first {
            return .image(.image(first))
        }
        return .none
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSText.paste(_:)) || item.action == #selector(NSTextView.pasteAsPlainText(_:)) {
            return isEditable && Self.pasteAction(for: pasteboardProvider()).isAvailable
        }
        return super.validateUserInterfaceItem(item)
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        // Keep only text drags so file and image drops fall through to FileDropZone instead of typing file paths.
        let allowed: Set<NSPasteboard.PasteboardType> = [.string, .rtf, .rtfd, .html, .init("NSStringPboardType")]
        var kept = super.acceptableDragTypes.filter { allowed.contains($0) }
        if !kept.contains(.string) { kept.insert(.string, at: 0) }
        return kept
    }

    private static func hasFileURLs(in draggingInfo: any NSDraggingInfo) -> Bool {
        let pb = draggingInfo.draggingPasteboard
        let types = Set(pb.types ?? [])
        if types.contains(.fileURL) || types.contains(.init("NSFilenamesPboardType")) { return true }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL])?.isEmpty == false
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if Self.hasFileURLs(in: sender) { return [] }
        return super.draggingEntered(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if Self.hasFileURLs(in: sender) { return false }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if Self.hasFileURLs(in: sender) { return false }
        return super.performDragOperation(sender)
    }

    override func paste(_ sender: Any?) { paste(from: pasteboardProvider()) }

    func paste(from pasteboard: NSPasteboard) {
        switch Self.pasteAction(for: pasteboard) {
        case .files(let urls):
            onPasteFiles(urls)
        case .image(let image):
            onPasteImage(image)
        case .text:
            if pasteboard === NSPasteboard.general {
                super.pasteAsPlainText(nil)
            } else if let text = pasteboard.string(forType: .string) {
                insertText(text, replacementRange: selectedRange())
            } else if let rtf = pasteboard.data(forType: .rtf),
                      let attr = NSAttributedString(rtf: rtf, documentAttributes: nil) {
                insertText(attr.string, replacementRange: selectedRange())
            } else if let html = pasteboard.data(forType: .html),
                      let raw = String(data: html, encoding: .utf8) {
                insertText(MessageHTML.plainText(MessageHTML.parse(raw)), replacementRange: selectedRange())
            }
        case .none:
            break
        }
    }

    /// ⌘Return sends, whatever Return does.
    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.contains(.command), event.keyCode == 36 || event.keyCode == 76, !hasMarkedText(),
              let input = delegate as? ChatTextView.Coordinator else { return super.keyDown(with: event) }
        _ = input.parent.onCommand(#selector(NSResponder.insertNewline(_:)))
    }

    // Only the input in use: two of them can appear at once.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // AppKit does not resign a view that is taken away.
        if window == nil { onBlur() } else if wantsFocus() { takeFocus() }
    }

    override func resignFirstResponder() -> Bool {
        let isResigned = super.resignFirstResponder()
        if isResigned { onBlur() }
        return isResigned
    }

    override func becomeFirstResponder() -> Bool {
        let isFirst = super.becomeFirstResponder()
        if isFirst { onFocus() }
        return isFirst
    }

    func takeFocus() {
        // Someone who walks through a list, by keys or by VoiceOver, wants to stay there.
        if window?.firstResponder is NSTableView, !isAskedFor { return }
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

/// Typing while no text field has the focus goes to the composer that had it last. One per main window.
struct TypeAnywhere: NSViewRepresentable {
    let session: Session

    func makeNSView(context: Context) -> TypeAnywhereView { TypeAnywhereView(session: session) }

    func updateNSView(_ view: TypeAnywhereView, context: Context) { view.session = session }
}

final class TypeAnywhereView: NSView {
    var session: Session
    private var monitor: Any?

    init(session: Session) {
        self.session = session
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.redirect(event)
            return event
        }
    }

    /// Only moves the focus. The event then reaches the input, and its input method, as usual.
    func redirect(_ event: NSEvent) {
        guard let window, event.window === window, window.attachedSheet == nil,
              (window.firstResponder as? NSTextView)?.isEditable != true,
              // A list searches by typing, and a focused control has its own keys.
              !(window.firstResponder is NSControl),
              event.modifierFlags.isDisjoint(with: [.command, .control]),
              // A dead key, such as Option-E, has no characters yet.
              let first = (event.characters.flatMap { $0.isEmpty ? nil : $0 } ?? event.charactersIgnoringModifiers)?.unicodeScalars.first,
              // Not space, Return, Tab, Esc or Delete, and not the private range of arrows and function keys.
              !first.properties.isWhitespace, first.properties.generalCategory != .control,
              !(0xF700...0xF8FF).contains(first.value) else { return }
        var inputs: [InputTextView] = []
        func collect(_ view: NSView) {
            if let input = view as? InputTextView { inputs.append(input) }
            view.subviews.forEach(collect)
        }
        window.contentView.map(collect)
        if let input = inputs.first(where: { $0.channelID == session.activeComposerID }) { window.makeFirstResponder(input) }
    }
}
