import RavenKit
import SwiftUI

/// Plain text input that grows with its content. AppKit, because an `NSTextView` lets the input method
/// handle Return, arrows and Escape first while someone composes Hindi or Japanese.
struct ChatTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var mentions: [Mention]
    let placeholder: String
    /// Not nil when this input should have the keyboard focus. A new value moves it here again.
    var focus: Int?
    /// Increment to insert `@` (or ` @` after a word character) and open the mention list.
    var insertAt = 0
    /// Changes whenever an edit opens, closes, or is replaced so the undo stack clears even on identical text.
    var editResetToken = 0
    var channelID = ""
    var currentUserID = ""
    var mentionIndex: MentionIndex?
    var workspaceName: (String?) -> String? = { $0 }
    var popup: MentionPopupPresenter?
    /// Says what the caret is in, for the format bar. Nil while the bar is hidden.
    var onFormats: ((Set<FormatCommand>) -> Void)?
    var onFocus: () -> Void = {}
    var onBlur: () -> Void = {}
    var onPasteFiles: ([URL]) -> Void = { _ in }
    var onPasteImage: (InputTextView.PastedImage) -> Void = { _ in }
    /// Whether a new or delayed input should still take the focus.
    var isActive: () -> Bool = { true }
    /// Gets commands such as `insertNewline:`. Returns true when it handled the command.
    let onCommand: (Selector) -> Bool

    init(
        text: Binding<String>,
        mentions: Binding<[Mention]> = .constant([]),
        placeholder: String,
        focus: Int? = nil,
        insertAt: Int = 0,
        editResetToken: Int = 0,
        channelID: String = "",
        currentUserID: String = "",
        mentionIndex: MentionIndex? = nil,
        workspaceName: @escaping (String?) -> String? = { $0 },
        popup: MentionPopupPresenter? = nil,
        onFormats: ((Set<FormatCommand>) -> Void)? = nil,
        onFocus: @escaping () -> Void = {},
        onBlur: @escaping () -> Void = {},
        onPasteFiles: @escaping ([URL]) -> Void = { _ in },
        onPasteImage: @escaping (InputTextView.PastedImage) -> Void = { _ in },
        isActive: @escaping () -> Bool = { true },
        onCommand: @escaping (Selector) -> Bool
    ) {
        _text = text
        _mentions = mentions
        self.placeholder = placeholder
        self.focus = focus
        self.insertAt = insertAt
        self.editResetToken = editResetToken
        self.channelID = channelID
        self.currentUserID = currentUserID
        self.mentionIndex = mentionIndex
        self.workspaceName = workspaceName
        self.popup = popup
        self.onFormats = onFormats
        self.onFocus = onFocus
        self.onBlur = onBlur
        self.onPasteFiles = onPasteFiles
        self.onPasteImage = onPasteImage
        self.isActive = isActive
        self.onCommand = onCommand
    }

    static let fontSize: CGFloat = 14
    static var plainAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.labelColor]
    }
    private let maxHeight: CGFloat = 180

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatTextView
        /// The draft as the view and the session last agreed on it.
        var draft: String
        var mentions: [Mention]
        var lastInsertAt = 0
        var lastEditResetToken = 0
        /// Trigger range dismissed with Esc, so the list stays closed until the token or caret changes.
        var dismissedRange: NSRange?
        /// A change of our own is going in, which has moved the mentions already.
        var isApplying = false
        weak var textView: InputTextView?

        init(_ parent: ChatTextView) {
            self.parent = parent
            draft = parent.text
            mentions = parent.mentions
            lastInsertAt = parent.insertAt
            lastEditResetToken = parent.editResetToken
        }

        func textView(_ view: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            guard let replacementString else { return true }
            guard !isApplying else { return true }
            let undo = view.undoManager
            if undo?.isUndoing != true, undo?.isRedoing != true {
                let previous = mentions
                let updated = Mention.adjusting(
                    previous, editRange: affectedCharRange, replacementLength: (replacementString as NSString).length)
                // Only touch undoManager / draft mentions when mentions actually change (including shifts).
                if updated != previous {
                    registerUndo(on: view, restoring: previous)
                    mentions = updated
                    parent.mentions = updated
                }
            }
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? InputTextView else { return }
            draft = view.string
            parent.text = view.string
            if parent.mentions != mentions {
                parent.mentions = mentions
            }
            applyMentionStyling(in: view)
            updateMentionTrigger(in: view)
            reportFormats(in: view)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? InputTextView else { return }
            // Ignore selection callbacks fired before text updates flush.
            guard view.string == draft || view.hasMarkedText() else { return }
            // What is typed next is plain, whatever the character before it looks like.
            if !view.hasMarkedText() { view.typingAttributes = ChatTextView.plainAttributes }
            updateMentionTrigger(in: view)
            reportFormats(in: view)
        }

        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            // While an input method composes text, every key belongs to it.
            if view.hasMarkedText() { return false }

            if let popup = parent.popup, popup.isOpen {
                switch selector {
                case #selector(NSResponder.moveUp(_:)):
                    popup.moveSelection(-1)
                    return true
                case #selector(NSResponder.moveDown(_:)):
                    popup.moveSelection(1)
                    return true
                case #selector(NSResponder.insertTab(_:)):
                    if popup.pickSelected() { return true }
                    return false
                case #selector(NSResponder.insertNewline(_:)):
                    if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                        popup.close()
                        addLine(in: view)
                        return true
                    }
                    if popup.pickSelected() { return true }
                    // With the list open and no match, Return sends directly.
                    popup.close()
                    return parent.onCommand(selector)
                case #selector(NSResponder.cancelOperation(_:)):
                    dismissedRange = popup.state?.triggerRange
                    popup.close()
                    return true
                default:
                    break
                }
            }

            // One Backspace right behind a mention deletes the whole mention.
            if selector == #selector(NSResponder.deleteBackward(_:)),
               view.selectedRange().length == 0 {
                let caret = view.selectedRange().location
                if let mention = mentions.first(where: { NSMaxRange($0.range) == caret }) {
                    view.breakUndoCoalescing()
                    if view.shouldChangeText(in: mention.range, replacementString: "") {
                        view.replaceCharacters(in: mention.range, with: "")
                        view.didChangeText()
                    }
                    return true
                }
            }

            // Shift-Return adds a line, and Return does too when Settings says so. ⌘Return then sends.
            let addsLine = selector == #selector(NSResponder.insertNewline)
                && (LocalSettings.returnAddsLine || NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
            if addsLine {
                addLine(in: view)
                return true
            }
            if selector == #selector(NSResponder.moveUp(_:)), !view.string.isEmpty {
                return false
            }
            return parent.onCommand(selector)
        }

        private func addLine(in view: NSTextView) {
            if let change = FormatCommands.newLine(text: view.string, selection: view.selectedRange(), mentions: mentions) {
                apply(change, in: view)
            } else {
                view.insertNewlineIgnoringFieldEditor(nil)
            }
        }

        func format(_ command: FormatCommand, in view: NSTextView) {
            guard !view.hasMarkedText() else { return }
            guard let change = FormatCommands.toggle(command, text: view.string, selection: view.selectedRange(), mentions: mentions)
            else { return NSSound.beep() }
            apply(change, in: view)
        }

        /// One step to undo, with the mentions moved along.
        func apply(_ change: TextChange, in view: NSTextView) {
            let previous = mentions
            let result = change.applied(to: view.string, mentions: previous)
            // One replacement, from the first edit to the last.
            guard let start = change.edits.map(\.range.location).min(),
                  let end = change.edits.map({ NSMaxRange($0.range) }).max() else { return }
            let range = NSRange(location: start, length: end - start)
            let length = (result.text as NSString).length - (view.string as NSString).length + range.length
            let replacement = (result.text as NSString).substring(with: NSRange(location: start, length: length))
            view.breakUndoCoalescing()
            isApplying = true
            defer { isApplying = false }
            guard view.shouldChangeText(in: range, replacementString: replacement) else { return }
            if result.mentions != previous {
                registerUndo(on: view, restoring: previous)
                mentions = result.mentions
                parent.mentions = result.mentions
            }
            view.replaceCharacters(in: range, with: replacement)
            view.setSelectedRange(change.selection)
            view.didChangeText()
            view.breakUndoCoalescing()
        }

        func reportFormats(in view: NSTextView) {
            guard let report = parent.onFormats, !view.hasMarkedText() else { return }
            let active = FormatCommands.active(text: view.string, selection: view.selectedRange(), mentions: mentions)
            // Later: AppKit can say so in the middle of a view update.
            Task { report(active) }
        }

        /// Bold, italic and the rest, on the text itself. Only attributes: the string, the selection and the undo
        /// stack stay. An input method's half-written text is left alone.
        func applyFormatStyling(in view: NSTextView) {
            guard !view.hasMarkedText(), let storage = view.textStorage else { return }
            let spans = Formatting.spans(in: view.string, mentions: mentions)
            let total = storage.length
            storage.beginEditing()
            storage.setAttributes(ChatTextView.plainAttributes, range: NSRange(location: 0, length: total))
            func add(_ key: NSAttributedString.Key, _ value: Any, _ range: NSRange) {
                guard NSMaxRange(range) <= total else { return }
                storage.addAttribute(key, value: value, range: range)
            }
            func addTrait(_ trait: NSFontTraitMask, _ range: NSRange) {
                guard NSMaxRange(range) <= total else { return }
                storage.enumerateAttribute(.font, in: range) { font, run, _ in
                    guard let font = font as? NSFont else { return }
                    storage.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: trait), range: run)
                }
            }
            for span in spans {
                let content = span.content
                switch span.style {
                case .bold: addTrait(.boldFontMask, content)
                case .italic: addTrait(.italicFontMask, content)
                case .underline: add(.underlineStyle, NSUnderlineStyle.single.rawValue, content)
                case .strikethrough: add(.strikethroughStyle, NSUnderlineStyle.single.rawValue, content)
                case .highlight: add(.backgroundColor, NSColor(Theme.highlight), content)
                case .spoiler: add(.backgroundColor, NSColor(Theme.border), content)
                case .link: add(.foregroundColor, NSColor.linkColor, content)
                case .quote: add(.foregroundColor, NSColor.secondaryLabelColor, content)
                case .code, .codeBlock, .bullet, .number: break
                }
            }
            // Last, so that a marker inside a quote or a link is dim too.
            for marker in spans.flatMap(\.markers) { add(.foregroundColor, NSColor.tertiaryLabelColor, marker) }
            storage.endEditing()
            view.typingAttributes = ChatTextView.plainAttributes
        }

        func insertPicked(_ candidate: MentionCandidate, replacing triggerRange: NSRange, in view: InputTextView) {
            let currentText = view.string
            let nsText = currentText as NSString
            guard triggerRange.location >= 0, NSMaxRange(triggerRange) <= nsText.length else { return }

            let token = (candidate.kind == .user ? "@" : "#") + candidate.label
            let replacement = token + " "
            let previous = mentions
            let result = Mention.inserting(
                kind: candidate.kind, id: candidate.entityID, label: candidate.label,
                replacing: triggerRange, in: currentText, mentions: previous
            )

            view.breakUndoCoalescing()
            isApplying = true
            defer { isApplying = false }
            if view.shouldChangeText(in: triggerRange, replacementString: replacement) {
                registerUndo(on: view, restoring: previous)
                view.replaceCharacters(in: triggerRange, with: replacement)
                mentions = result.mentions
                parent.mentions = result.mentions
                view.setSelectedRange(NSRange(location: result.caret, length: 0))
                view.didChangeText()
            } else {
                mentions = previous
                parent.mentions = previous
            }
            dismissedRange = nil
            parent.popup?.close()
            applyMentionStyling(in: view)
        }

        func insertAtTrigger(in view: InputTextView) {
            view.takeFocus()
            let caret = view.selectedRange().location
            let nsText = view.string as NSString
            var insertion = "@"
            if caret > 0, caret <= nsText.length,
               let range = Range(NSRange(location: 0, length: caret), in: view.string),
               let last = view.string[range].unicodeScalars.last,
               last.properties.isAlphabetic || last.properties.numericType != nil || last == "_" {
                insertion = " @"
            }
            dismissedRange = nil
            view.insertText(insertion, replacementRange: view.selectedRange())
            updateMentionTrigger(in: view)
        }

        func updateMentionTrigger(in view: InputTextView) {
            guard let popup = parent.popup, let index = parent.mentionIndex else { return }
            guard !view.hasMarkedText(), view.selectedRange().length == 0 else {
                popup.close()
                return
            }
            let caret = view.selectedRange().location
            guard let trigger = MentionTrigger.detect(
                in: view.string,
                caret: caret,
                existingMentions: mentions,
                hasMatches: { index.hasMatches(kind: $0, query: $1) }
            ) else {
                dismissedRange = nil
                popup.close()
                return
            }
            if dismissedRange == trigger.range {
                popup.close()
                return
            }
            dismissedRange = nil

            let candidates = Self.candidates(for: trigger, index: index, workspaceName: parent.workspaceName)
            let popupState = MentionPopupState(
                kind: trigger.kind,
                triggerRange: trigger.range,
                query: trigger.query,
                items: candidates,
                selectedIndex: 0
            )
            popup.update(state: popupState, anchor: view)
        }

        static func candidates(
            for trigger: MentionTrigger,
            index: MentionIndex,
            workspaceName: (String?) -> String?
        ) -> [MentionCandidate] {
            switch trigger.kind {
            case .user:
                let users = index.searchUsers(trigger.query, limit: 20)
                let names = users.map { ($0.fullName.isEmpty ? $0.id : $0.fullName).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
                let counts = Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +)
                return zip(users, names).map { user, key in
                    MentionCandidate.user(user, showID: (counts[key] ?? 0) > 1)
                }
            case .channel:
                return index.searchChannels(trigger.query, limit: 20).map { channel in
                    MentionCandidate.channel(channel, workspaceName: workspaceName(channel.workspace))
                }
            }
        }

        func applyMentionStyling(in view: NSTextView) {
            applyFormatStyling(in: view)
            guard let layout = view.layoutManager else { return }
            let total = (view.string as NSString).length
            let whole = NSRange(location: 0, length: total)
            if total > 0 {
                layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
            }
            var pills: [(range: NSRange, color: NSColor)] = []
            for mention in mentions {
                guard mention.range.location >= 0, NSMaxRange(mention.range) <= total else { continue }
                let isMe = mention.kind == .user && mention.id == parent.currentUserID
                let fg: NSColor = isMe ? NSColor(Theme.mentionInk) : .labelColor
                let bg: NSColor = isMe ? NSColor(Theme.mentionFill) : NSColor(Theme.fill)
                layout.addTemporaryAttribute(.foregroundColor, value: fg, forCharacterRange: mention.range)
                pills.append((mention.range, bg))
            }
            if let input = view as? InputTextView {
                input.mentionPills = pills
            }
        }

        private func registerUndo(on view: NSTextView, restoring previous: [Mention]) {
            guard let undo = view.undoManager else { return }
            undo.registerUndo(withTarget: self) { target in
                let current = target.mentions
                target.registerUndo(on: view, restoring: current)
                target.mentions = previous
                target.parent.mentions = previous
                target.applyMentionStyling(in: view)
            }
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
        view.font = .systemFont(ofSize: Self.fontSize)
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
        view.onBlur = {
            popup?.close()
            onBlur()
        }
        view.onPasteFiles = onPasteFiles
        view.onPasteImage = onPasteImage
        view.wantsFocus = isActive
        view.isAskedFor = focus != nil
        context.coordinator.textView = view
        popup?.onPick = { [weak coordinator = context.coordinator, weak view] candidate, range in
            guard let coordinator, let view else { return }
            coordinator.insertPicked(candidate, replacing: range, in: view)
        }
        context.coordinator.applyMentionStyling(in: view)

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
        let wantsInsertAt = insertAt != context.coordinator.lastInsertAt
        let editResetChanged = editResetToken != context.coordinator.lastEditResetToken
        let channelChanged = view.channelID != channelID
        context.coordinator.parent = self
        context.coordinator.lastInsertAt = insertAt
        context.coordinator.lastEditResetToken = editResetToken
        context.coordinator.textView = view
        view.channelID = channelID
        view.onFocus = onFocus
        view.onBlur = {
            popup?.close()
            onBlur()
        }
        view.onPasteFiles = onPasteFiles
        view.onPasteImage = onPasteImage
        view.wantsFocus = isActive
        view.isAskedFor = focus != nil
        view.placeholder = placeholder
        view.setAccessibilityLabel(placeholder)
        popup?.onPick = { [weak coordinator = context.coordinator, weak view] candidate, range in
            guard let coordinator, let view else { return }
            coordinator.insertPicked(candidate, replacing: range, in: view)
        }
        if channelChanged || editResetChanged {
            context.coordinator.dismissedRange = nil
            popup?.close()
        }
        // Text being composed is in the view and not yet in the draft. Only a change from outside replaces it.
        if editResetChanged || (view.string != text && (!view.hasMarkedText() || text != context.coordinator.draft)) {
            view.inputContext?.discardMarkedText()
            view.undoManager?.removeAllActions(withTarget: context.coordinator)
            view.undoManager?.removeAllActions()
            if view.string != text { view.string = text }
            context.coordinator.dismissedRange = nil
            popup?.close()
        }
        if context.coordinator.mentions != mentions || channelChanged {
            context.coordinator.mentions = mentions
        }
        context.coordinator.applyMentionStyling(in: view)
        context.coordinator.draft = text
        context.coordinator.reportFormats(in: view)
        // Later, because the view that gives up the focus may still be going away.
        if hasNewFocus { Task { if view.wantsFocus() { view.takeFocus() } } }
        if wantsInsertAt { Task { context.coordinator.insertAtTrigger(in: view) } }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let view = nsView.documentView as? NSTextView,
              let width = proposal.width, width > 0, width.isFinite else { return nil }
        // Measured aside: SwiftUI also asks for widths it does not use, and the view's own text must not wrap at those.
        // With its styles: bold takes more room.
        let storage = NSTextStorage(attributedString: view.textStorage ?? NSAttributedString())
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let lineHeight = layout.defaultLineHeight(for: .systemFont(ofSize: Self.fontSize))
        return CGSize(width: width, height: min(max(layout.usedRect(for: container).height, lineHeight), maxHeight).rounded(.up))
    }
}

final class InputTextView: NSTextView {
    var placeholder = "" { didSet { if placeholder != oldValue { needsDisplay = true } } }
    var mentionPills: [(range: NSRange, color: NSColor)] = [] { didSet { needsDisplay = true } }

    override var string: String { didSet { needsDisplay = true } }

    var channelID = ""
    var onFocus: () -> Void = {}
    var onBlur: () -> Void = {}
    var onPasteFiles: ([URL]) -> Void = { _ in }
    var onPasteImage: (PastedImage) -> Void = { _ in }
    var pasteboardProvider: () -> NSPasteboard = { .general }
    var wantsFocus: () -> Bool = { false }
    /// The session asked for this input by name: a click, a pick from the search field, ⌃Tab and ⌃⇧Tab do.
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
            if let input = delegate as? ChatTextView.Coordinator, !hasMarkedText(),
               let string = pasteboard.string(forType: .string),
               let change = FormatCommands.pastedLink(string, text: self.string, selection: selectedRange(), mentions: input.mentions) {
                input.apply(change, in: self)
            } else if pasteboard === NSPasteboard.general {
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

    /// ⇧⌘Return, as on the web: sends without a notification.
    @objc func sendSilently(_ sender: Any?) {}

    /// ⌘Return sends, whatever Return does.
    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.contains(.command), event.keyCode == 36 || event.keyCode == 76, !hasMarkedText(),
              let input = delegate as? ChatTextView.Coordinator else { return super.keyDown(with: event) }
        _ = input.parent.onCommand(event.modifierFlags.contains(.shift)
            ? #selector(InputTextView.sendSilently(_:)) : #selector(NSResponder.insertNewline(_:)))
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

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard !mentionPills.isEmpty, let layout = layoutManager, let container = textContainer else { return }
        let nsText = string as NSString
        let origin = textContainerOrigin
        for pill in mentionPills {
            guard pill.range.location >= 0, NSMaxRange(pill.range) <= nsText.length else { continue }
            let glyphs = layout.glyphRange(forCharacterRange: pill.range, actualCharacterRange: nil)
            layout.enumerateLineFragments(forGlyphRange: glyphs) { _, usedRect, _, lineGlyphs, _ in
                var clipped = NSIntersectionRange(glyphs, lineGlyphs)
                guard clipped.length > 0 else { return }
                // Trim trailing whitespace at a wrapped line boundary so pills never overhang into empty space.
                while clipped.length > 0 {
                    let lastGlyph = NSMaxRange(clipped) - 1
                    let charIndex = layout.characterIndexForGlyph(at: lastGlyph)
                    if charIndex < nsText.length, nsText.character(at: charIndex) == 0x20 {
                        clipped.length -= 1
                    } else {
                        break
                    }
                }
                guard clipped.length > 0 else { return }
                var box = layout.boundingRect(forGlyphRange: clipped, in: container)
                box.origin.x += origin.x
                box.origin.y += origin.y
                box = box.intersection(NSRect(x: box.minX, y: usedRect.minY + origin.y, width: usedRect.maxX - (box.minX - origin.x), height: usedRect.height))
                guard !box.isEmpty else { return }
                pill.color.setFill()
                NSBezierPath(roundedRect: box.insetBy(dx: -1.5, dy: 0), xRadius: 4, yRadius: 4).fill()
            }
        }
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
        if let id = session.activeComposerID, let input = window.contentView?.input(for: id) { window.makeFirstResponder(input) }
    }
}

extension NSView {
    /// The composer's input for a conversation, here or further in.
    func input(for channelID: String) -> InputTextView? {
        if let input = self as? InputTextView, input.channelID == channelID { return input }
        return subviews.lazy.compactMap { $0.input(for: channelID) }.first
    }
}
