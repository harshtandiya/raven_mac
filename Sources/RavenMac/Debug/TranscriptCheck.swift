#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// Headless check of the transcript: scroll behaviour in numbers, and pictures in light and dark.
/// The window is never on screen. Call `await TranscriptCheck.run(snapshots:)` from a debug entry point;
/// it returns the number of failed checks.
enum TranscriptCheck {
    static func run(snapshots folder: URL) async -> Int {
        let check = Run(folder: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        check.rowsAndDates()
        check.groupingRule()
        check.avatarColors()
        await check.hostileMessages()
        await check.openingAndShortContent()
        await check.prepending()
        await check.arrivals()
        await check.changingHeights()
        await check.openingCode()
        await check.resizing()
        await check.callbacks()
        await check.pointer()
        await check.hoverToolbar()
        await check.threadLines()
        await check.creatingThreads()
        await check.revealing()
        await check.jumpButton()
        check.copying()
        await check.reusedSizer()
        await check.manyRows()
        await check.pictures()
        print(check.failures == 0 ? "ALL PASSED" : "\(check.failures) FAILED")
        return check.failures
    }
}

@Observable
private final class Stage {
    var channelID = "general"
    var items: [TranscriptItem] = []
    var users = Sample.users
    var hasOlder = false
    var isLoadingOlder = false
    var firstUnreadID: String?
    var threads: [String: ThreadSummary] = [:]
    var onlineIDs: Set<String> = []
    var canCreateThread = false
    var openThreadID: String?
    var reveal: (id: String, count: Int)?
    @ObservationIgnored var appeared: [String] = []
    @ObservationIgnored var created: [String] = []
    @ObservationIgnored var olderCalls = 0
    @ObservationIgnored var seen: [String] = []
    @ObservationIgnored var replies: [String] = []
    @ObservationIgnored var imageDelay = Duration.zero
}

private struct StageView: View {
    let stage: Stage

    var body: some View {
        TranscriptView(
            channelID: stage.channelID, items: stage.items, users: stage.users, channelNames: ["random": "random"],
            currentUserID: "me", timeZone: TimeZone(identifier: "Asia/Kolkata")!, hasOlder: stage.hasOlder,
            isLoadingOlder: stage.isLoadingOlder, firstUnreadID: stage.firstUnreadID, threads: stage.threads,
            onlineIDs: stage.onlineIDs, canCreateThread: stage.canCreateThread, openThreadID: stage.openThreadID,
            reveal: stage.reveal,
            actions: TranscriptActions(
                loadOlder: { stage.olderCalls += 1 }, didSee: { stage.seen.append($0.id) }, retry: { _ in }, discard: { _ in },
                reply: { stage.replies.append($0.id) }, react: { _, _ in }, openThread: { _ in }, openChannel: { _ in },
                openInBrowser: { _ in },
                loadData: { path in
                    try await Task.sleep(for: stage.imageDelay)
                    return try Sample.image(path)
                },
                replyInThread: { stage.created.append($0.id) }, threadAppeared: { stage.appeared.append($0) }
            )
        )
    }
}

/// One window with a transcript in it.
private final class Theater {
    let stage = Stage()
    let window: NSWindow
    var isKey = false
    let menuStandIn = NSMenu()

    init(
        size: CGSize = CGSize(width: 720, height: 600), items: [TranscriptItem], unread: String? = nil, dark: Bool = false,
        reveal: (id: String, count: Int)? = nil, configure: (Stage) -> Void = { _ in }
    ) {
        stage.items = items
        stage.firstUnreadID = unread
        stage.reveal = reveal
        configure(stage)
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: StageView(stage: stage))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: size)
        window.contentView = host
        layout()
        controller.isActive = { [weak self] in self?.isKey == true }
    }

    var controller: TranscriptController { table.delegate as! TranscriptController }
    var table: NSTableView { Self.find(NSTableView.self, in: window.contentView!)! }
    var clip: NSClipView { table.enclosingScrollView!.contentView }
    var bottomGap: CGFloat { clip.bounds.maxY - table.rect(ofRow: table.numberOfRows - 1).maxY }

    static func find<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> Kind? {
        if let view = view as? Kind { return view }
        for child in view.subviews { if let found = find(kind, in: child) { return found } }
        return nil
    }

    func layout() {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }

    /// Lets SwiftUI, the image loads and the idle measuring run.
    func rest(_ rounds: Int = 6) async {
        for _ in 0..<rounds {
            layout()
            try? await Task.sleep(for: .milliseconds(12))
        }
        layout()
    }

    func edges(of itemID: String) -> (top: CGFloat, bottom: CGFloat) {
        guard let index = controller.rows.firstIndex(where: { $0.item?.id == itemID }) else { return (.nan, .nan) }
        let rect = table.rect(ofRow: index)
        return (rect.minY - clip.bounds.minY, rect.maxY - clip.bounds.minY)
    }

    /// The first message whose top is in view.
    func firstVisible() -> String {
        let range = table.rows(in: clip.bounds)
        return (range.location..<NSMaxRange(range)).first { controller.rows[$0].item != nil && table.rect(ofRow: $0).minY >= clip.bounds.minY }
            .flatMap { controller.rows[$0].item?.id } ?? ""
    }

    func scroll(by delta: CGFloat) {
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: delta)).origin)
        table.enclosingScrollView!.reflectScrolledClipView(clip)
    }

    func resize(_ size: CGSize) { window.setContentSize(size) }

    func picture(_ url: URL) {
        layout()
        let view = window.contentView!
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return print("no picture for \(url.path)") }
        view.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}

private final class Run {
    let folder: URL
    var failures = 0

    init(folder: URL) { self.folder = folder }

    func expect(_ name: String, _ value: CGFloat, near target: CGFloat = 0, within tolerance: CGFloat = 1) {
        Watchdog.note("the step after the check \"\(name)\"")
        let passed = abs(value - target) <= tolerance
        if !passed { failures += 1 }
        print("\(passed ? "ok  " : "FAIL") \(name): \(String(format: "%.2f", value)) (want \(String(format: "%.0f", target)))")
    }

    func expect<Value: Equatable>(_ name: String, _ value: Value, is target: Value) {
        Watchdog.note("the step after the check \"\(name)\"")
        if value != target { failures += 1 }
        print("\(value == target ? "ok  " : "FAIL") \(name): \(value) (want \(target))")
    }

    // MARK: Checks

    func rowsAndDates() {
        let kolkata = TimeZone(identifier: "Asia/Kolkata")!
        let time = Date(timeIntervalSince1970: 1_798_724_585)
        expect("date with a fraction", ServerDate.parse("2026-12-31 19:13:05.123456", in: kolkata), is: time)
        expect("date without a fraction", ServerDate.parse("2026-12-31 19:13:05", in: kolkata), is: time)
        expect("not a date", ServerDate.parse("soon", in: kolkata) == nil && ServerDate.parse("2026-99-99 99:99:99", in: kolkata) == nil, is: true)

        // 23:50, 23:52, 23:58 and 00:02 in Kolkata are one evening in UTC, and two days in Kolkata.
        let items = [("a", 830), ("b", 832), ("c", 838), ("d", 840)].map { Sample.item($0, "alice", "<p>x</p>", minute: $1) }
        func shape(_ zone: String) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone)!
            return TranscriptRow.rows(for: items + [items[0]], in: kolkata, firstUnreadID: "c", calendar: calendar).map { row in
                switch row.content {
                case .day: "day"
                case .unread: "new"
                case .message(let item, _, let isFirst): isFirst ? item.id.uppercased() : item.id
                }
            }.joined(separator: " ")
        }
        expect("rows in Kolkata", shape("Asia/Kolkata"), is: "day A b new C day D")
        expect("rows in UTC", shape("UTC"), is: "day A b new C d")
        expect("file name", AttachmentRules.safeName("../..\u{202E}/etc:x\u{7}.pdf"), is: "etcx.pdf")
    }

    func groupingRule() {
        let kolkata = TimeZone(identifier: "Asia/Kolkata")!
        func shape(_ items: [TranscriptItem]) -> String {
            TranscriptRow.rows(for: items, in: kolkata, firstUnreadID: nil).compactMap { row in
                guard case .message(let item, _, let isFirst) = row.content else { return nil }
                return isFirst ? item.id.uppercased() : item.id
            }.joined(separator: " ")
        }
        func alice(_ id: String, _ minute: Int) -> TranscriptItem { Sample.item(id, "alice", "<p>x</p>", minute: minute) }
        expect("group: 2 minutes apart, 10 in all", shape([0, 2, 4, 6, 8, 10, 12, 13].enumerated().map { alice("m\($0)", $1) }),
               is: "M0 m1 m2 m3 m4 m5 M6 m7")
        expect("group: more than 2 minutes apart", shape([alice("a", 0), alice("b", 3)]), is: "A B")
        var thread = alice("t", 1)
        thread.message.isThread = true
        expect("group: a thread stands alone", shape([alice("a", 0), thread, alice("b", 2)]), is: "A T B")
        expect("group: another author", shape([alice("a", 0), Sample.item("b", "bob", "<p>x</p>", minute: 1)]), is: "A B")
    }

    func avatarColors() {
        // The web app's colors for these names: amber, cyan, blue, cyan.
        let names = ["Alice Tester", "Bob Builder", "Carol Jones", "Administrator"]
        expect("avatar colors", names.map(Theme.avatarIndex), is: [1, 5, 3, 5])
        expect("avatar colors again", names.map(Theme.avatarIndex), is: [1, 5, 3, 5])
        expect("avatar color of no name and a long one", [Theme.avatarIndex(for: ""), Theme.avatarIndex(for: String(repeating: "ü", count: 5000))]
            .allSatisfy { (0..<7).contains($0) }, is: true)
    }

    func hostileMessages() async {
        for (name, html) in [
            ("20000 empty lines", String(repeating: "<p></p>", count: 20_000) + "<p>x</p>"), ("1 MB of one word", String(repeating: "x", count: 1_000_000)),
            ("5000 list items", "<ul>" + String(repeating: "<li>x</li>", count: 5000)), ("nested quotes", String(repeating: "<blockquote>x", count: 9000)),
            ("a wide table", "<table>" + String(repeating: "<td>x</td>", count: 9000)), ("a line of code", "<pre>" + String(repeating: "x", count: 500_000)),
            ("5000 styles", String(repeating: "<b>x</b><i>y</i>", count: 5000)),
        ] {
            var theater: Theater!
            let time = ContinuousClock().measure { theater = Theater(items: [Sample.item("h", "bob", html, minute: 1)]) }
            await theater.rest(3)
            let height = theater.table.rect(ofRow: 1).height
            expect("hostile, \(name): height \(Int(height)), \(time)", height < 20_000 && time < .seconds(2), is: true)
        }
    }

    func openingAndShortContent() async {
        let theater = Theater(items: Sample.many(60))
        expect("open: gap under the last row, first layout", theater.bottomGap, near: 10)
        await theater.rest()
        expect("open: gap under the last row, after idle", theater.bottomGap, near: 10)

        let items = Sample.many(80)
        let unread = Theater(items: items, unread: items[40].id)
        await unread.rest()
        let divider = unread.controller.rows.firstIndex { $0.id == "unread" }!
        expect("open at unread: divider from the top", unread.table.rect(ofRow: divider).minY - unread.clip.bounds.minY, near: 10)

        let short = Theater(items: Array(items.prefix(3)))
        await short.rest()
        expect("short: gap under the last row", short.bottomGap, near: 10)
        short.stage.items = Array(items.prefix(4))
        await short.rest()
        expect("short: gap after one more", short.bottomGap, near: 10)
        short.resize(CGSize(width: 720, height: 420))
        await short.rest()
        expect("short: gap after resize", short.bottomGap, near: 10)

        // Another channel in the same view.
        theater.scroll(by: -500)
        theater.stage.channelID = "random"
        theater.stage.items = Array(Sample.many(50, prefix: "other"))
        await theater.rest()
        expect("channel change: gap under the last row", theater.bottomGap, near: 10)
    }

    func prepending() async {
        // One author, one minute: the oldest loaded message loses its header and its day line when a page comes.
        let items = Sample.many(200, sameAuthor: true)
        let theater = Theater(items: Array(items.suffix(60)))
        await theater.rest()
        for (name, distance) in [("top", CGFloat(-100_000)), ("middle", 333)] {
            theater.scroll(by: distance)
            await theater.rest()
            let known = theater.stage.items.count
            let anchor = theater.firstVisible()
            let before = theater.edges(of: anchor)
            theater.stage.items = Array(items.suffix(known + 50))
            theater.layout()
            expect("prepend at \(name): visible row moved, first layout", theater.edges(of: anchor).bottom - before.bottom)
            await theater.rest(30)
            expect("prepend at \(name): visible row moved, after idle", theater.edges(of: anchor).bottom - before.bottom)
        }
    }

    func arrivals() async {
        let items = Sample.many(90)
        let theater = Theater(items: Array(items.prefix(60)))
        await theater.rest()
        theater.stage.items = Array(items.prefix(63))
        await theater.rest()
        expect("arrive at bottom: gap", theater.bottomGap, near: 10)

        theater.scroll(by: -400)
        await theater.rest()
        let anchor = theater.firstVisible()
        let before = theater.edges(of: anchor)
        theater.stage.items = Array(items.prefix(68))
        await theater.rest()
        expect("arrive while scrolled up: visible row moved", theater.edges(of: anchor).top - before.top)
        let model = theater.controller.modelForChecks
        expect("arrive while scrolled up: new count", model.newCount, is: items[63..<68].count { $0.message.authorID != "me" })
        await theater.rest(20)
        theater.picture(folder.appending(path: "new-messages-light.png"))
        model.jumpToNewest()
        await theater.rest()
        expect("button: gap", theater.bottomGap, near: 10)
        expect("button: new count", model.newCount, is: 0)

        theater.scroll(by: -400)
        await theater.rest()
        let sending = Sample.item("local 1", "me", "<p>My own message</p>", minute: 5000, state: .sending)
        theater.stage.items.append(sending)
        await theater.rest()
        expect("own send while scrolled up: gap", theater.bottomGap, near: 10)
        // The server confirms it: another message id, the same row.
        var confirmed = sending
        confirmed.message.id = "server-1"
        confirmed.state = .sent
        theater.stage.items[theater.stage.items.count - 1] = confirmed
        await theater.rest()
        expect("own send confirmed: gap", theater.bottomGap, near: 10)
    }

    func changingHeights() async {
        var items = Sample.many(60)
        // No size in the message, so its row changes height when the picture arrives.
        items[30] = Sample.item(items[30].id, "bob", "", minute: 30 * 7, kind: .image) { $0.filePath = "/files/late-900x700-a.png" }
        let theater = Theater(items: items)
        theater.stage.imageDelay = .milliseconds(150)
        await theater.rest()
        let index = theater.controller.rows.firstIndex { $0.item?.id == items[30].id }!
        let row = theater.table.rect(ofRow: index)
        // The picture is cut by the top edge.
        theater.scroll(by: row.maxY - 40 - theater.clip.bounds.minY)
        theater.layout()
        // Measured now, because it is in view. On a busy machine `row` can still be the estimate.
        let small = theater.table.rect(ofRow: index).height
        let anchor = theater.firstVisible()
        let before = theater.edges(of: anchor).top
        await theater.rest(40)
        expect("late image: row grew", theater.table.rect(ofRow: index).height - small, near: 120, within: 2)
        expect("late image above: visible row moved", theater.edges(of: anchor).top - before)

        func edit(_ index: Int) { theater.stage.items[index].message.html = "<p>" + String(repeating: "Edited to be much longer. ", count: 40) + "</p>" }
        edit(20)
        await theater.rest()
        expect("edit above the view: visible row moved", theater.edges(of: anchor).top - before)
        let visible = theater.stage.items.firstIndex { $0.id == anchor }!
        edit(visible)
        await theater.rest()
        expect("edit in view: its top moved", theater.edges(of: anchor).top - before)

        theater.controller.modelForChecks.jumpToNewest()
        await theater.rest()
        edit(theater.stage.items.count - 2)
        await theater.rest()
        expect("edit at bottom: gap", theater.bottomGap, near: 10)
        theater.stage.items.remove(at: 40)
        await theater.rest()
        expect("delete at bottom: gap", theater.bottomGap, near: 10)
    }

    /// The reader opens a folded block in the middle of the view, and closes it again.
    func openingCode() async {
        let items = Sample.many(40) + Sample.rich()
        let theater = Theater(items: items)
        await theater.rest(20)
        let code = items.first { $0.id == "r3" }!
        guard case .code(_, let text) = MessageHTML.parse(code.message.html)[0] else { return }
        theater.scroll(by: theater.edges(of: "r3").top - 120)
        await theater.rest()
        let before = theater.edges(of: "r3")
        let model = theater.controller.modelForChecks
        model.opened.insert("code r3 \(text.hashValue)")
        await theater.rest()
        let after = theater.edges(of: "r3")
        expect("open 300 lines: its top moved", after.top - before.top)
        expect("open 300 lines: it grew", after.bottom - after.top > 4000, is: true)
        theater.picture(folder.appending(path: "code-open-light.png"))
        model.opened.removeAll()
        await theater.rest()
        expect("close 300 lines: its top moved", theater.edges(of: "r3").top - before.top)
        expect("close 300 lines: height", theater.edges(of: "r3").bottom - before.bottom)
    }

    func resizing() async {
        let theater = Theater(items: Sample.many(120))
        await theater.rest(20)
        for (width, height) in [(500.0, 600.0), (900, 400), (720, 700)] {
            theater.resize(CGSize(width: width, height: height))
            theater.layout()
            expect("resize at bottom to \(Int(width))x\(Int(height)): gap", theater.bottomGap, near: 10)
        }
        await theater.rest(20)
        theater.scroll(by: -2500)
        await theater.rest(20)
        let anchor = theater.firstVisible()
        let before = theater.edges(of: anchor).top
        for (width, height) in [(480.0, 700.0), (1000, 500), (720, 700)] {
            theater.resize(CGSize(width: width, height: height))
            theater.layout()
            expect("resize scrolled up to \(Int(width))x\(Int(height)): visible row moved", theater.edges(of: anchor).top - before)
            await theater.rest(20)
            expect("  after idle", theater.edges(of: anchor).top - before)
        }
    }

    func callbacks() async {
        let items = Sample.many(200)
        let theater = Theater(items: Array(items.suffix(60)))
        theater.stage.hasOlder = true
        await theater.rest()
        expect("older: calls at the bottom", theater.stage.olderCalls, is: 0)
        expect("seen: calls while not key", theater.stage.seen.count, is: 0)
        theater.isKey = true
        theater.controller.reportSeen()
        await theater.rest()
        expect("seen: newest", theater.stage.seen, is: [items.last!.id])
        for _ in 0..<5 { theater.scroll(by: -40); await theater.rest(2) }
        expect("seen: calls after scrolling up", theater.stage.seen.count, is: 1)
        theater.scroll(by: -100_000)
        for _ in 0..<5 { theater.scroll(by: 7); await theater.rest(2) }
        expect("older: calls near the top", theater.stage.olderCalls, is: 1)
        theater.stage.isLoadingOlder = true
        await theater.rest()
        theater.stage.items = Array(items.suffix(110))
        theater.stage.isLoadingOlder = false
        await theater.rest()
        expect("older: calls after a page", theater.stage.olderCalls, is: 1)
        theater.scroll(by: -100_000)
        await theater.rest()
        expect("older: calls near the next top", theater.stage.olderCalls, is: 2)
        expect("measured and drawn heights that differ", theater.controller.corrections, is: 0)
    }

    func pointer() async {
        let code = "<pre><code>" + String(repeating: "a very long line of code that needs horizontal scrolling ", count: 8) + "</code></pre>"
        let items = Sample.many(40) + [Sample.item("code", "bob", code, minute: 4000)]
        let theater = Theater(items: items)
        await theater.rest()
        let index = theater.controller.rows.count - 1
        var point = NSPoint.zero
        for (name, index, isGesture) in [("text", index - 1, false), ("code", index, false), ("code, trackpad", index, true)] {
            for isSideways in [false, true] {
                theater.controller.modelForChecks.jumpToNewest()
                await theater.rest()
                let rect = theater.table.rect(ofRow: index)
                point = theater.table.convert(NSPoint(x: 300, y: rect.maxY - 20), to: nil)
                guard let cell = theater.table.view(atColumn: 0, row: index, makeIfNecessary: true) else { continue }
                let inner = Theater.find(NSScrollView.self, in: cell)
                let before = theater.clip.bounds.minY, innerBefore = inner?.contentView.bounds.minX ?? 0
                for event in Self.wheel(x: isSideways ? -60 : 2, y: isSideways ? 3 : 60, isGesture: isGesture, at: point, in: theater.window) {
                    cell.scrollWheel(with: event)
                }
                await theater.rest(20)
                let name = "wheel \(isSideways ? "sideways" : "up") over \(name)"
                if isGesture {
                    // AppKit follows a gesture in its own event loop, which made-up events do not reach. Check who gets it.
                    let target = (cell as? RowCell)?.wheelTargetForChecks
                    expect("\(name): goes to the code", target === inner && target != nil, is: isSideways)
                    continue
                }
                expect("\(name): transcript moved", before - theater.clip.bounds.minY > 20, is: !isSideways)
                guard let inner else { continue }
                let target = (cell as? RowCell)?.wheelTargetForChecks
                expect("\(name): goes to the code", target === inner, is: isSideways)
                expect("\(name): code has room to move", inner.documentView!.frame.width - inner.contentView.bounds.width > 20, is: true)
                // SwiftUI's scroll view moves on a display link, which does not tick while the display sleeps.
                if isSideways, CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
                    print("skip \(name): code moved, the display is asleep")
                } else {
                    expect("\(name): code moved", inner.contentView.bounds.minX - innerBefore > 20, is: isSideways)
                }
            }
        }
        let cell = theater.table.view(atColumn: 0, row: index, makeIfNecessary: true)
        let click = NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: theater.window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        expect("menu", cell?.menu(for: click)?.items.map(\.title) ?? [], is: ["Reply", "", "Copy Text", "", "Open in Browser"])
    }

    func hoverToolbar() async {
        for width in [720.0, 300] {
            // Narrow rows are high. The window has to hold the three last ones.
            let theater = Theater(size: CGSize(width: width, height: width < 500 ? 1000 : 600), items: Sample.many(40, sameAuthor: true))
            theater.isKey = true
            await theater.rest()
            let controller = theater.controller, toolbar = controller.toolbar, scrollView = theater.table.enclosingScrollView!
            var pointer: NSPoint?
            controller.pointerLocation = { pointer }
            func rowRect(_ index: Int) -> NSRect { theater.table.convert(theater.table.rect(ofRow: index), to: scrollView) }
            func move(_ point: NSPoint) async {
                pointer = point
                controller.updateHover()
                await theater.rest(2)
            }
            func hovered() -> String { controller.modelForChecks.hoveredID ?? "" }
            let name = "toolbar at \(Int(width))"

            let index = controller.rows.count - 3
            await move(NSPoint(x: 100, y: rowRect(index).midY))
            expect("\(name): shown", !toolbar.isHidden, is: true)
            expect("\(name): middle on the row's top edge", toolbar.frame.midY - rowRect(index).minY)
            expect("\(name): from the right edge", scrollView.contentView.frame.maxX - toolbar.frame.maxX, near: 16)
            expect("\(name): inside the view \(toolbar.frame)", scrollView.bounds.contains(toolbar.frame), is: true)

            let raised = NSPoint(x: toolbar.frame.midX, y: toolbar.frame.minY + 2)
            expect("\(name): raised part is over the row above", rowRect(index - 1).contains(raised), is: true)
            await move(raised)
            expect("\(name): pointer on it keeps the row", hovered(), is: controller.rows[index].id)
            let root = theater.window.contentView!
            let hit = root.hitTest(scrollView.convert(raised, to: root.superview))
            expect("\(name): a click there hits the toolbar", hit?.isDescendant(of: toolbar) == true, is: true)

            await move(NSPoint(x: 20, y: raised.y))
            expect("\(name): beside it, the row above", hovered(), is: controller.rows[index - 1].id)
            expect("\(name): it moved there", toolbar.frame.midY - rowRect(index - 1).minY)

            // Scrolling under a still pointer.
            let still = NSPoint(x: 20, y: 300)
            await move(still)
            theater.scroll(by: -100)
            await theater.rest(3)
            let under = theater.table.row(at: theater.table.convert(still, from: scrollView))
            expect("\(name): after scrolling, the row under the pointer", hovered(), is: controller.rows[under].id)
            expect("\(name): after scrolling, on its edge", toolbar.frame.midY - rowRect(under).minY)

            // The topmost row, cut by the top edge.
            theater.scroll(by: -1200)
            await theater.rest()
            let top = theater.table.rows(in: theater.clip.bounds).location + 1
            theater.scroll(by: theater.table.rect(ofRow: top).minY + 4 - theater.clip.bounds.minY)
            await theater.rest()
            await move(NSPoint(x: 20, y: rowRect(top).maxY - 3))
            expect("\(name): topmost row, kept inside", toolbar.frame.minY)
            expect("\(name): topmost row, shown for it", hovered(), is: controller.rows[top].id)

            NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: theater.menuStandIn)
            await move(NSPoint(x: 20, y: 500))
            expect("\(name): stays while a menu is open", hovered(), is: controller.rows[top].id)
            NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: theater.menuStandIn)
            await theater.rest(2)
            expect("\(name): follows again after it", hovered() != controller.rows[top].id, is: true)

            pointer = nil
            controller.updateHover()
            expect("\(name): hidden without a pointer", toolbar.isHidden, is: true)
        }
    }

    func threadLines() async {
        var items = Sample.many(60)
        for index in [10, 55, 57] { items[index].message.isThread = true }
        let theater = Theater(items: items)
        await theater.rest(20)
        let stage = theater.stage
        expect("thread: asked for those on screen only", stage.appeared.sorted(), is: ["m55", "m57"])
        func height(_ id: String) -> CGFloat { theater.edges(of: id).bottom - theater.edges(of: id).top }
        let before = height("m55"), top = theater.edges(of: "m55").top, corrections = theater.controller.corrections
        stage.threads = ["m55": ThreadSummary(memberIDs: ["alice", "bob", "me", "asha", "bot"], replyCount: 3)]
        stage.onlineIDs = ["alice"]
        stage.openThreadID = "m55"
        await theater.rest(10)
        expect("thread: height when the summary arrives", height("m55") - before, within: 0)
        expect("thread: top moved", theater.edges(of: "m55").top - top, within: 0)
        expect("thread: heights corrected", theater.controller.corrections, is: corrections)
        stage.items[55].message.reactions = [Reaction(value: "👍", key: "👍", userIDs: ["me"])]
        await theater.rest(10)
        expect("thread: not asked again on a redraw", stage.appeared.count, is: 2)
        stage.items[58].message.isThread = true
        await theater.rest(10)
        expect("thread: asked for one that starts on screen", stage.appeared.last ?? "", is: "m58")
        theater.scroll(by: -100_000)
        await theater.rest(10)
        expect("thread: none at the top", stage.appeared.count, is: 3)
        theater.scroll(by: theater.table.rect(ofRow: theater.controller.rows.firstIndex { $0.item?.id == "m10" }!).minY - theater.clip.bounds.minY - 100)
        await theater.rest(10)
        expect("thread: asked when it comes on screen", stage.appeared.last ?? "", is: "m10")
    }

    func creatingThreads() async {
        let items = [
            Sample.item("plain", "bob", "<p>A plain message</p>", minute: 0),
            Sample.item("threaded", "bob", "<p>Has a thread</p>", minute: 10) { $0.isThread = true },
            Sample.item("sending", "me", "<p>On its way</p>", minute: 20, state: .sending),
            Sample.item("system", "bob", "", minute: 30, kind: .system) { $0.plainText = "Bob joined" },
        ]
        expect("reply in thread: allowed for", items.filter { $0.allowsThread(true) }.map(\.id), is: ["plain"])
        expect("reply in thread: not without permission", items.contains { $0.allowsThread(false) }, is: false)

        let theater = Theater(items: items)
        await theater.rest()
        let controller = theater.controller, scrollView = theater.table.enclosingScrollView!
        controller.pointerLocation = { nil }
        func menu(_ id: String) -> [String] {
            let index = controller.rows.firstIndex { $0.item?.id == id }!
            let cell = theater.table.view(atColumn: 0, row: index, makeIfNecessary: true)!
            let click = NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: theater.window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            return cell.menu(for: click)?.items.map(\.title) ?? []
        }
        expect("reply in thread: not in the menu", menu("plain").contains("Reply in Thread"), is: false)
        controller.hover("message plain")
        await theater.rest()
        let without = controller.toolbar.frame
        theater.stage.canCreateThread = true
        await theater.rest()
        expect("reply in thread: in the menu", menu("plain").contains("Reply in Thread"), is: true)
        expect("reply in thread: not for a thread", menu("threaded").contains("Reply in Thread"), is: false)
        expect("reply in thread: in the toolbar", controller.toolbar.rootView.canCreateThread, is: true)
        expect("reply in thread: the toolbar is wider", controller.toolbar.frame.width - without.width > 20, is: true)
        expect("reply in thread: from the right edge", scrollView.contentView.frame.maxX - controller.toolbar.frame.maxX, near: 16)
        controller.hover("message threaded")
        await theater.rest()
        expect("reply in thread: not in its toolbar", controller.toolbar.rootView.canCreateThread, is: false)
        expect("reply in thread: the toolbar is narrow again", controller.toolbar.frame.width - without.width)
    }

    func revealing() async {
        let items = Sample.many(120)
        let theater = Theater(items: items)
        await theater.rest(20)
        let stage = theater.stage, model = theater.controller.modelForChecks
        func fromMiddle(_ id: String) -> CGFloat {
            let edges = theater.edges(of: id)
            return (edges.top + edges.bottom) / 2 - theater.clip.bounds.height / 2
        }
        stage.reveal = (id: items[50].id, count: 1)
        await theater.rest()
        expect("reveal: from the middle", fromMiddle("m50"), within: 2)
        expect("reveal: marked", model.flashedID ?? "", is: "message m50")
        theater.picture(folder.appending(path: "reveal-light.png"))
        await theater.rest(30)
        expect("reveal: still in the middle after idle", fromMiddle("m50"), within: 2)
        try? await Task.sleep(for: .seconds(1.2))
        expect("reveal: mark gone", model.flashedID ?? "", is: "")

        theater.scroll(by: -300)
        await theater.rest()
        stage.onlineIDs = ["bob"]
        let origin = theater.clip.bounds.minY
        await theater.rest()
        expect("reveal: the same count does not scroll again", theater.clip.bounds.minY - origin)
        stage.reveal = (id: "not loaded", count: 2)
        await theater.rest()
        expect("reveal: nothing for a message that is not there", theater.clip.bounds.minY - origin)
        expect("reveal: and no mark", model.flashedID ?? "", is: "")
        stage.reveal = (id: items[50].id, count: 3)
        await theater.rest()
        expect("reveal: a new count scrolls again", fromMiddle("m50"), within: 2)

        // Another channel opens at the message, not at the bottom.
        let other = Sample.many(80, prefix: "other")
        stage.channelID = "random"
        stage.items = other
        stage.reveal = (id: other[30].id, count: 4)
        await theater.rest(20)
        expect("reveal with a channel change: from the middle", fromMiddle("other30"), within: 2)

        // Set before the view has its first size.
        let fresh = Theater(items: items, reveal: (id: items[40].id, count: 1))
        await fresh.rest(20)
        let edges = fresh.edges(of: "m40")
        expect("reveal on opening: from the middle", (edges.top + edges.bottom) / 2 - fresh.clip.bounds.height / 2, within: 2)
    }

    func jumpButton() async {
        let items = Sample.many(90)
        let theater = Theater(items: Array(items.prefix(80)))
        await theater.rest(20)
        let model = theater.controller.modelForChecks
        expect("jump: off at the bottom", model.isFarFromNewest, is: false)
        theater.scroll(by: -theater.clip.bounds.height * 1.4)
        await theater.rest()
        expect("jump: off 1.4 screens up", model.isFarFromNewest, is: false)
        theater.scroll(by: -theater.clip.bounds.height * 0.2)
        await theater.rest()
        expect("jump: on 1.6 screens up", model.isFarFromNewest, is: true)
        await theater.rest(20)
        theater.picture(folder.appending(path: "jump-latest-light.png"))
        theater.window.appearance = NSAppearance(named: .darkAqua)
        await theater.rest()
        theater.picture(folder.appending(path: "jump-latest-dark.png"))
        theater.stage.items = items
        await theater.rest(20)
        theater.picture(folder.appending(path: "new-messages-dark.png"))
        theater.scroll(by: 100_000)
        await theater.rest()
        expect("jump: off after scrolling down", model.isFarFromNewest, is: false)
        theater.scroll(by: -2000)
        await theater.rest()
        model.jumpToNewest()
        await theater.rest()
        expect("jump: off after using it", model.isFarFromNewest, is: false)

        for dark in [false, true] {
            let narrow = Theater(size: CGSize(width: 300, height: 400), items: Sample.conversation(), dark: dark)
            await narrow.rest(20)
            narrow.controller.hover("message c11")
            await narrow.rest()
            expect("toolbar at 300, \(dark ? "dark" : "light") picture: shown", !narrow.controller.toolbar.isHidden, is: true)
            narrow.picture(folder.appending(path: "toolbar-300-\(dark ? "dark" : "light").png"))
        }
    }

    func copying() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        func copied() -> String { pasteboard.string(forType: .string) ?? "" }
        let message = Sample.item("x", "bob", "<p>One <strong>two</strong></p><ul><li><p>three</p></li></ul>", minute: 1).message
        message.copyText(to: pasteboard)
        expect("copy text", copied(), is: "One two\n- three")
        let file = Sample.item("f", "bob", "", minute: 1, kind: .file) { $0.plainText = "a.pdf" }.message
        expect("copy text: none for a file without caption", file.hasText, is: false)
        file.copyText(to: pasteboard)
        expect("copy text: then the pasteboard is left alone", copied(), is: "One two\n- three")
    }

    /// A mouse wheel turn, or a trackpad gesture with its phases: may begin, began without a direction, changed, ended.
    private static func wheel(x: Int32, y: Int32, isGesture: Bool, at point: NSPoint, in window: NSWindow) -> [NSEvent] {
        let phases: [(phase: Int64, moves: Bool)] = isGesture ? [(128, false), (1, false), (2, true), (2, true), (4, false)] : [(0, true), (0, true)]
        return phases.compactMap { phase, moves in
            guard let event = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: moves ? y : 0, wheel2: moves ? x : 0, wheel3: 0)
            else { return nil }
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            // Without a window, `locationInWindow` is in screen coordinates. The window's origin makes them equal.
            let screenHeight = NSScreen.screens.first?.frame.height ?? 0
            event.location = CGPoint(x: point.x, y: screenHeight - point.y)
            return NSEvent(cgEvent: event)
        }
    }

    /// A reused sizer without `.id(row.id)` or `.onGeometryChange` must give the same height as a fresh controller.
    func reusedSizer() async {
        _ = await ImageStore.image("/files/sizer-loaded-480x320.png", maxPixels: 720) { try Sample.image($0) }
        _ = await ImageStore.image("/files/sizer-emoji-32x32.png", maxPixels: 48) { try Sample.image($0) }
        let items = [
            Sample.item("sz1", "alice", "<p>Short text.</p>", minute: 1),
            Sample.item("sz2", "bob", "<p>\(String(repeating: "Long wrapping text across several lines. ", count: 14))</p>", minute: 2),
            Sample.item("sz3", "bob", "<pre><code class=\"language-swift\">let a = 1\nlet b = 2\nlet c = 3</code></pre>", minute: 3),
            Sample.item("sz4", "bob", "<pre><code>\((1...40).map { "line \($0)" }.joined(separator: "\n"))</code></pre>", minute: 4),
            Sample.item("sz5", "bob", "", minute: 5, kind: .image) {
                $0.filePath = "/files/sizer-loaded-480x320.png"; $0.imageWidth = 480; $0.imageHeight = 320
            },
            Sample.item("sz6", "bob", "", minute: 6, kind: .image) {
                $0.filePath = "/files/sizer-failed-24x24.png"; $0.imageWidth = 24; $0.imageHeight = 24
            },
            Sample.item("sz7", "bob", "", minute: 7, kind: .image) {
                $0.filePath = "/files/sizer-unknown.png"
            },
            Sample.item("sz8", "alice", "<p>Reactions</p>", minute: 8) {
                $0.reactions = [
                    Reaction(value: "/files/sizer-emoji-32x32.png", key: "cached_emoji", isCustom: true, userIDs: ["me"]),
                    Reaction(value: "/files/sizer-missing-emoji.png", key: "very_long_uncached_custom_emoji_name", isCustom: true, userIDs: ["alice", "bob"]),
                    Reaction(value: "👍", key: "👍", userIDs: ["me", "alice"]),
                ]
            },
            Sample.item("sz9", "bob", "<p>Report</p>", minute: 9, kind: .file) { $0.filePath = "/private/files/Quarterly%20report.pdf" },
            Sample.item("sz10", "me", "<p>Replying to that.</p>", minute: 10) {
                $0.quote = .init(messageID: "sz1", authorID: "alice", preview: "Short text.")
            },
            Sample.item("sz11", "asha", "<p>Thread starter.</p>", minute: 11) { $0.isThread = true },
            Sample.item("sz12", "alice", "", minute: 1500, kind: .system) { $0.plainText = "Alice joined." },
        ]
        let theater = Theater(items: items, unread: "sz8") { stage in
            stage.threads = ["sz11": ThreadSummary(memberIDs: ["alice", "bob"], replyCount: 2)]
        }
        theater.controller.modelForChecks.actions?.loadData = { path in
            if path.contains("failed") || path.contains("missing") { throw URLError(.cannotLoadFromNetwork) }
            return try Sample.image(path)
        }
        let rows = theater.controller.rows
        // Warm the sizer with a failed picture and a cached custom emoji before checking orders.
        if let failedRow = rows.first(where: { $0.id == "message sz6" }) {
            _ = theater.controller.measureForChecks(failedRow, width: 720, fresh: false)
            try? await Task.sleep(for: .milliseconds(20))
        }
        let orders: [[Int]] = [
            Array(rows.indices),
            Array(rows.indices.reversed()),
            rows.indices.filter { $0.isMultiple(of: 2) } + rows.indices.filter { !$0.isMultiple(of: 2) },
            rows.indices.filter { $0 % 3 == 0 } + rows.indices.filter { $0 % 3 == 1 } + rows.indices.filter { $0 % 3 == 2 },
        ]
        var mismatches = 0
        for width in [CGFloat(720), CGFloat(380)] {
            let fresh = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, theater.controller.measureForChecks($0, width: width, fresh: true)) })
            for order in orders {
                for index in order {
                    let row = rows[index]
                    let reused = theater.controller.measureForChecks(row, width: width, fresh: false)
                    if reused != fresh[row.id] {
                        mismatches += 1
                        print("FAIL  reused sizer \(row.id) at \(Int(width))pt: got \(reused), fresh \(fresh[row.id] ?? -1)")
                    }
                }
            }
        }
        expect("reused sizer mismatches across orders and widths", mismatches, is: 0)
        // Confirm the check actually included day, unread, and message rows.
        expect("reused sizer saw day line", rows.contains { if case .day = $0.content { true } else { false } }, is: true)
        expect("reused sizer saw unread line", rows.contains { if case .unread = $0.content { true } else { false } }, is: true)
    }

    func manyRows() async {
        let items = Sample.mixed(1050)
        let clock = ContinuousClock()
        var theater: Theater!
        let open = clock.measure { theater = Theater(items: Array(items.suffix(1000))) }
        print("time: open 1000 messages to first layout: \(open)")
        expect("1000 rows: gap", theater.bottomGap, near: 10)
        let idle = await clock.measure { while theater.controller.isMeasuringForChecks { try? await Task.sleep(for: .milliseconds(5)) } }
        print("time: exact heights for all 1000 in the background: \(idle)")
        theater.scroll(by: -8000)
        await theater.rest()
        let anchor = theater.firstVisible(), before = theater.edges(of: anchor).bottom
        let prepend = clock.measure { theater.stage.items = items; theater.layout() }
        print("time: prepend 50 to 1000: \(prepend)")
        expect("1000 rows, prepend: visible row moved", theater.edges(of: anchor).bottom - before)
        let resize = clock.measure { theater.resize(CGSize(width: 640, height: 600)); theater.layout() }
        print("time: one resize step with 1050 rows: \(resize)")
        // Hovered means a still pointer, so the toolbar is placed again on every step.
        for step in [CGFloat(-40), -180] {
            for isHovered in [false, true] {
                theater.controller.pointerLocation = { isHovered ? NSPoint(x: 100, y: 300) : nil }
                theater.controller.modelForChecks.jumpToNewest()
                theater.scroll(by: -8000)
                await theater.rest()
                var frames: [Duration] = []
                for _ in 0..<200 {
                    frames.append(clock.measure { theater.scroll(by: step); theater.layout() })
                    try? await Task.sleep(for: .milliseconds(1))
                }
                frames.sort()
                let name = "200 scroll steps of \(Int(-step)) pt\(isHovered ? ", hovered" : "")"
                print("time: \(name): median \(frames[100]), 95% under \(frames[190]), slowest \(frames[199])")
            }
        }
        print("heights corrected after drawing: \(theater.controller.corrections)")
    }

    func pictures() async {
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            for (name, items, size) in Sample.scenes() {
                let theater = Theater(size: size, items: items, unread: name == "conversation" ? "c4" : nil, dark: dark) { stage in
                    stage.threads = ["c6": ThreadSummary(memberIDs: ["alice", "bob", "asha", "me", "bot"], replyCount: 3),
                                     "c6b": ThreadSummary(memberIDs: ["asha"], replyCount: 1)]
                    stage.openThreadID = "c6b"
                    stage.onlineIDs = ["alice", "asha"]
                    stage.canCreateThread = true
                }
                await theater.rest(25)
                let hovered = name != "conversation" ? nil : dark ? "message c5" : "message c3"
                let row = theater.controller.rows.firstIndex { $0.id == hovered }
                let height = row.map { theater.table.rect(ofRow: $0).height }
                theater.controller.hover(hovered)
                await theater.rest()
                if let row, let height { expect("hover, \(suffix): row height change", theater.table.rect(ofRow: row).height - height, within: 0) }
                theater.picture(folder.appending(path: "\(name)-\(suffix).png"))
            }
        }
    }
}

// MARK: - Synthetic data

private enum Sample {
    static let users: [String: User] = [
        "me": User(id: "me", fullName: "Harsh"), "alice": User(id: "alice", fullName: "Alice Tester"),
        "bob": User(id: "bob", fullName: "Bob Builder", imagePath: "/files/avatar-96x96-b.png"),
        "bot": User(id: "bot", fullName: "Deploy Bot", isBot: true), "asha": User(id: "asha", fullName: "आशा शर्मा"),
        "alice@example.com": User(id: "alice@example.com", fullName: "Alice Tester"),
        "bob@example.com": User(id: "bob@example.com", fullName: "Bob Builder"),
        "carol@example.com": User(id: "carol@example.com", fullName: "Carol Jones"),
    ]

    static func item(
        _ id: String, _ author: String, _ html: String, minute: Int, kind: Message.Kind = .text,
        state: TranscriptItem.SendState = .sent, _ change: (inout Message) -> Void = { _ in }
    ) -> TranscriptItem {
        let total = minute + 600
        let created = String(format: "2026-12-%02d %02d:%02d:07.%06d", 10 + total / 1440, total / 60 % 24, total % 60, minute % 999_999)
        var message = Message(id: id, channelID: "general", authorID: author, kind: kind, html: html, createdAt: created)
        message.plainText = MessageHTML.plainText(MessageHTML.parse(html))
        change(&message)
        return TranscriptItem(message: message, state: state, id: id)
    }

    static func many(_ count: Int, prefix: String = "m", sameAuthor: Bool = false) -> [TranscriptItem] {
        (0..<count).map { index in
            let author = sameAuthor ? "alice" : ["alice", "alice", "bob", "me", "asha"][index * 7 % 5]
            let text = String(repeating: "Message \(index) says something of a certain length. ", count: 1 + index * 31 % 9)
            return item("\(prefix)\(index)", author, "<p>\(text)</p>", minute: sameAuthor ? index / 60 : index * 7)
        }
    }

    /// Like a real channel: text of many lengths, and some of everything else.
    static func mixed(_ count: Int) -> [TranscriptItem] {
        let kinds = rich()
        return many(count).enumerated().map { index, plain in
            guard index % 6 == 0 else { return plain }
            var item = plain
            let other = kinds[index / 6 % kinds.count].message
            item.message.html = other.html
            item.message.kind = other.kind
            item.message.plainText = other.plainText
            item.message.filePath = other.filePath
            item.message.imageWidth = other.imageWidth
            item.message.imageHeight = other.imageHeight
            item.message.reactions = other.reactions
            item.message.quote = other.quote
            return item
        }
    }

    static func scenes() -> [(String, [TranscriptItem], CGSize)] {
        var scenes = [
            ("conversation", conversation(), CGSize(width: 760, height: 1180)), ("content", rich(), CGSize(width: 760, height: 2150)),
            ("narrow", rich() + conversation(), CGSize(width: 380, height: 1500)),
            ("threads", threaded(), CGSize(width: 620, height: 820)),
        ]
        let seeded = seeded()
        if !seeded.isEmpty { scenes.append(("seeded", seeded, CGSize(width: 820, height: 2400))) }
        return scenes
    }

    static func conversation() -> [TranscriptItem] {
        [
            item("c0", "alice", "alice created the channel", minute: 0, kind: .system) { $0.plainText = "Alice Tester created this channel" },
            item("c1", "alice", "<p>Good morning! Is the release still on for Thursday?</p>", minute: 1441),
            item("c2", "alice", "<p>I have two small fixes to add.</p>", minute: 1442),
            item("c3", "bob", "<p><span data-type=\"userMention\" data-id=\"me\" data-label=\"Harsh\">@Harsh</span> can you check <span data-type=\"channelMention\" data-id=\"random\" data-label=\"random\">#random</span>? <span data-type=\"userMention\" data-id=\"alice\">@alice</span> has the <a href=\"https://example.com\">build log</a>.</p>", minute: 1450) {
                $0.reactions = [
                    Reaction(value: "👍", key: "👍", userIDs: ["me", "alice"]), Reaction(value: "🎉", key: "🎉", userIDs: ["asha"]),
                    Reaction(value: "/files/emoji-32x32-p.png", key: "party", isCustom: true, userIDs: ["bob", "alice", "asha"]),
                ]
            },
            item("c4", "me", "<p>Yes, I will look at it after lunch.</p>", minute: 1460) {
                $0.quote = .init(messageID: "c1", authorID: "alice", preview: "Good morning! Is the release still on for Thursday?")
            },
            item("c5", "me", "<p>The release is on Thursday.</p>", minute: 1461) { $0.isEdited = true },
            item("c6", "asha", "<p>Which database should we use for the search index?</p>", minute: 1470) { $0.isThread = true },
            item("c7", "bob", "", minute: 1480, kind: .image) { $0.filePath = "/private/files/banner-480x320-c.png"; $0.imageWidth = 480; $0.imageHeight = 320 },
            item("c8", "bob", "<p>Notes from the meeting</p>", minute: 1481, kind: .file) { $0.filePath = "/private/files/Quarterly%20report.pdf" },
            item("c9", "bot", "", minute: 1490, kind: .poll) { $0.plainText = "Where do we eat?" },
            item("c10", "bot", "", minute: 1491, kind: .voice),
            item("c11", "alice", "<p>🎉🚀</p>", minute: 1500),
            item("c12", "me", "<p>On its way</p>", minute: 1501, state: .sending),
            item("c13", "me", "<p>This one did not make it</p>", minute: 1502, state: .failed("The site can't be reached.")),
        ]
    }

    /// Thread lines with a summary, open and still loading, system lines, files and grouped messages.
    static func threaded() -> [TranscriptItem] {
        func system(_ id: String, _ minute: Int, _ text: String) -> TranscriptItem {
            item(id, "alice", "", minute: minute, kind: .system) { $0.plainText = text }
        }
        func file(_ id: String, _ minute: Int, _ name: String) -> TranscriptItem {
            item(id, "bob", "", minute: minute, kind: .file) { $0.filePath = "/private/files/\(name)" }
        }
        return [
            system("s1", 0, "Alice Tester created this channel."),
            system("s2", 0, "Alice Tester added Bob Builder."),
            item("c6", "alice", "<p>Which database should we use for the search index?</p>", minute: 5) { $0.isThread = true },
            item("c6b", "asha", "<p>What should the Mac app be called?</p>", minute: 6) {
                $0.isThread = true
                $0.reactions = [Reaction(value: "👍", key: "👍", userIDs: ["me", "alice"])]
            },
            item("c6c", "bob", "<p>This one is still loading its summary.</p>", minute: 7) { $0.isThread = true },
            item("g1", "bob", "<p>Grouped messages come next.</p>", minute: 8),
            item("g2", "bob", "<p>Same author, one minute later.</p>", minute: 9),
            file("f1", 30, "report.pdf"), file("f2", 31, "budget.xlsx"), file("f3", 32, "notes.docx"),
            file("f4", 33, "sources.zip"), file("f5", 34, "README"),
        ]
    }

    static func rich() -> [TranscriptItem] {
        let long = (1...300).map { "    line \($0): let value\($0) = compute(\($0)) // &lt;keep&gt;" }.joined(separator: "\n")
        return [
            item("r1", "alice", "<p>This is <strong>bold</strong>, <em>italic</em>, <s>struck</s>, <u>underlined</u>, <strong><em><s>all</s></em></strong> and <code>inline code</code>.</p><p></p><p>After a blank line.<br>After a break. <span data-spoiler=\"true\">The secret 🎁</span></p>", minute: 1),
            item("r2", "bob", "<p>Here is the helper:</p><pre><code class=\"language-python\">def retry(fn, times=3):\n    for attempt in range(times):\n        try:\n            return fn()\n        except ValueError as e:\n            print(f\"&lt;retry {attempt}&gt; &amp; {e}\") # a long comment that runs past the edge of the box, so that it has to scroll</code></pre>", minute: 10),
            item("r3", "bob", "<pre><code>\(long)</code></pre>", minute: 11),
            item("r4", "alice", "<p>Release checklist:</p><ul><li><p>Bump the version</p></li><li><p>Write the changelog, which has a long line that wraps to see that the text lines up under itself and not under the bullet</p><ul><li><p>Fixes</p></li><li><p>Features</p></li></ul></li></ul><ol start=\"9\"><li><p>Tag it</p></li><li><p>Ship it</p></li></ol>", minute: 20),
            item("r5", "alice", "<blockquote><p>Make it work, make it right, make it fast.</p></blockquote><p>Agreed.</p><hr><h1>Heading one</h1><h2>Heading two</h2><p>Text</p>", minute: 21),
            item("r6", "bot", "<table><tr><th>Service</th><th>State</th><th>Note</th></tr><tr><td>web</td><td><strong>up</strong></td><td>Fine</td></tr><tr><td>worker</td><td>down</td><td>Restarted twice in the last hour because it ran out of memory, see the log</td></tr></table>", minute: 30),
            item("r7", "asha", "<p>नमस्ते दोस्तों, आज की बैठक शाम पाँच बजे होगी। कृपया समय पर आएँ।</p>", minute: 40),
            item("r8", "bob", "<p>مرحبا بالجميع، الاجتماع غدا الساعة 10:30 صباحا في غرفة Raven.</p><ul><li><p>أولا</p></li><li><p>ثانيا</p></li></ul>", minute: 50),
            item("r9", "alice", "<p>Shipped it 🚢 great work 👩🏽‍💻👨‍👩‍👧‍👦 🇮🇳 ❤️</p>", minute: 60),
            item("r10", "alice", "<p>\(String(repeating: "Rindfleischetikettierung", count: 14))</p>", minute: 61),
            item("r11", "bob", "<p>An image from elsewhere:</p><img src=\"https://tracker.example/pixel.png\" alt=\"Chart\">", minute: 70) { $0.isEdited = true },
        ]
    }

    /// Messages from the local test server, when they have been fetched.
    static func seeded() -> [TranscriptItem] {
        let url = URL(filePath: ".local/snapshots/seeded-messages.json")
        guard let data = try? Data(contentsOf: url),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return rows.reversed().compactMap { row in
            guard let id = row["name"] as? String, let created = row["creation"] as? String else { return nil }
            var message = Message(
                id: id, channelID: "general", authorID: row["owner"] as? String ?? "",
                kind: Message.Kind(rawValue: row["message_type"] as? String ?? "") ?? .unknown,
                html: row["text"] as? String ?? "", plainText: row["content"] as? String ?? row["text"] as? String ?? "", createdAt: created)
            message.filePath = row["file"] as? String
            message.imageWidth = (row["thumbnail_width"] as? String).flatMap(Double.init)
            message.imageHeight = (row["thumbnail_height"] as? String).flatMap(Double.init)
            message.isEdited = row["is_edited"] as? Int == 1
            message.isThread = row["is_thread"] as? Int == 1
            return TranscriptItem(message: message, id: id)
        }
    }

    /// A picture whose size is in its name ("late-900x700-a.png").
    static func image(_ path: String) throws -> Data {
        let numbers = path.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        let width = numbers.first ?? 480, height = numbers.dropFirst().first ?? 320
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let gradient = CGGradient(colorsSpace: nil, colors: [NSColor.systemTeal.cgColor, NSColor.systemIndigo.cgColor] as CFArray, locations: nil)
        else { throw CancellationError() }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        guard let image = context.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CancellationError() }
        return png
    }
}
#endif
