import AppKit
import RavenKit
import SwiftUI

/// The real text field in the toolbar strip, with its suggestions in a panel under it.
struct SearchField: View {
    let session: Session

    var body: some View {
        let search = session.quickSearch
        QuickSearchField(session: session, text: search.text, wantsFocus: search.wantsFocus)
            .overlay(alignment: .trailing) {
                if !search.isFocused, search.text.isEmpty {
                    Text("⌘K").font(.caption).foregroundStyle(.secondary).padding(.trailing, 10)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .frame(width: 400)
            .help("Search or go to (⌘K)")
    }
}

/// Not SwiftUI's field and not its suggestions: the keyboard stays here while the list is open.
struct QuickSearchField: NSViewRepresentable {
    let session: Session
    let text: String
    let wantsFocus: Bool

    func makeNSView(context: Context) -> QuickSearchTextField { QuickSearchTextField(session.quickSearch, session: session) }

    func updateNSView(_ field: QuickSearchTextField, context: Context) {
        field.sync()
        if wantsFocus { field.takeAskedFocus() }
    }

    static func dismantleNSView(_ field: QuickSearchTextField, coordinator: ()) { field.end() }
}

final class QuickSearchTextField: NSSearchField, NSSearchFieldDelegate {
    let search: QuickSearch
    let suggestions: QuickSearchPanel
    private var focusWatch: NSKeyValueObservation?
    private var keyWatches: [any NSObjectProtocol] = []
    private var clickMonitor: Any?

    init(_ search: QuickSearch, session: Session) {
        self.search = search
        suggestions = QuickSearchPanel(search: search, session: session)
        super.init(frame: .zero)
        delegate = self
        target = self
        // The clear button sends only this.
        action = #selector(textWasSet)
        controlSize = .large
        placeholderString = "Search or go to…"
        setAccessibilityLabel("Search or go to")
        search.leaveField = { [weak self] in self?.leave() }
        suggestions.field = self
        suggestions.onPick = { [weak self] row in self?.act { $0.open(row) } }
    }

    required init?(coder: NSCoder) { fatalError("no nib") }

    func sync() {
        // Half-composed text is the input method's.
        if stringValue != search.text, (currentEditor() as? NSTextView)?.hasMarkedText() != true { stringValue = search.text }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopWatching()
        guard let window else { return focusChanged(false) }
        focusWatch = window.observe(\.firstResponder) { [weak self] _, _ in
            // On the next turn: the field editor is not set up while the responder changes.
            DispatchQueue.main.async { self?.checkFocus() }
        }
        let center = NotificationCenter.default
        keyWatches = [
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.suggestions.hide() }
            },
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.search.isFocused == true { self?.suggestions.show() } }
            },
        ]
        if search.wantsFocus { takeAskedFocus() }
    }

    func takeAskedFocus() {
        // Later: this is called while SwiftUI updates.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window, search.wantsFocus else { return }
            search.wantsFocus = false
            // In full screen the strip has a window of its own.
            if !window.isKeyWindow { window.makeKey() }
            if currentEditor() == nil { window.makeFirstResponder(self) } else { selectText(nil) }
        }
    }

    private func checkFocus() {
        focusChanged(window.map { currentEditor() != nil || $0.firstResponder === self } ?? false)
    }

    private func focusChanged(_ isFocused: Bool) {
        guard isFocused != search.isFocused else { return }
        search.isFocused = isFocused
        guard isFocused else {
            if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
            clickMonitor = nil
            return suggestions.hide()
        }
        // A click outside ends it, also on something that takes no keyboard.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self, !suggestions.owns(event),
               event.window !== window || !bounds.contains(convert(event.locationInWindow, from: nil)) {
                window?.makeFirstResponder(nil)
            }
            return event
        }
        suggestions.show()
    }

    private func leave() {
        stringValue = ""
        suggestions.hide()
        guard let window, currentEditor() != nil else { return }
        window.makeFirstResponder(nil)
        // Full screen again: the composer is in the other window.
        if let main = NSApp.mainWindow, main !== window, main.styleMask.contains(.fullScreen) { main.makeKey() }
    }

    func end() {
        leave()
        stopWatching()
        focusChanged(false)
    }

    private func stopWatching() {
        focusWatch = nil
        keyWatches.forEach(NotificationCenter.default.removeObserver)
        keyWatches = []
    }

    private func act(_ action: (QuickSearch) -> Void) {
        action(search)
        sync()
    }

    @objc private func textWasSet() { search.text = stringValue }

    func controlTextDidChange(_ notification: Notification) { search.text = stringValue }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // While an input method composes, these keys belong to it.
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(moveUp(_:)), #selector(moveDown(_:)):
            search.move(selector == #selector(moveUp(_:)) ? -1 : 1)
            announce()
        case #selector(insertNewline(_:)): act { $0.openHighlighted() }
        case #selector(cancelOperation(_:)): act { $0.escape() }
        default: return false
        }
        return true
    }

    /// ⌘Return: see all results.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard [36, 76].contains(event.keyCode), event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              let editor = currentEditor() as? NSTextView, window?.firstResponder === editor, !editor.hasMarkedText()
        else { return super.performKeyEquivalent(with: event) }
        act { $0.seeAll() }
        return true
    }

    /// The keyboard stays in the field, so VoiceOver is told what is highlighted.
    private func announce() {
        guard let row = search.highlighted else { return }
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: suggestions.spoken(row), .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }
}

/// The panel under the field. It never becomes key.
final class QuickSearchPanel {
    private static let width: CGFloat = 400
    weak var field: NSView?
    var onPick: (QuickSearch.Row) -> Void = { _ in }
    /// Where the list goes on screen, nil to take it away. A scene puts it into the window instead.
    var present: (NSRect?) -> Void = { _ in }
    private(set) var isShown = false
    private let search: QuickSearch
    private let session: Session
    private var panel: NonKeyPanel?
    private var watch = 0
    private(set) lazy var hosting = FirstMouseHostingView(
        rootView: QuickSearchMenu(session: session, search: search) { [weak self] in self?.onPick($0) })

    init(search: QuickSearch, session: Session) {
        self.search = search
        self.session = session
        present = { [weak self] in self?.order($0) }
    }

    func spoken(_ row: QuickSearch.Row) -> String { hosting.rootView.spoken(row) }
    /// A click on the list itself.
    func owns(_ event: NSEvent) -> Bool {
        event.window != nil && event.window === hosting.window && hosting.bounds.contains(hosting.convert(event.locationInWindow, from: nil))
    }

    func show() {
        isShown = true
        refresh()
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        watch += 1
        present(nil)
    }

    /// Follows the rows: messages come in after the panel is up.
    private func refresh() {
        guard isShown, let field, let window = field.window else { return }
        watch += 1
        let current = watch
        let sections = withObservationTracking { search.sections } onChange: { [weak self] in
            Task { @MainActor in if self?.watch == current { self?.refresh() } }
        }
        guard !sections.isEmpty else { return present(nil) }
        let anchor = window.convertToScreen(field.convert(field.bounds, to: nil))
        let width = max(Self.width, anchor.width)
        let height = QuickSearchMenu.height(of: sections)
        present(NSRect(x: anchor.midX - width / 2, y: anchor.minY - 6 - height, width: width, height: height))
    }

    private func order(_ frame: NSRect?) {
        guard let frame, let parent = field?.window, parent.isVisible,
              NSScreen.screens.contains(where: { $0.frame.intersects(parent.frame) })
        else {
            if let panel {
                panel.parent?.removeChildWindow(panel)
                panel.orderOut(nil)
            }
            return
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
        if panel.parent !== parent {
            panel.parent?.removeChildWindow(panel)
            parent.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    private func makePanel() -> NonKeyPanel {
        let panel = NonKeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.contentView = hosting
        return panel
    }
}

struct QuickSearchMenu: View {
    private static let headerHeight: CGFloat = 24
    private static let rowHeight: CGFloat = 28
    private static let messageHeight: CGFloat = 42
    private static let inset: CGFloat = 5

    let session: Session
    let search: QuickSearch
    let pick: (QuickSearch.Row) -> Void
    @ViewState private var hovered: String?

    static func height(of sections: [QuickSearch.Section]) -> CGFloat {
        sections.reduce(inset * 2) { total, section in
            section.rows.reduce(total + (section.title == nil ? 0 : headerHeight)) {
                if case .message = $1 { $0 + messageHeight } else { $0 + rowHeight }
            }
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        let highlighted = search.highlightedID
        // No ScrollView: the list is short, and in a window that is never key its rows must take the first click.
        VStack(spacing: 0) {
            ForEach(search.sections) { section in
                if let title = section.title {
                    Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: Self.headerHeight, maxHeight: Self.headerHeight, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(section.rows) { row in button(row, isHighlighted: row.id == highlighted) }
            }
        }
        .padding(Self.inset)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.card, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.border).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggestions")
    }

    private func button(_ row: QuickSearch.Row, isHighlighted: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius - 4, style: .continuous)
        return Button { pick(row) } label: {
            content(row)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Self.height(of: [QuickSearch.Section(rows: [row])]) - Self.inset * 2)
                // The pointer fills quietly and leaves Return where it was.
                .background(isHighlighted ? Theme.selected : hovered == row.id ? Theme.hover : .clear, in: shape)
                .overlay { if isHighlighted { shape.strokeBorder(Theme.border) } }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? row.id : hovered == row.id ? nil : hovered }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(row))
        .accessibilityAddTraits(isHighlighted ? [.isSelected, .isButton] : .isButton)
    }

    @ViewBuilder private func content(_ row: QuickSearch.Row) -> some View {
        switch row {
        case .conversation(let channel):
            HStack(spacing: 8) {
                ChannelIcon(session: session, channel: channel, size: 20)
                Text(session.title(of: channel)).lineLimit(1)
                if let workspace = channel.workspace, !channel.isDirectMessage {
                    Text(workspace).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let unread = unread(channel) {
                    Text("\(unread) unread").font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                }
            }
        case .recent(let query):
            symbolRow("clock.arrow.circlepath", Text(verbatim: query))
        case .all(let query):
            HStack(spacing: 4) {
                symbolRow("magnifyingglass", Text(verbatim: "See All Results for “\(query)”"))
                Text("⌘↩").font(.caption).foregroundStyle(.secondary).fixedSize()
            }
        case .message(let result):
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: session.name(of: result.authorID)).fontWeight(.medium).lineLimit(1)
                    session.searchPlace(result).text.font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(verbatim: session.shortTime(result.createdAt)).font(.caption).foregroundStyle(.secondary)
                        .monospacedDigit().fixedSize()
                }
                result.markedSnippet.font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func symbolRow(_ symbol: String, _ text: Text) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 20)
            text.lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private func unread(_ channel: Channel) -> Int? {
        channel.isMuted ? nil : session.unread[channel.id].flatMap { $0 > 0 ? $0 : nil }
    }

    func spoken(_ row: QuickSearch.Row) -> String {
        switch row {
        case .conversation(let channel):
            let workspace = channel.isDirectMessage ? nil : channel.workspace
            return [session.title(of: channel), workspace, unread(channel).map { "\($0) unread" }].compactMap { $0 }.joined(separator: ", ")
        case .recent(let query): return "Recent search, \(query)"
        case .all(let query): return "See all results for \(query)"
        case .message(let result):
            let snippet = SearchSnippet.plain(result.snippet, highlighted: result.isHighlighted)
            return "\(session.name(of: result.authorID)), \(session.searchPlace(result).spoken), \(session.shortTime(result.createdAt)). \(snippet)"
        }
    }
}
