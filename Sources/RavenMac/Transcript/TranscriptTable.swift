import AppKit
import RavenKit
import SwiftUI

struct TranscriptTable: NSViewRepresentable {
    let view: TranscriptView
    let model: TranscriptModel

    func makeCoordinator() -> TranscriptController { TranscriptController(model: model) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }
    func updateNSView(_ scrollView: NSScrollView, context: Context) { context.coordinator.update(view) }
    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: TranscriptController) { coordinator.stop() }
}

/// Runs the table and owns the scroll position.
///
/// The table never measures rows itself. Rows near the viewport have exact heights before they can be seen.
/// The others start as estimates and get exact in short slices when the app is idle. `position` says what the
/// reader looks at, and every change ends with `settle()`, which puts exactly that back in place.
final class TranscriptController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private struct Height {
        var value: CGFloat
        var isExact: Bool
    }

    private struct Anchor {
        var id: String
        /// From the top edge of the viewport to the top of the row.
        var offset: CGFloat
        var height: CGFloat
    }

    private enum Position {
        /// Follows new messages. `slack` is how far above the very end the reader is, at most a few points.
        case bottom(slack: CGFloat)
        case rows([Anchor])
    }

    let scrollView = TranscriptScrollView()
    let table = TranscriptNSTableView()
    private(set) var rows: [TranscriptRow] = []
    /// Tests replace this: their window is never on screen.
    var isActive: () -> Bool
    /// In scroll view coordinates, nil when the pointer is elsewhere. Tests replace this too.
    var pointerLocation: () -> NSPoint? = { nil }
    /// Above the table, not inside a row, which would clip it and lose its clicks.
    let toolbar: NSHostingView<HoverToolbar>
    private var hoveredID: String?
    private var hoveredParts: Set<String> = []
    private struct ToolbarKey: Hashable {
        var canCreate: Bool
        var canEdit: Bool
    }
    /// Without and with "Reply in Thread" / "Edit". Too slow to ask for on every scroll step.
    private var toolbarSizes: [ToolbarKey: NSSize] = [:]
    /// While a menu is open the hover stays, so the toolbar does not go from under it.
    private var openMenu: NSMenu?
    /// See `takeDoubleClick`.
    private var clickMonitor: Any?

    private let model: TranscriptModel
    /// Who reacted, for the chip under the pointer.
    let card: ReactionCardPresenter
    /// The system's emoji picker types here.
    let picker = ReactionPickerView(frame: .zero)
    private let readers = NSPopover()
    /// Shows who read a message, over a place in the table. Tests replace this: theirs open no popover.
    var presentReaders: (ReadersCard, NSRect) -> Void = { _, _ in }
    private var view: TranscriptView?
    private var indexes: [String: Int] = [:]
    private var heights: [String: Height] = [:]
    private var width: CGFloat = 0
    private var viewportHeight: CGFloat = 0
    private var position = Position.bottom(slack: 0)
    private var hasUserScrolled = false
    /// A message to bring to the middle as soon as the view has a size.
    private var pendingReveal: String?
    private var flashTask: Task<Void, Never>?
    private var isUpdating = false
    private var isHoverDue = false
    private var hasResizedDuringUpdate = false
    private var reported: [String: CGFloat] = [:]
    private var idleTask: Task<Void, Never>?
    private var sizer: NSHostingController<RowRoot>

    /// How often a measured row had another height once on screen. The self-check reads it.
    private(set) var corrections = 0
    private var newCount = 0
    private var isFar = false
    private var lastSeenAt = ""
    /// The oldest message when `loadOlder` was last called. Nil allows another call.
    private var olderRequestedAt: String?
    /// The newest message when `loadNewer` was last called. Nil allows another call.
    private var newerRequestedAt: String?

    /// Space above the first row and below the last. The same on both sides: AppKit mixes them up while it lays out.
    private static let inset: CGFloat = 10
    private static let followDistance: CGFloat = 24

    init(model: TranscriptModel) {
        self.model = model
        sizer = NSHostingController(rootView: RowRoot(row: nil, model: model, report: nil))
        card = ReactionCardPresenter(model: model)
        model.card = card
        isActive = { false }
        toolbar = NSHostingView(rootView: HoverToolbar(message: nil, canCreateThread: false, model: model))
        super.init()
        isActive = { [weak self] in self?.scrollView.window?.isKeyWindow == true }
        pointerLocation = { [weak self] in
            guard let self, let window = scrollView.window, isActive(), scrollView.isPointerInside else { return nil }
            let point = scrollView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            return scrollView.bounds.contains(point) ? point : nil
        }

        let column = NSTableColumn(identifier: .init("row"))
        column.resizingMask = []
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.usesAutomaticRowHeights = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.allowsColumnSelection = false
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Messages")

        let clip = TranscriptClipView()
        clip.lowestOrigin = { [weak self] in self?.lowestOrigin ?? 0 }
        clip.drawsBackground = false
        scrollView.contentView = clip
        scrollView.documentView = table
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: Self.inset, left: 0, bottom: Self.inset, right: 0)
        scrollView.pointerMoved = { [weak self] in self?.updateHover() }
        toolbar.safeAreaRegions = []
        toolbar.isHidden = true
        toolbar.wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.1)
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowBlurRadius = 5
        toolbar.shadow = shadow
        scrollView.addSubview(toolbar)
        scrollView.addSubview(picker)

        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(frameChanged), name: NSView.frameDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(windowResignedKey), name: NSWindow.didResignKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(menuOpened), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(menuClosed), name: NSMenu.didEndTrackingNotification, object: nil)
        model.jumpToNewest = { [weak self] in self?.jumpToNewest() }
        model.pickReaction = { [weak self] in self?.pickReaction(for: $0.id, at: $1) }
        model.showReaders = { [weak self] in self?.openReaders(of: $0) }
        readers.behavior = .transient
        readers.animates = false
        presentReaders = { [unowned self] in
            // With the keyboard, so that Esc closes it and VoiceOver finds it.
            readers.show($0, over: $1, of: table)?.makeKey()
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.takeDoubleClick(event) == true ? nil : event
        }
    }

    #if DEBUG
    var modelForChecks: TranscriptModel { model }
    var isMeasuringForChecks: Bool { idleTask != nil }
    let menuStandInForChecks = NSMenu()
    func jumpToNewestForChecks() { jumpToNewest() }
    func menuForChecks(_ row: TranscriptRow) -> NSMenu? { menu(for: row) }
    func measureForChecks(_ row: TranscriptRow, width: CGFloat, fresh: Bool) -> CGFloat { measureHeight(row, width: width, with: fresh ? NSHostingController(rootView: RowRoot(row: nil, model: model, report: nil)) : sizer) }
    #endif

    func stop() {
        idleTask?.cancel()
        flashTask?.cancel()
        card.close()
        readers.close()
        picker.cancel()
        NotificationCenter.default.removeObserver(self)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    // MARK: Updates

    func update(_ new: TranscriptView) {
        let old = view
        view = new
        model.actions = new.actions
        model.items = new.items
        var needsMeasuring = false
        if model.users != new.users { model.users = new.users; needsMeasuring = true }
        if model.channelNames != new.channelNames { model.channelNames = new.channelNames; needsMeasuring = true }
        if model.currentUserID != new.currentUserID { model.currentUserID = new.currentUserID; needsMeasuring = true }
        // None of these changes a height.
        if model.threads != new.threads { model.threads = new.threads }
        if model.onlineIDs != new.onlineIDs { model.onlineIDs = new.onlineIDs }
        if model.canCreateThread != new.canCreateThread { model.canCreateThread = new.canCreateThread }
        if model.canModifyMessages != new.canModifyMessages { model.canModifyMessages = new.canModifyMessages }
        if model.rules != new.rules { model.rules = new.rules }
        if model.editingMessageID != new.editingMessageID { model.editingMessageID = new.editingMessageID }
        if model.openThreadID != new.openThreadID { model.openThreadID = new.openThreadID }
        if model.timeZone != new.timeZone { model.timeZone = new.timeZone }
        var pollRowsChanged: Set<String> = []
        if model.polls != new.polls {
            pollRowsChanged.formUnion(Set(model.polls.keys).union(new.polls.keys).filter { model.polls[$0] != new.polls[$0] })
            model.polls = new.polls
        }
        if model.pollNotices != new.pollNotices {
            pollRowsChanged.formUnion(Set(model.pollNotices.keys).union(new.pollNotices.keys).filter { model.pollNotices[$0] != new.pollNotices[$0] })
            model.pollNotices = new.pollNotices
        }
        if model.busyPollIDs != new.busyPollIDs { model.busyPollIDs = new.busyPollIDs }
        if model.canVoteOnPolls != new.canVoteOnPolls { model.canVoteOnPolls = new.canVoteOnPolls }
        if !pollRowsChanged.isEmpty { invalidateHeights(for: pollRowsChanged) }
        if model.siteURL != new.siteURL { model.siteURL = new.siteURL }
        var previewChanged = false
        if model.linkPreviews != new.linkPreviews {
            let changedURLs = Self.changedPreviewURLs(from: model.linkPreviews, to: new.linkPreviews)
            model.linkPreviews = new.linkPreviews
            for row in rows {
                guard let raw = row.item?.message.firstPreviewableLink(siteURL: new.siteURL), changedURLs.contains(raw) else { continue }
                heights[row.id]?.isExact = false
                previewChanged = true
            }
            // A reused NSHostingController can return a stale size in the same turn an @Observable changes.
            if previewChanged { sizer = NSHostingController(rootView: RowRoot(row: nil, model: model, report: nil)) }
        }
        // Only a message that is loaded now: one that comes later must not pull the reader away.
        if let reveal = new.reveal, reveal.count != old?.reveal?.count,
           new.items.contains(where: { $0.message.id == reveal.id }) {
            pendingReveal = reveal.id
        }

        let isReset = old?.channelID != new.channelID
        let shouldJump = !isReset && new.jumpToLatestCount != (old?.jumpToLatestCount ?? 0)
        let reachedPresent = old?.hasNewer == true && !new.hasNewer
        if isReset {
            olderRequestedAt = nil
            newerRequestedAt = nil
            lastSeenAt = ""
            hasUserScrolled = false
            setNewCount(0)
            setFar(false)
            hover(nil)
            card.close()
            readers.close()
            picker.cancel()
        } else {
            if old?.isLoadingOlder == true, !new.isLoadingOlder {
                // It ended. If it brought nothing, the next scroll may try again.
                olderRequestedAt = nil
            }
            if old?.isLoadingNewer == true, !new.isLoadingNewer {
                newerRequestedAt = nil
            }
            if reachedPresent {
                // Rows visible while detached were skipped by `didSee`; let `reportSeen` report them now.
                lastSeenAt = ""
            }
        }
        if needsMeasuring { forgetHeights() }
        let hasNewRows = isReset || old?.items != new.items || old?.firstUnreadID != new.firstUnreadID || old?.timeZone != new.timeZone
        if hasNewRows {
            let rows = TranscriptRow.rows(for: new.items, in: new.timeZone, firstUnreadID: new.firstUnreadID)
            if isReset { reset(to: rows) } else { apply(rows, wasDetached: old?.hasNewer == true || new.hasNewer, shouldJump: shouldJump) }
        } else if shouldJump {
            position = .bottom(slack: 0)
            settle()
        } else if needsMeasuring {
            settle()
        }
        if pendingReveal != nil || (previewChanged && !hasNewRows) { settle() } else if !isReset, !hasNewRows { afterMove() }
        else if reachedPresent { reportSeen() }
        if rows.isEmpty { hover(nil) }
    }

    private static func changedPreviewURLs(from old: [String: LinkPreview?], to new: [String: LinkPreview?]) -> Set<String> {
        var changed: Set<String> = []
        for (url, entry) in new where old[url] != .some(entry) { changed.insert(url) }
        for (url, entry) in old where new[url] != .some(entry) { changed.insert(url) }
        return changed
    }

    private func reset(to new: [TranscriptRow]) {
        heights = [:]
        reported = [:]
        setRows(new)
        updating {
            table.reloadData()
            noteAllHeights()
        }
        openAtStart()
        settle()
    }

    private func openAtStart() {
        if indexes["unread"] != nil {
            position = .rows([Anchor(id: "unread", offset: Self.inset, height: -1)])
        } else {
            position = .bottom(slack: 0)
        }
    }

    private func apply(_ new: [TranscriptRow], wasDetached: Bool = false, shouldJump: Bool = false) {
        let old = rows, oldIndexes = indexes
        // Capture current visible anchors before inserting newer history pages so the viewport does not jump down.
        let visibleAnchors = wasDetached ? currentVisibleAnchors() : nil
        let changes = new.map(\.id).difference(from: old.map(\.id))
        var removed = IndexSet(), inserted = IndexSet()
        for change in changes {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        setRows(new)
        updating {
            if !changes.isEmpty {
                table.beginUpdates()
                table.removeRows(at: removed)
                table.insertRows(at: inserted)
                table.endUpdates()
                noteAllHeights()
            }
            for (index, row) in new.enumerated() {
                guard let oldIndex = oldIndexes[row.id], old[oldIndex] != row, !inserted.contains(index) else { continue }
                heights[row.id]?.isExact = false
                guard let cell = cell(at: index) else { continue }
                if let before = old[oldIndex].item?.message, let after = row.item?.message { mark(before, after) }
                cell.show(row)
                if old[oldIndex].item?.message.isThread != true { announceThread(row) }
            }
            for index in removed where indexes[old[index].id] == nil { heights[old[index].id] = nil }
        }

        let lastOld = old.last(where: { $0.item != nil }).flatMap { indexes[$0.id] } ?? -1
        let arrived = inserted.filter { $0 > lastOld }.compactMap { new[$0].item }
        let isOwnSend = arrived.contains {
            $0.message.authorID == model.currentUserID && ($0.state != .sent || $0.id != $0.message.id)
        }
        if isOwnSend || shouldJump {
            position = .bottom(slack: 0)
        } else if wasDetached {
            if !arrived.isEmpty, let visibleAnchors, !visibleAnchors.isEmpty {
                position = .rows(visibleAnchors)
            }
        } else if case .bottom = position {
            if !arrived.isEmpty { position = .bottom(slack: 0) }
        } else {
            setNewCount(newCount + arrived.count { $0.message.authorID != model.currentUserID })
        }
        // The unread position can come a moment after the messages.
        if !hasUserScrolled, arrived.isEmpty, oldIndexes["unread"] == nil, indexes["unread"] != nil { openAtStart() }
        settle(prefersUnchangedRows: !inserted.isEmpty || !removed.isEmpty)
    }

    private func currentVisibleAnchors() -> [Anchor] {
        let visible = scrollView.contentView.bounds
        let range = table.rows(in: visible)
        let anchors = (range.location..<min(NSMaxRange(range), rows.count)).map { index in
            let rect = table.rect(ofRow: index)
            return Anchor(id: rows[index].id, offset: rect.minY - visible.minY, height: rect.height)
        }
        let messages = anchors.filter { $0.id.hasPrefix("message") }
        return messages.isEmpty ? anchors : messages
    }

    /// Only a row that is on screen gets here, so nothing moves on load or when a row scrolls into view.
    private func mark(_ old: Message, _ new: Message) {
        let moving = Self.movingChips(from: old, to: new)
        guard !moving.isEmpty else { return }
        if model.keyedReaction == new.id { return model.keyedReaction = nil }
        model.movingChips.formUnion(moving)
        Task { [model] in
            try? await Task.sleep(for: .seconds(0.3))
            model.movingChips.subtract(moving)
        }
    }

    /// New reactions and those with another count.
    static func movingChips(from old: Message, to new: Message) -> Set<String> {
        guard old.id == new.id else { return [] }
        let counts = Dictionary(old.reactions.map { ($0.key, $0.userIDs.count) }) { first, _ in first }
        return Set(new.reactions.filter { counts[$0.key] != $0.userIDs.count }.map { TranscriptModel.chip(new.id, $0.key) })
    }

    private func setRows(_ new: [TranscriptRow]) {
        rows = new
        indexes = Dictionary(uniqueKeysWithValues: new.enumerated().map { ($1.id, $0) })
    }

    /// Puts the message of `pendingReveal` in the middle, or its top at the top when it is higher than the view.
    private func reveal() {
        guard let id = pendingReveal else { return }
        pendingReveal = nil
        guard let index = rows.firstIndex(where: { $0.item?.message.id == id }) else { return }
        measure([index])
        let row = rows[index].id
        let offset = max(Self.inset, (viewportHeight - (heights[row]?.value ?? 0)) / 2)
        position = .rows([Anchor(id: row, offset: offset.rounded(), height: -1)])
        hasUserScrolled = true
        flashTask?.cancel()
        // Not now: SwiftUI can be in the middle of an update.
        flashTask = Task { [model] in
            model.flashedID = row
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { model.flashedID = nil }
        }
    }

    private func jumpToNewest() {
        position = .bottom(slack: 0)
        settle()
    }

    // MARK: Position

    private var contentHeight: CGFloat { rows.isEmpty ? 0 : table.rect(ofRow: rows.count - 1).maxY }

    /// Scroll origin with the newest message at the bottom. Negative when the messages do not fill the view.
    private var lowestOrigin: CGFloat { contentHeight + Self.inset - scrollView.contentView.bounds.height }

    /// Measures what can be seen and puts the reader back where `position` says.
    private func settle(prefersUnchangedRows: Bool = false) {
        guard width > 0, viewportHeight > 0, !rows.isEmpty else { return }
        updating {
            reveal()
            // Exact heights can bring other rows into view, so go again until all of them are exact.
            for _ in 0..<12 {
                restorePosition(prefersUnchangedRows: prefersUnchangedRows)
                let stale = nearbyRows().filter { heights[rows[$0].id]?.isExact != true }
                if stale.isEmpty { break }
                measure(stale)
            }
            restorePosition(prefersUnchangedRows: prefersUnchangedRows)
        }
        if hasResizedDuringUpdate {
            hasResizedDuringUpdate = false
            return settle(prefersUnchangedRows: prefersUnchangedRows)
        }
        rememberPosition(isOurs: true)
        afterMove()
        measureWhenIdle()
    }

    private func restorePosition(prefersUnchangedRows: Bool) {
        table.tile()
        let lowest = lowestOrigin
        var target = lowest
        switch position {
        case .bottom(let slack): target -= slack
        case .rows(let anchors):
            if let origin = origin(for: anchors, prefersUnchangedRows: prefersUnchangedRows) { target = origin }
        }
        target = min(max(target, -Self.inset), lowest)
        if abs(target - scrollView.contentView.bounds.minY) > 0.01 {
            card.close()
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: target))
        }
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func origin(for anchors: [Anchor], prefersUnchangedRows: Bool) -> CGFloat? {
        let present = anchors.compactMap { anchor in
            indexes[anchor.id].map { (anchor, table.rect(ofRow: $0)) }
        }
        let unchanged = present.first { $0.0.height == $0.1.height }
        // A row whose top is in view keeps its top, so opening a code block grows down. When rows came or went,
        // the first row may only have lost its header, and the text below it is what must stay.
        let steady = prefersUnchangedRows ? unchanged : present.first { $0.0.height == $0.1.height || $0.0.offset >= 0 }
        guard let (anchor, rect) = steady ?? unchanged ?? present.first else { return nil }
        return rect.minY - anchor.offset
    }

    /// `isOurs` is true when we did the scrolling. Then "at the bottom" is still what was asked for,
    /// and reading it back would only collect rounding.
    private func rememberPosition(isOurs: Bool = false) {
        if isOurs, case .bottom = position {
            setFar(false)
            return setNewCount(0)
        }
        let visible = scrollView.contentView.bounds
        let distance = lowestOrigin - visible.minY
        setFar(distance > viewportHeight * 1.5)
        guard distance > Self.followDistance else {
            position = .bottom(slack: max(0, distance))
            setNewCount(0)
            return
        }
        let range = table.rows(in: visible)
        let anchors = (range.location..<NSMaxRange(range)).map { index in
            let rect = table.rect(ofRow: index)
            return Anchor(id: rows[index].id, offset: rect.minY - visible.minY, height: rect.height)
        }
        // Dividers move when a page is added above them, so they are the last choice.
        let messages = anchors.filter { $0.id.hasPrefix("message") }
        position = .rows(messages.isEmpty ? anchors : messages)
    }

    // MARK: Heights

    private func nearbyRows() -> Range<Int> {
        let margin = viewportHeight * 0.75
        let range = table.rows(in: scrollView.contentView.bounds.insetBy(dx: 0, dy: -margin))
        return range.location..<min(NSMaxRange(range), rows.count)
    }

    private func measure(_ stale: some Sequence<Int>, until deadline: ContinuousClock.Instant? = nil) {
        var changed = IndexSet()
        for index in stale {
            let row = rows[index]
            let height = measureHeight(row, width: width, with: sizer)
            if heights[row.id]?.value != height { changed.insert(index) }
            heights[row.id] = Height(value: height, isExact: true)
            if let deadline, deadline <= .now { break }
        }
        noteHeights(changed)
    }

    private func measureHeight(_ row: TranscriptRow, width: CGFloat, with host: NSHostingController<RowRoot>) -> CGFloat {
        host.rootView = RowRoot(row: row, model: model, report: nil)
        return max(1, host.sizeThatFits(in: NSSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up))
    }

    /// The table asks for heights lazily and guesses until then, which would move rows behind our back.
    private func noteAllHeights() { table.noteHeightOfRows(withIndexesChanged: IndexSet(rows.indices)) }

    private func noteHeights(_ changed: IndexSet) {
        guard !changed.isEmpty else { return }
        table.noteHeightOfRows(withIndexesChanged: changed)
    }

    private func forgetHeights() {
        for id in heights.keys { heights[id]?.isExact = false }
    }

    private func invalidateHeights(for messageIDs: Set<String>) {
        var didInvalidate = false
        for id in messageIDs {
            let key = "message \(id)"
            if heights[key] != nil {
                heights[key]?.isExact = false
                didInvalidate = true
            }
        }
        if didInvalidate { measureWhenIdle() }
    }

    private func measureWhenIdle() {
        guard idleTask == nil, rows.contains(where: { heights[$0.id]?.isExact != true }) else { return }
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
                guard let self, measureSlice() else { break }
            }
            self?.idleTask = nil
        }
    }

    /// Returns whether there is more to do.
    private func measureSlice() -> Bool {
        guard !scrollView.inLiveResize else { return true }
        let near = nearbyRows()
        let order = [Array((0..<near.lowerBound).reversed()), Array(near.lowerBound..<rows.count)].joined()
        let stale = order.filter { heights[rows[$0].id]?.isExact != true }
        guard !stale.isEmpty else { return false }
        updating {
            measure(stale, until: .now + .milliseconds(5))
            restorePosition(prefersUnchangedRows: false)
        }
        rememberPosition(isOurs: true)
        return true
    }

    /// A row on screen says it is not as high as we thought: an image came, or the reader opened something.
    fileprivate func report(_ id: String, _ size: CGSize) {
        let height = max(1, size.height.rounded(.up))
        guard abs(size.width - width) < 0.5, let known = heights[id], known.value != height else {
            reported[id] = nil
            return
        }
        reported[id] = height
        if known.isExact { corrections += 1 }
        // Not now: SwiftUI is in the middle of its own layout.
        DispatchQueue.main.async { [weak self] in self?.applyReports() }
    }

    private func applyReports() {
        guard !reported.isEmpty else { return }
        var changed = IndexSet()
        for (id, height) in reported {
            guard let index = indexes[id] else { continue }
            heights[id] = Height(value: height, isExact: true)
            changed.insert(index)
        }
        reported = [:]
        updating { noteHeights(changed) }
        settle()
    }

    /// AppKit animates row changes, and tells us about our own scrolling, unless we stop it.
    private func updating(_ change: () -> Void) {
        let wasUpdating = isUpdating
        isUpdating = true
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        change()
        NSAnimationContext.endGrouping()
        isUpdating = wasUpdating
    }

    // MARK: Scrolling and resizing

    @objc private func boundsChanged() {
        let size = scrollView.contentView.bounds.size
        guard !isUpdating, size.width == width, size.height == viewportHeight else { return }
        hasUserScrolled = true
        card.close()
        readers.close()
        rememberPosition()
        if nearbyRows().contains(where: { heights[rows[$0].id]?.isExact != true }) { settle() } else { afterMove() }
    }

    @objc private func frameChanged() {
        let size = scrollView.contentView.bounds.size
        guard size.width != width || size.height != viewportHeight else { return }
        if size.width != width {
            width = size.width
            table.tableColumns[0].width = width
            forgetHeights()
        }
        viewportHeight = size.height
        // A scroller that comes or goes changes the width in the middle of our own work.
        if isUpdating { hasResizedDuringUpdate = true } else { settle() }
    }

    @objc private func windowBecameKey(_ notification: Notification) {
        if notification.object as? NSWindow === scrollView.window { reportSeen() }
    }

    @objc private func windowResignedKey(_ notification: Notification) {
        if notification.object as? NSWindow === scrollView.window { card.close() }
    }

    private func afterMove() {
        guard viewportHeight > 0, !rows.isEmpty else { return }
        placeToolbar()
        // Later, because this can run inside a SwiftUI update: a hit test there asks the window that is being updated,
        // and never comes back.
        if !isHoverDue {
            isHoverDue = true
            DispatchQueue.main.async { [weak self] in
                self?.isHoverDue = false
                self?.updateHover()
            }
        }
        reportSeen()
        loadOlderIfNeeded()
        loadNewerIfNeeded()
    }

    private func loadOlderIfNeeded() {
        guard let view, view.hasOlder, !view.isLoadingOlder, let oldest = view.items.first?.id, olderRequestedAt != oldest,
              scrollView.contentView.bounds.minY < max(400, viewportHeight * 0.75)
        else { return }
        olderRequestedAt = oldest
        // Later, because this can run inside a SwiftUI update.
        DispatchQueue.main.async { view.actions.loadOlder() }
    }

    private func loadNewerIfNeeded() {
        guard let view, view.hasNewer, !view.isLoadingNewer, let newest = view.items.last?.id, newerRequestedAt != newest,
              lowestOrigin - scrollView.contentView.bounds.minY < max(400, viewportHeight * 0.75)
        else { return }
        newerRequestedAt = newest
        // Later, because this can run inside a SwiftUI update.
        DispatchQueue.main.async { view.actions.loadNewer() }
    }

    func reportSeen() {
        guard let view, isActive() else { return }
        let visible = scrollView.contentView.bounds
        let range = table.rows(in: visible)
        for index in (range.location..<min(NSMaxRange(range), rows.count)).reversed() {
            guard let item = rows[index].item, item.state == .sent else { continue }
            let rect = table.rect(ofRow: index)
            // A sliver at the bottom edge does not count. A message higher than the view does.
            guard min(rect.height, 40) <= visible.maxY - rect.minY else { continue }
            guard item.message.createdAt > lastSeenAt else { return }
            lastSeenAt = item.message.createdAt
            DispatchQueue.main.async { view.actions.didSee(item.message) }
            return
        }
    }

    private func setNewCount(_ count: Int) {
        guard count != newCount else { return }
        newCount = count
        DispatchQueue.main.async { [weak self] in
            guard let self, model.newCount != newCount else { return }
            model.newCount = newCount
        }
    }

    private func setFar(_ far: Bool) {
        guard far != isFar else { return }
        isFar = far
        DispatchQueue.main.async { [weak self] in
            guard let self, model.isFarFromNewest != isFar else { return }
            model.isFarFromNewest = isFar
        }
    }

    // MARK: Hover

    /// The table tracks the pointer, not the rows: rows that scroll under a still pointer get no events.
    func updateHover() {
        // First, so that the toolbar is where the row is now.
        placeToolbar()
        guard openMenu == nil else { return }
        var id: String?
        var under: [NSView] = []
        if let point = pointerLocation() {
            // The part of the toolbar above its row still belongs to that row.
            if !toolbar.isHidden, toolbar.frame.contains(point) {
                hover(parts: [])
                return card.hover(nil)
            }
            let index = table.row(at: table.convert(point, from: scrollView))
            if rows.indices.contains(index), let kind = rows[index].item?.message.kind, kind != .system {
                id = rows[index].id
                under = anchors(at: point, row: index)
            }
        }
        hover(id)
        hover(parts: Set(under.compactMap { ($0 as? PartAnchorView)?.part }.filter { !$0.isEmpty }))
        card.hover(under.lazy.compactMap { $0 as? ChipAnchorView }.first)
    }

    /// The parts and the reaction chip at a point of the scroll view, if nothing lies over the row there.
    private func anchors(at point: NSPoint, row index: Int) -> [NSView] {
        guard let cell = cell(at: index), let content = scrollView.window?.contentView,
              let hit = content.hitTest(content.superview?.convert(scrollView.convert(point, to: nil), from: nil) ?? point),
              hit.isDescendant(of: cell)
        else { return [] }
        return parts(at: point, in: cell)
    }

    private func parts(at point: NSPoint, in view: NSView) -> [NSView] {
        let isPart = view is ChipAnchorView || view is PartAnchorView || view is AttachmentSourceView
        let own = isPart && view.convert(view.bounds, to: scrollView).contains(point) ? [view] : []
        return own + view.subviews.flatMap { parts(at: point, in: $0) }
    }

    // MARK: Double click

    /// A double click on a message opens its thread, anywhere on its row that has no click of its own. Taken before
    /// the window gets it: AppKit gives the second click to the view that had the first, such as the selectable text,
    /// and does not ask the row. The clicks after the second are taken too, and do nothing.
    private func takeDoubleClick(_ event: NSEvent) -> Bool {
        guard event.clickCount > 1, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
              view?.canCreateThread == true,
              // A link has its click already: the first one of the two followed it.
              event.timestamp - model.linkOpenedAt > NSEvent.doubleClickInterval,
              let window = scrollView.window, event.window === window, let content = window.contentView,
              let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
              hit.isDescendant(of: table),
              let cell = sequence(first: hit, next: \.superview).lazy.compactMap({ $0 as? RowCell }).first,
              let item = cell.row?.item, item.state == .sent, item.message.kind != .system,
              parts(at: scrollView.convert(event.locationInWindow, from: nil), in: cell).isEmpty
        else { return false }
        if event.clickCount == 2 { model.actions?.replyInThread(item.message) }
        return true
    }

    private func hover(parts: Set<String>) {
        guard parts != hoveredParts else { return }
        hoveredParts = parts
        // Later, like the row's.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            model.hoveredParts = hoveredParts
        }
    }

    func hover(_ id: String?) {
        let changed = id != hoveredID
        hoveredID = id
        if id == nil { hover(parts: []) }
        placeToolbar()
        // Later, because this can run inside a SwiftUI update.
        if changed { DispatchQueue.main.async { [weak self] in self?.model.hoveredID = self?.hoveredID } }
    }

    /// Straddles the top edge of the hovered row, and stays inside the view.
    private func placeToolbar() {
        guard let hoveredID, let index = indexes[hoveredID], index < table.numberOfRows,
              let item = rows[index].item, item.state == .sent
        else { return toolbar.isHidden = true }
        let row = table.convert(table.rect(ofRow: index), to: scrollView)
        guard row.intersects(scrollView.bounds) else { return toolbar.isHidden = true }
        let canCreate = item.allowsThread(view?.canCreateThread == true)
        let canModify = view?.canModifyMessages == true
        let canEdit: Bool = {
            guard canModify, item.message.authorID == model.currentUserID, case .editable = item.message.editInspection else { return false }
            return true
        }()
        if toolbar.rootView.message != item.message || toolbar.rootView.canCreateThread != canCreate || toolbar.rootView.canModify != canModify {
            toolbar.rootView = HoverToolbar(message: item.message, canCreateThread: canCreate, canModify: canModify, model: model)
        }
        let key = ToolbarKey(canCreate: canCreate, canEdit: canEdit)
        let size = toolbarSizes[key] ?? toolbar.fittingSize
        toolbarSizes[key] = size
        let y = min(max(row.minY - size.height / 2, 0), scrollView.bounds.height - size.height)
        let frame = NSRect(x: scrollView.contentView.frame.maxX - 16 - size.width, y: y.rounded(), width: size.width, height: size.height)
        if toolbar.frame != frame { toolbar.frame = frame }
        toolbar.isHidden = false
    }

    /// By id, and looked up again at the pick: by then the row can be elsewhere, changed or deleted.
    private func pickReaction(for messageID: String, at button: CGRect) {
        picker.frame = toolbar.convert(button, to: scrollView)
        picker.open { [weak self] emoji in
            guard let self, let item = rows.lazy.compactMap(\.item).first(where: { $0.message.id == messageID }),
                  item.state == .sent else { return }
            model.react(item.message, emoji)
        }
    }

    @objc private func menuOpened(_ notification: Notification) {
        if openMenu == nil { openMenu = notification.object as? NSMenu }
        card.close()
    }

    @objc private func menuClosed(_ notification: Notification) {
        guard notification.object as? NSMenu === openMenu else { return }
        openMenu = nil
        // Later: the chosen item has not run yet.
        DispatchQueue.main.async { [weak self] in self?.updateHover() }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow index: Int) -> CGFloat {
        guard rows.indices.contains(index) else { return 1 }
        let row = rows[index]
        if let height = heights[row.id] { return height.value }
        let estimate = Self.estimate(row, width: width, linkPreviews: model.linkPreviews, siteURL: model.siteURL)
        heights[row.id] = Height(value: estimate, isExact: false)
        return estimate
    }

    private static func estimate(
        _ row: TranscriptRow, width: CGFloat, linkPreviews: [String: LinkPreview?], siteURL: URL?
    ) -> CGFloat {
        guard case .message(let item, _, let isFirst) = row.content else { return 36 }
        let lines = max(1, CGFloat(item.message.plainText.utf16.count) * 7 / max(width - 98, 100)).rounded(.up)
        let image = item.message.kind == .image ? RemoteImage.box(for: item.message.imageSize).height : 0
        let previewHeight: CGFloat = {
            guard let raw = item.message.previewLink(siteURL: siteURL),
                  let entry = linkPreviews[raw], let data = entry, data.isDisplayable
            else { return 0 }
            return LinkPreviewMetrics.estimatedHeight(for: data, width: max(width - 98, 120), siteURL: siteURL) + 4
        }()
        let extras: CGFloat = (item.message.reactions.isEmpty ? 0 : 29) + (item.message.isThread ? 32 : 0)
        return (isFirst ? 39 : 16) + min(lines, 400) * 21 + image + previewHeight + extras
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        guard rows.indices.contains(index) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("row")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? RowCell ?? RowCell(controller: self, model: model)
        cell.identifier = identifier
        cell.show(rows[index])
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    private func cell(at index: Int) -> RowCell? {
        table.view(atColumn: 0, row: index, makeIfNecessary: false) as? RowCell
    }

    /// Once each time a row with a thread comes on screen. Measuring copies never get here.
    private func announceThread(_ row: TranscriptRow) {
        guard let message = row.item?.message, message.isThread, let actions = model.actions else { return }
        // Later, because this can run inside a SwiftUI update.
        DispatchQueue.main.async { actions.threadAppeared(message.id) }
    }

    private func announcePoll(_ row: TranscriptRow) {
        guard let message = row.item?.message, message.kind == .poll, let actions = model.actions else { return }
        DispatchQueue.main.async { actions.pollAppeared(message.id) }
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow index: Int) {
        if rows.indices.contains(index) {
            announceThread(rows[index])
            announcePoll(rows[index])
        }
    }

    // MARK: Menu

    fileprivate func menu(for row: TranscriptRow) -> NSMenu? {
        guard let item = row.item, item.message.kind != .system, let actions = model.actions else { return nil }
        let message = item.message
        var reply: [NSMenuItem] = [], poll: [NSMenuItem] = [], copy: [NSMenuItem] = [], mark: [NSMenuItem] = []
        var open: [NSMenuItem] = [], own: [NSMenuItem] = []
        if let responder = table.window?.firstResponder as? NSView, responder !== table, responder.isDescendant(of: table) {
            copy.append(NSMenuItem(title: "Copy Selection", action: #selector(NSText.copy(_:)), keyEquivalent: ""))
        }
        if message.hasText {
            copy.append(MenuAction.item("Copy Text", symbol: "doc.on.doc") { message.copyText() })
        }
        if message.firstPreviewableLink(siteURL: model.siteURL) != nil {
            let siteURL = model.siteURL
            copy.append(MenuAction.item("Copy Link", symbol: "link") { message.copyLink(siteURL: siteURL) })
        }
        switch item.state {
        case .sending: break
        case .failed:
            own.append(MenuAction.item("Retry", symbol: "arrow.clockwise") { actions.retry(item) })
            own.append(MenuAction.item("Discard", symbol: "trash") { actions.discard(item) })
        case .sent:
            reply.append(MenuAction.item("Reply", symbol: "arrowshape.turn.up.left") { actions.reply(message) })
            if item.allowsThread(view?.canCreateThread == true) {
                reply.append(MenuAction.item("Reply in Thread", symbol: "text.bubble") { actions.replyInThread(message) })
            }
            if message.isThread {
                reply.append(MenuAction.item("View Thread", symbol: "bubble.left.and.bubble.right") { actions.openThread(message) })
            }
            if message.kind == .poll {
                if actions.canRetractVote(message) {
                    poll.append(MenuAction.item("Retract Vote", symbol: "arrow.uturn.backward") { actions.retractVote(message) })
                }
                if actions.canClosePoll(message) {
                    poll.append(MenuAction.item("Close Poll…", symbol: "xmark.circle") { actions.closePoll(message) })
                }
            }
            for command in model.commands(for: message) {
                let item = MenuAction.item(command.title, symbol: command.symbol) { [model] in model.run(command, on: message) }
                if command == .remind {
                    let presets = ReminderPreset.offered().map { preset in
                        MenuAction.item(preset.title, symbol: nil) { actions.remind(message, preset) }
                    }
                    item.title = "Choose Date and Time…"
                    item.image = nil
                    let submenu = NSMenu()
                    submenu.items = presets + [.separator(), item]
                    let parent = NSMenuItem(title: "Remind Me", action: nil, keyEquivalent: "")
                    parent.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
                    parent.submenu = submenu
                    mark.append(parent)
                } else if command == .copyLink {
                    copy.append(item)
                } else {
                    mark.append(item)
                }
            }
            if message.authorID == model.currentUserID, message.firstPreviewableLink(siteURL: model.siteURL) != nil,
               let toggle = actions.setLinkPreviewHidden,
               message.hideLinkPreview || model.preview(for: message) != nil {
                let hide = !message.hideLinkPreview
                open.append(MenuAction.item(hide ? "Remove Preview" : "Show Preview", symbol: hide ? "eye.slash" : "link") {
                    toggle(hide, message)
                })
            }
            open.append(MenuAction.item("Open in Browser", symbol: "safari") { actions.openInBrowser(message) })
            if message.authorID == model.currentUserID, model.canModifyMessages {
                switch message.editInspection {
                case .editable:
                    own.append(MenuAction.item("Edit", symbol: "pencil") { actions.edit(message) })
                case .webOnly:
                    own.append(MenuAction.item("Edit on the Web…", symbol: "safari") { actions.openInBrowser(message) })
                case .unavailable:
                    break
                }
                let deleteItem = MenuAction.item("Delete…", symbol: "trash") { actions.delete(message) }
                deleteItem.attributedTitle = NSAttributedString(string: "Delete…", attributes: [.foregroundColor: NSColor.systemRed])
                own.append(deleteItem)
            }
        }
        let card = CardCommand.list(for: message, hovered: model.hoveredParts).map { MenuAction.item($0.title, symbol: $0.symbol, run: $0.run) }
        let menu = NSMenu()
        for group in [reply, poll, card, copy, mark, open, own] where !group.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            group.forEach(menu.addItem)
        }
        return menu
    }

    // MARK: Readers

    /// Above the row, where the pointer chose it from, as far as that is over the message.
    private func openReaders(of message: Message) {
        guard let index = rows.firstIndex(where: { $0.item?.message.id == message.id }), let window = table.window,
              let actions = model.actions else { return }
        let row = table.rect(ofRow: index).intersection(table.visibleRect)
        guard !row.isEmpty else { return }
        let pointer = table.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let place = NSRect(x: min(max(pointer.x, row.minX + 60), row.maxX - 30), y: row.minY, width: 1, height: min(row.height, 40))
        presentReaders(ReadersCard(model: model) { try await actions.readers(message) }, place)
    }
}

/// A menu item keeps its target weakly, so the item also holds this as its represented object.
private final class MenuAction: NSObject {
    private let run: () -> Void
    init(run: @escaping () -> Void) { self.run = run }
    @objc func choose() { run() }

    static func item(_ title: String, symbol: String?, run: @escaping () -> Void) -> NSMenuItem {
        let action = MenuAction(run: run)
        let item = NSMenuItem(title: title, action: #selector(choose), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        return item
    }
}

// MARK: - Views

private struct RowRoot: View {
    let row: TranscriptRow?
    let model: TranscriptModel
    /// Nil when this copy only measures.
    let report: ((String, CGSize) -> Void)?

    var body: some View {
        if let row {
            let content = RowView(row: row, model: model)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
            if let report {
                content
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { report(row.id, $0) }
                    .frame(maxHeight: .infinity, alignment: .top)
                    // A reused cell must not keep the state of the message it showed before.
                    .id(row.id)
            } else {
                content
            }
        }
    }
}

final class RowHostingView<Content: View>: NSHostingView<Content> {
    var allowsFirstMouse = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { allowsFirstMouse || super.acceptsFirstMouse(for: event) }
}

final class RowCell: NSView {
    private let host: RowHostingView<RowRoot>
    private weak var controller: TranscriptController?
    private let model: TranscriptModel
    private(set) var row: TranscriptRow?
    private weak var wheelTarget: NSScrollView?
    private var waitingWheelEvents: [NSEvent] = []
    #if DEBUG
    var wheelTargetForChecks: NSScrollView? { wheelTarget }
    #endif

    init(controller: TranscriptController, model: TranscriptModel) {
        self.controller = controller
        self.model = model
        host = RowHostingView(rootView: RowRoot(row: nil, model: model, report: nil))
        super.init(frame: .zero)
        // The table gives the size. Without this the hosting view adds constraints that fight it.
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.autoresizingMask = [.width, .height]
        host.frame = bounds
        addSubview(host)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    /// A click while the window is behind votes on a poll on the first try without firing links/reactions elsewhere.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { row?.item?.message.kind == .poll || super.acceptsFirstMouse(for: event) }

    func show(_ row: TranscriptRow) {
        guard row != self.row else { return }
        self.row = row
        host.allowsFirstMouse = row.item?.message.kind == .poll
        host.rootView = RowRoot(row: row, model: model) { [weak controller] id, size in controller?.report(id, size) }
    }

    /// Two kinds of events must not go to the content. Selectable text has its own menu, which would hide ours,
    /// and a wide code block would swallow the wheel and stop the transcript.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit != nil, let event = NSApp.currentEvent else { return hit }
        return switch event.type {
        case .rightMouseDown, .scrollWheel: self
        case .leftMouseDown where event.modifierFlags.contains(.control): self
        default: hit
        }
    }

    /// Sends a sideways gesture to the code block or table under the pointer, and all others to the transcript.
    /// A trackpad gesture starts without a direction, so its first events wait until there is one.
    override func scrollWheel(with event: NSEvent) {
        let isGesture = !event.phase.isEmpty || !event.momentumPhase.isEmpty
        if !isGesture || event.phase == .mayBegin || event.phase == .began {
            if event.phase != .began { waitingWheelEvents = [] }
            wheelTarget = nil
        }
        waitingWheelEvents.append(event)
        if wheelTarget == nil {
            let sideways = abs(event.scrollingDeltaX), upright = abs(event.scrollingDeltaY)
            let isOver = event.phase == .ended || event.phase == .cancelled
            guard sideways > 0 || upright > 0 || isOver else { return }
            wheelTarget = (sideways > upright ? sidewaysScrollView(under: event) : nil) ?? enclosingScrollView
        }
        for waiting in waitingWheelEvents { wheelTarget?.scrollWheel(with: waiting) }
        waitingWheelEvents = []
    }

    private func sidewaysScrollView(under event: NSEvent) -> NSScrollView? {
        let hit = host.hitTest(convert(event.locationInWindow, from: nil))
        let scrollView = hit as? NSScrollView ?? hit?.enclosingScrollView
        return scrollView === enclosingScrollView ? nil : scrollView
    }

    override func menu(for event: NSEvent) -> NSMenu? { row.flatMap { controller?.menu(for: $0) } }
}

final class TranscriptNSTableView: NSTableView {
    /// Clicks go straight to the content: text selection, buttons, links.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
}

final class TranscriptClipView: NSClipView {
    var lowestOrigin: () -> CGFloat = { 0 }

    /// Messages that do not fill the view sit at the bottom.
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposed)
        let lowest = lowestOrigin()
        if lowest < -contentInsets.top { bounds.origin.y = lowest }
        return bounds
    }
}

final class TranscriptScrollView: NSScrollView {
    var pointerMoved: () -> Void = {}
    private(set) var isPointerInside = false
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { setPointer(inside: true) }
    override func mouseMoved(with event: NSEvent) { setPointer(inside: true) }
    override func mouseExited(with event: NSEvent) { setPointer(inside: false) }

    private func setPointer(inside: Bool) {
        isPointerInside = inside
        pointerMoved()
    }
}
