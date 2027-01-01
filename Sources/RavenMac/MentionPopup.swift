import AppKit
import RavenKit
import SwiftUI

enum MentionCandidate: Identifiable, Equatable {
    case user(User, showID: Bool)
    case channel(Channel, workspaceName: String?)

    var id: String {
        switch self {
        case .user(let user, _): "u:\(user.id)"
        case .channel(let channel, _): "c:\(channel.id)"
        }
    }

    var kind: Mention.Kind {
        switch self {
        case .user: .user
        case .channel: .channel
        }
    }

    var entityID: String {
        switch self {
        case .user(let user, _): user.id
        case .channel(let channel, _): channel.id
        }
    }

    var label: String {
        switch self {
        case .user(let user, _): user.fullName.isEmpty ? user.id : user.fullName
        case .channel(let channel, _): channel.name
        }
    }

    var accessibilityName: String {
        switch self {
        case .user(let user, let showID):
            showID ? "\(label), \(user.id)" : label
        case .channel(_, let workspaceName):
            if let workspaceName, !workspaceName.isEmpty { "\(label), \(workspaceName)" } else { label }
        }
    }
}

struct MentionPopupState: Equatable {
    var kind: Mention.Kind
    var triggerRange: NSRange
    var query: String
    var items: [MentionCandidate]
    var selectedIndex: Int

    var hasSelection: Bool { items.indices.contains(selectedIndex) }
    var selectedCandidate: MentionCandidate? { hasSelection ? items[selectedIndex] : nil }

    var emptyTitle: String { kind == .user ? "No people found" : "No channels found" }
    var listLabel: String { kind == .user ? "Mention list, people" : "Mention list, channels" }

    /// Spoken by VoiceOver when the list opens or selection changes.
    var announcement: String {
        guard let selected = selectedCandidate else {
            return "\(emptyTitle), mention list"
        }
        return "\(selected.accessibilityName), mention list, \(selectedIndex + 1) of \(items.count)"
    }
}

/// Content of the mention suggestion popup. Shared between the live child window and `scripts/ui.sh` scenes.
struct MentionPopupView: View {
    static let width: CGFloat = 288
    static let maxHeight: CGFloat = 288
    static let rowHeight: CGFloat = 32

    let state: MentionPopupState
    let onlineIDs: Set<String>
    let loadData: (String) async throws -> Data
    var onPick: (Int) -> Void = { _ in }
    var onHover: (Int) -> Void = { _ in }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        Group {
            if state.items.isEmpty {
                Text(state.emptyTitle)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
                    .padding(.horizontal, 8)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(state.items.enumerated()), id: \.element.id) { index, candidate in
                                row(candidate, index: index, isSelected: index == state.selectedIndex)
                                    .id(index)
                            }
                        }
                    }
                    .scrollIndicators(.automatic)
                    .frame(height: min(CGFloat(state.items.count) * Self.rowHeight, Self.maxHeight - 8))
                    .onChange(of: state.selectedIndex) { _, newValue in
                        proxy.scrollTo(newValue, anchor: nil)
                    }
                }
            }
        }
        .padding(4)
        .frame(width: Self.width)
        .background(Theme.card, in: shape)
        .overlay { shape.strokeBorder(Theme.border).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(state.listLabel)
    }

    private func row(_ candidate: MentionCandidate, index: Int, isSelected: Bool) -> some View {
        let rowShape = RoundedRectangle(cornerRadius: Theme.cardRadius - 4, style: .continuous)
        let rowFill = isSelected ? Theme.hover : Color.clear
        return Button {
            onPick(index)
        } label: {
            HStack(spacing: 8) {
                switch candidate {
                case .user(let user, let showID):
                    AvatarView(
                        user: user,
                        name: candidate.label,
                        size: 20,
                        isOnline: onlineIDs.contains(user.id),
                        ring: isSelected ? Theme.hover : Theme.card,
                        load: loadData
                    )
                    Text(candidate.label)
                        .font(.system(size: 14))
                        .foregroundStyle(Color(nsColor: .textColor))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if showID {
                        Spacer(minLength: 4)
                        Text(user.id)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Spacer(minLength: 0)
                    }
                case .channel(let channel, let workspaceName):
                    Image(systemName: iconName(for: channel))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                    Text(candidate.label)
                        .font(.system(size: 14))
                        .foregroundStyle(Color(nsColor: .textColor))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if let workspaceName, !workspaceName.isEmpty {
                        Text(workspaceName)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .padding(.horizontal, 8)
            .frame(height: Self.rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowFill, in: rowShape)
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            if isHovering { onHover(index) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(candidate.accessibilityName)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : [.isButton])
    }

    private func iconName(for channel: Channel) -> String {
        switch channel.kind {
        case .private: "lock.fill"
        case .open: "globe"
        case .public: "number"
        }
    }
}

/// Non-key borderless child window that hosts `MentionPopupView` above the composer without stealing keyboard focus.
private final class NonKeyPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Manages state, keyboard navigation, VoiceOver announcements, and off-screen-safe presentation for the mention list.
final class MentionPopupPresenter {
    private(set) var state: MentionPopupState?
    private(set) var lastAnnouncement: String?
    private(set) weak var anchor: NSView?
    private var panel: NonKeyPanel?
    private var hosting: FirstMouseHostingView<MentionPopupView>?
    private var lastPanelSize: NSSize = .zero
    private var lastPointerLocation: NSPoint?
    private var clickMonitor: Any?
    private var resignObserver: (any NSObjectProtocol)?

    var onlineIDs: Set<String> = []
    var loadData: (String) async throws -> Data = { _ in throw CancellationError() }
    var onPick: (MentionCandidate, NSRange) -> Void = { _, _ in }
    var pointerLocation: () -> NSPoint = { NSEvent.mouseLocation }

    /// Tests replace this hook so no child window is ever ordered onto a screen.
    var present: (MentionPopupState?, NSView?) -> Void = { _, _ in }

    #if DEBUG
    var panelHasShadowForChecks: Bool { (panel ?? makePanel()).hasShadow }
    func updateHostingForChecks(_ state: MentionPopupState) -> NSView {
        updateHosting(for: state)
    }
    #endif

    private func updateHosting(for state: MentionPopupState) -> FirstMouseHostingView<MentionPopupView> {
        let content = contentView(for: state)
        if let hosting {
            hosting.rootView = content
            return hosting
        }
        let created = FirstMouseHostingView(rootView: content)
        hosting = created
        return created
    }

    private func contentView(for state: MentionPopupState) -> MentionPopupView {
        MentionPopupView(
            state: state,
            onlineIDs: onlineIDs,
            loadData: loadData,
            onPick: { [weak self] index in self?.pick(index: index) },
            onHover: { [weak self] index in self?.hover(index: index) }
        )
    }

    init() {
        present = { [weak self] state, anchor in
            self?.showPanel(state, above: anchor)
        }
    }

    isolated deinit {
        tearDownMonitors()
    }

    var isOpen: Bool { state != nil }

    func update(state newState: MentionPopupState?, anchor view: NSView?) {
        let old = state
        guard let newState else {
            close()
            return
        }
        var adjusted = newState
        if let old, old.kind == newState.kind,
           old.triggerRange.location == newState.triggerRange.location,
           old.query == newState.query,
           adjusted.items.indices.contains(old.selectedIndex) {
            adjusted.selectedIndex = old.selectedIndex
        } else {
            adjusted.selectedIndex = 0
        }
        if old == nil || old?.query != adjusted.query || old?.items != adjusted.items {
            // Snapshot pointer so a resting mouse under a newly opened or changed list does not steal selection.
            lastPointerLocation = pointerLocation()
        }
        state = adjusted
        anchor = view
        installMonitors(for: view)
        present(adjusted, view)
        if old?.selectedCandidate?.id != adjusted.selectedCandidate?.id || old?.items.count != adjusted.items.count || old == nil {
            announce(adjusted, on: view)
        }
    }

    func moveSelection(_ delta: Int) {
        guard var current = state, !current.items.isEmpty else { return }
        let count = current.items.count
        current.selectedIndex = (current.selectedIndex + delta + count) % count
        state = current
        present(current, anchor)
        announce(current, on: anchor)
    }

    func hover(index: Int) {
        let now = pointerLocation()
        if let last = lastPointerLocation, abs(now.x - last.x) <= 0.5, abs(now.y - last.y) <= 0.5 {
            return
        }
        lastPointerLocation = now
        guard var current = state, current.items.indices.contains(index), current.selectedIndex != index else { return }
        current.selectedIndex = index
        state = current
        present(current, anchor)
    }

    @discardableResult
    func pickSelected() -> Bool {
        guard let current = state, let candidate = current.selectedCandidate else { return false }
        let range = current.triggerRange
        close()
        onPick(candidate, range)
        return true
    }

    func pick(index: Int) {
        guard let current = state, current.items.indices.contains(index) else { return }
        let candidate = current.items[index]
        let range = current.triggerRange
        close()
        onPick(candidate, range)
    }

    func close() {
        let wasOpen = state != nil
        state = nil
        lastPointerLocation = nil
        tearDownMonitors()
        if wasOpen {
            present(nil, nil)
        }
        anchor = nil
    }

    private func announce(_ state: MentionPopupState, on view: NSView?) {
        let text = state.announcement
        lastAnnouncement = text
        guard let view else { return }
        NSAccessibility.post(
            element: view,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    private func showPanel(_ state: MentionPopupState?, above anchor: NSView?) {
        guard let state, let anchor, let parentWindow = anchor.window, parentWindow.isVisible,
              NSScreen.screens.contains(where: { $0.frame.intersects(parentWindow.frame) })
        else {
            if let panel {
                panel.parent?.removeChildWindow(panel)
                panel.orderOut(nil)
            }
            return
        }

        let hosting = updateHosting(for: state)
        let fit = hosting.fittingSize
        let panelSize = NSSize(width: MentionPopupView.width, height: min(fit.height, MentionPopupView.maxHeight))

        let panel = self.panel ?? makePanel()
        self.panel = panel
        if panel.contentView !== hosting {
            panel.contentView = hosting
        }
        hosting.frame = NSRect(origin: .zero, size: panelSize)

        // Position 8 pt above the composer anchor, aligned to its left edge and kept inside the parent window.
        let anchorInWindow = anchor.convert(anchor.bounds, to: nil)
        let anchorOnScreen = parentWindow.convertToScreen(anchorInWindow)
        let windowFrame = parentWindow.frame
        let minX = windowFrame.minX + 8
        let maxX = max(minX, windowFrame.maxX - panelSize.width - 8)
        let originX = min(max(anchorOnScreen.minX - 10, minX), maxX)
        let originY = anchorOnScreen.maxY + 18

        let sizeChanged = panelSize != lastPanelSize
        lastPanelSize = panelSize
        panel.setFrame(NSRect(origin: NSPoint(x: originX, y: originY), size: panelSize), display: true)
        if sizeChanged {
            panel.invalidateShadow()
        }
        if panel.parent !== parentWindow {
            panel.parent?.removeChildWindow(panel)
            parentWindow.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    private func makePanel() -> NonKeyPanel {
        let panel = NonKeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: MentionPopupView.width, height: MentionPopupView.rowHeight + 8),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        return panel
    }

    private func installMonitors(for view: NSView?) {
        if clickMonitor == nil {
            clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, self.state != nil else { return event }
                if let panel = self.panel, event.window === panel { return event }
                if let anchor = self.anchor, event.window === anchor.window {
                    let point = anchor.convert(event.locationInWindow, from: nil)
                    if anchor.bounds.insetBy(dx: -12, dy: -12).contains(point) { return event }
                }
                self.close()
                return event
            }
        }
        if resignObserver == nil, let window = view?.window {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        }
    }

    private func tearDownMonitors() {
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }
}
