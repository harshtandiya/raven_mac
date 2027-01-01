#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// What the rows and headers of columns 1 and 2 look like and say.
extension SelfTest {
    static func checkListLooks() async {
        checkListDates()
        checkPlaces()
        check("lists: a click folds with motion; a key and Reduce Motion do not",
              ChannelList.foldMotion(isClick: true, reduceMotion: false) != nil
                && ChannelList.foldMotion(isClick: false, reduceMotion: false) == nil
                && ChannelList.foldMotion(isClick: true, reduceMotion: true) == nil)
        await checkThreadsFilter()
        await checkFolding()
        await checkSidebarSelection()
        await checkSidebarFocus()
        await checkHover()
    }

    private static func checkListDates() {
        let calendar = Calendar.current
        let now = calendar.date(from: DateComponents(year: 2027, month: 1, day: 9, hour: 12))!
        func ago(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: now)! }
        func label(_ date: Date, from: Date = now) -> String { listDate(date, now: from, calendar: calendar) }
        func weekday(_ date: Date) -> String { date.formatted(.dateTime.weekday(.wide)) }
        let dayMonth = Date.FormatStyle.dateTime.day().month(.abbreviated)

        check("dates: the time for today", label(ago(0)) == now.formatted(date: .omitted, time: .shortened))
        check("dates: then Yesterday", label(ago(1)) == "Yesterday")
        check("dates: the weekday up to six days back", label(ago(2)) == weekday(ago(2)) && label(ago(6)) == weekday(ago(6)))
        check("dates: then day and month", label(ago(7)) == ago(7).formatted(dayMonth))
        check("dates: the year for another year", label(ago(30)) == ago(30).formatted(dayMonth.year()))
        // 9 January: six days back is in the year before.
        check("dates: but not within six days", label(ago(6), from: ago(5)) == "Yesterday" && label(ago(12), from: ago(7)) == weekday(ago(12)))
    }

    private static func checkPlaces() {
        let session = syntheticSession()
        let design = session.place("design")
        check("places: a private channel shows the lock, not #", design.text != Text("#design"))
        check("places: and VoiceOver says so", design.spoken == "private channel design")
        check("places: a public channel keeps its #", session.place("general").spoken == "#general")
        check("places: a thread is named after its channel",
              session.place("t1", parent: "design").spoken == "a thread in private channel design" && session.place("t2").plain == "a thread")
        session.stop()
    }

    /// Draws with the accent, as the key window of the active app does. `looksKey` alone does not reach the controls.
    final class AccentWindow: OffscreenWindow {
        @objc(_hasActiveAppearance) func activeLook() -> Bool { true }
        @objc(_hasKeyAppearance) func keyLook() -> Bool { true }
        @objc(hasKeyAppearance) func publicKeyLook() -> Bool { true }
        @objc(hasMainAppearance) func mainLook() -> Bool { true }
        @objc(_hasActiveAppearanceIgnoringKeyFocus) func lookWithoutFocus() -> Bool { true }
        @objc(_hasActiveControls) func controlsLook() -> Bool { true }
    }

    /// How many points of the part of the picture are clearly blue.
    private static func blue(_ bitmap: NSBitmapImageRep, in rect: CGRect, of size: CGSize) -> Int {
        let scale = CGFloat(bitmap.pixelsWide) / size.width
        var count = 0
        for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
            for y in Int((size.height - rect.maxY) * scale)..<Int((size.height - rect.minY) * scale) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.blueComponent - color.redComponent > 0.3 { count += 1 }
            }
        }
        return count
    }

    private static func checkThreadsFilter() async {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let (session, _, threads) = filledSession()
            session.show(.threads)
            session.threadList.seed(threads)
            session.threadUnreadOnly = suffix == "dark"
            let size = CGSize(width: 252, height: 360)
            let window = AccentWindow(
                contentRect: NSRect(origin: CGPoint(x: -30000, y: -30000), size: size), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: ListColumn(session: session, isUnderTitleBar: false))
            window.contentView = host
            window.orderFrontRegardless()
            lookKey(window)
            await wait(until: {
                guard let field = views(NSTextField.self, in: host).first(where: { $0.isEditable }),
                      let picker = views(NSSegmentedControl.self, in: host).first else { return false }
                let (search, filter) = (field.convert(field.bounds, to: nil), picker.convert(picker.bounds, to: nil))
                return abs(search.minX - filter.minX) <= 1 && abs(search.maxX - filter.maxX) <= 1
                    && abs(search.minY - filter.maxY - 8) <= 1
            })

            let field = views(NSTextField.self, in: host).first { $0.isEditable }
            let picker = views(NSSegmentedControl.self, in: host).first
            if let field, let picker {
                let (search, filter) = (field.convert(field.bounds, to: nil), picker.convert(picker.bounds, to: nil))
                print("      threads filter: search \(search), segments \(filter)")
                check("threads filter: as wide as the search field (\(suffix))",
                      abs(search.minX - filter.minX) <= 1 && abs(search.maxX - filter.maxX) <= 1)
                check("threads filter: 8 points under it (\(suffix))", abs(search.minY - filter.maxY - 8) <= 1)
                if let bitmap = capture(window) {
                    save(bitmap, as: "lists-threads-key-\(suffix)")
                    check("threads filter: no accent blue in the key window (\(suffix))", blue(bitmap, in: filter, of: size) == 0)
                } else {
                    print("skip threads filter: no accent blue, no screen capture")
                }
                await checkOtherThreads(session, picker, in: window, threads, suffix)
            } else {
                check("threads filter: there is a search field and a segmented control", false)
            }
            window.orderOut(nil)
            window.contentView = nil
            session.stop()
        }
    }

    /// VoiceOver's press, which needs no made-up mouse: one control, two choices, and it says which is picked.
    private static func checkOtherThreads(
        _ session: Session, _ picker: NSSegmentedControl, in window: NSWindow, _ threads: [ThreadItem], _ suffix: String
    ) async {
        func choices() -> [NSObject] { (picker.cell?.accessibilityChildren() ?? []).compactMap { $0 as? NSObject } }
        func picked() -> [Int?] { choices().map { ($0.value(forKey: "accessibilityValue") as? NSNumber)?.intValue } }
        check("threads filter: two choices, and the first is said to be picked (\(suffix))",
              choices().count == 2 && picked() == [1, 0])
        guard choices().count == 2 else { return }
        _ = choices()[1].perform(NSSelectorFromString("accessibilityPerformPress"))
        // The list changes with the press, not after any motion.
        check("threads filter: a press lists the other threads at once (\(suffix))", session.threadScope == .other)
        session.threadList.seed(threads)
        await wait(until: { picked() == [0, 1] })
        check("threads filter: and the second is said to be picked (\(suffix))", picked() == [0, 1])
        if let bitmap = capture(window) { save(bitmap, as: "lists-threads-other-\(suffix)") }
    }

    /// "Not Joined" opens and folds on a click.
    private static func checkFolding() async {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let (session, _, _) = filledSession()
            session.go(to: "general")
            guard let (window, host) = realWindow(session, width: 900, height: 500, appearance: appearance) else { return }
            lookKey(window)
            await wait(until: { (table(2, in: host)?.numberOfRows ?? 0) > 0 })
            guard let list = table(2, in: host) else { return check("fold: there is a list", false) }
            let folded = list.numberOfRows
            /// A click on the header, which is `offset` rows above the end.
            func click(_ offset: Int) async {
                let before = list.numberOfRows
                let rect = list.rect(ofRow: list.numberOfRows - 1 - offset)
                let point = list.convert(NSPoint(x: rect.minX + 40, y: rect.midY), to: nil)
                func event(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                NSApp.postEvent(event(.leftMouseUp), atStart: false)
                window.sendEvent(event(.leftMouseDown))
                if let up = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) { window.sendEvent(up) }
                await wait(until: { list.numberOfRows != before })
            }
            await click(0)
            let joinable = list.numberOfRows - folded
            check("fold: a click opens Not Joined (\(suffix))", joinable > 0)
            if let bitmap = capture(window) { save(bitmap, as: "lists-not-joined-\(suffix)") }
            await click(max(joinable, 0))
            check("fold: and another folds it (\(suffix))", list.numberOfRows == folded)
            window.orderOut(nil)
            session.stop()
        }
    }

    /// The system draws the selection of column 1. Its label has to stand out from it in every state of the window.
    /// An inactive window is dimmed by the system on purpose.
    private static func checkSidebarSelection() async {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for state in ["focused", "key", "inactive"] {
                let (session, _, _) = filledSession()
                session.go(to: "general")
                session.show(.notifications)
                session.notificationList.seed(sampleNotifications())
                let frame = NSRect(x: -30000, y: -30000, width: 900, height: 500)
                let style: NSWindow.StyleMask = [.titled, .closable, .resizable, .fullSizeContentView]
                // The plain class for the inactive one: this app is never the active one.
                let window: NSWindow = state == "inactive"
                    ? OffscreenWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
                    : AccentWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.appearance = NSAppearance(named: appearance)
                let host = NSHostingView(rootView: MainView(session: session))
                host.sceneBridgingOptions = .all
                window.contentView = host
                window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
                window.orderFrontRegardless()
                if state != "inactive" { lookKey(window) }
                await wait(until: { (table(1, in: host)?.selectedRow ?? -1) >= 0 })
                guard let areas = table(1, in: host), areas.selectedRow >= 0 else {
                    return check("sidebar: a row of column 1 is selected", false)
                }
                func readContrast() -> (NSBitmapImageRep, CGFloat, CGFloat)? {
                    guard let bitmap = capture(window) else { return nil }
                    // The label: from behind the icon to where it ends, inside the selection.
                    let row = areas.convert(areas.rect(ofRow: areas.selectedRow), to: nil)
                    let scale = CGFloat(bitmap.pixelsWide) / window.frame.width
                    var levels: [CGFloat] = []
                    for x in Int((row.minX + 44) * scale)..<Int((row.minX + 120) * scale) {
                        for y in Int((window.frame.height - row.midY - 7) * scale)..<Int((window.frame.height - row.midY + 7) * scale) {
                            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                            levels.append(0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent)
                        }
                    }
                    levels.sort()
                    guard !levels.isEmpty else { return (bitmap, 0, 0) }
                    // The middle value is the fill; the letters are the end farthest from it.
                    let fill = levels[levels.count / 2]
                    let ends = [levels[levels.count / 50], levels[levels.count * 49 / 50]]
                    return (bitmap, fill, ends.map { abs($0 - fill) }.max() ?? 0)
                }
                var unfocusedFill: CGFloat?
                if state == "focused", CGPreflightScreenCaptureAccess() {
                    await wait(until: {
                        guard let reading = readContrast(), reading.2 > 0.2 else { return false }
                        unfocusedFill = reading.1
                        return true
                    })
                }
                window.makeFirstResponder(state == "focused" ? areas : nil)
                await wait(until: {
                    guard state == "focused" ? window.firstResponder === areas : window.firstResponder !== areas else {
                        return false
                    }
                    if state == "focused" {
                        return areas.rowView(atRow: areas.selectedRow, makeIfNecessary: false)?.isEmphasized == true
                    }
                    return true
                })
                let threshold: CGFloat = state == "inactive" ? 0.25 : 0.35
                var reading: (NSBitmapImageRep, CGFloat, CGFloat)?
                if CGPreflightScreenCaptureAccess() {
                    await wait(until: {
                        reading = readContrast()
                        guard let current = reading, current.2 > threshold else { return false }
                        // Wait for AppKit to repaint the focused pill, not the unfocused gray one.
                        if state == "focused", let before = unfocusedFill {
                            return abs(current.1 - before) > 0.05
                        }
                        return true
                    })
                }
                if let (bitmap, fill, difference) = reading {
                    save(bitmap, as: "lists-sidebar-\(state)-\(suffix)")
                    print("      sidebar \(state) \(suffix): fill \(fill), label differs by \(difference)")
                    check("sidebar: the selected label is readable, \(state) (\(suffix))", difference > threshold)
                } else {
                    print("skip sidebar: the selected label is readable, no screen capture")
                }
                window.orderOut(nil)
                window.contentView = nil
                session.stop()
            }
        }
    }

    /// A click in column 1 hands the keyboard on; a key keeps it there. No mouse events: a made-up one leaves
    /// AppKit's tracking loop waiting for the real button, so the handler is called as the event monitor calls it.
    private static func checkSidebarFocus() async {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let (session, _, threads) = filledSession()
            session.go(to: "general")
            let frame = NSRect(x: -30000, y: -30000, width: 900, height: 500)
            let window = AccentWindow(
                contentRect: frame, styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: MainView(session: session))
            host.sceneBridgingOptions = .all
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            window.orderFrontRegardless()
            lookKey(window)
            await wait(until: {
                (table(1, in: host)?.numberOfRows ?? 0) > 0 && views(ClickHandOnView.self, in: host).first != nil
            })
            guard let areas = table(1, in: host), let sidebar = views(ClickHandOnView.self, in: host).first else {
                return check("focus: there is a column 1 that watches for clicks", false)
            }
            func isPastColumnOne() -> Bool {
                window.firstResponder is InputTextView || window.firstResponder === table(2, in: host)
            }
            /// Column 1 has the keyboard, then `event` picks an area, as the selection binding does.
            func pick(_ area: Area, _ event: NSEvent.EventType, expectsList: Bool = false) async {
                window.makeFirstResponder(areas)
                sidebar.handOn(after: event)
                session.show(area, focus: Motion.isClick(event))
                if area == .threads || area == .notifications {
                    // The list comes after the click, as from the server.
                    try? await Task.sleep(for: .milliseconds(150))
                    if area == .threads { session.threadList.seed(threads) }
                    if area == .notifications { session.notificationList.seed(sampleNotifications()) }
                }
                if Motion.isClick(event) {
                    await wait(until: { expectsList ? window.firstResponder === table(2, in: host) : isPastColumnOne() })
                } else {
                    // Negative check: a key must leave the keyboard in column 1.
                    try? await Task.sleep(for: .milliseconds(600))
                }
            }

            // The last one is the area already open: nothing changes but the keyboard.
            let clicks: [(String, Area)] = [
                ("DMs", .directMessages), ("Threads", .threads), ("Notifications", .notifications), ("Saved", .saved),
                ("a workspace", .workspace("Acme")), ("Threads", .threads), ("Threads again", .threads),
            ]
            for (index, (name, area)) in clicks.enumerated() {
                await pick(area, index.isMultiple(of: 2) ? .leftMouseDown : .leftMouseUp, expectsList: name == "Threads")
                check("focus: a click on \(name) puts the keyboard in the composer or column 2 (\(suffix))", isPastColumnOne())
                if name == "Threads" {
                    check("focus: on Threads it is the list (\(suffix))", window.firstResponder === table(2, in: host))
                    if let bitmap = capture(window) { save(bitmap, as: "lists-clicked-threads-\(suffix)") }
                }
            }
            for (name, area) in clicks.prefix(5) {
                await pick(area, .keyDown)
                check("focus: a key to \(name) leaves the keyboard in column 1 (\(suffix))", window.firstResponder === areas)
            }
            window.orderOut(nil)
            window.contentView = nil
            session.stop()
        }
    }

    private static func checkHover() async {
        let kept = RowHoverView.pointer
        defer { RowHoverView.pointer = kept }
        var pointer: NSPoint?
        RowHoverView.pointer = { _ in pointer }

        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let (session, _, _) = filledSession()
            // Enough conversations to scroll.
            for number in 10..<40 {
                session.channels["dm\(number)"] = Channel(
                    id: "dm\(number)", name: "dm", isDirectMessage: true, peerID: "u\(1 + number % 4)",
                    lastMessageAt: "2025-01-01 00:00:\(number)")
            }
            session.go(to: "dm1")
            guard let (window, host) = realWindow(session, width: 900, height: 500, appearance: appearance) else { return }
            lookKey(window)
            await wait(until: {
                guard let list = table(2, in: host), table(1, in: host) != nil else { return false }
                return views(RowHoverView.self, in: host)
                    .filter { $0.isDescendant(of: list) && $0.visibleRect.height == $0.bounds.height }.count > 3
            })
            let all = views(RowHoverView.self, in: host)
            func hovered() -> [RowHoverView] { views(RowHoverView.self, in: host).filter(\.isHovered) }
            func middle(_ view: NSView) -> NSPoint { view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }
            func point(at new: NSPoint?) {
                pointer = new
                views(RowHoverView.self, in: host).forEach { $0.refresh() }
            }
            guard let list = table(2, in: host), let scroll = list.enclosingScrollView, let areas = table(1, in: host) else {
                return check("hover: the two lists are there", false)
            }
            let rows = all.filter { $0.isDescendant(of: list) && $0.visibleRect.height == $0.bounds.height }
                .sorted { middle($0).y > middle($1).y }
            check("hover: nothing without a pointer", hovered().isEmpty)
            guard rows.count > 3 else { return check("hover: the rows of column 2 are there", false) }
            // Column 1 is the system's: no fill of ours, for the pointer or for the selection.
            check("hover: column 1 draws nothing of ours", views(RowHoverView.self, in: areas).isEmpty)
            // The first of `rows` is not the selected one: that one has no such view.
            let selected = list.rowView(atRow: list.selectedRow, makeIfNecessary: false)
            check("hover: the selected row has none", selected.map { views(RowHoverView.self, in: $0).isEmpty } == true)
            /// The picture after the views have drawn again.
            func picture(_ name: String) async -> NSBitmapImageRep? {
                try? await Task.sleep(for: .milliseconds(100))
                let bitmap = capture(window)
                if let bitmap { save(bitmap, as: "lists-hover-\(name)-\(suffix)") }
                return bitmap
            }
            /// Just inside the fill of the row, at its left edge, where nothing else draws.
            func level(_ bitmap: NSBitmapImageRep, of row: NSView) -> CGFloat {
                let point = row.convert(NSPoint(x: 11, y: row.bounds.midY), to: nil)
                let scale = CGFloat(bitmap.pixelsWide) / window.frame.width
                let color = bitmap.colorAt(x: Int(point.x * scale), y: Int((window.frame.height - point.y) * scale))?.usingColorSpace(.sRGB)
                return color.map { ($0.redComponent + $0.greenComponent + $0.blueComponent) / 3 } ?? 0
            }
            let plain = await picture("none")
            point(at: middle(rows[2]))
            check("hover: one row of column 2", hovered() == [rows[2]])
            let overList = await picture("list")
            if let plain, let overList {
                let change = abs(level(overList, of: rows[2]) - level(plain, of: rows[2]))
                print("      hover: column 2 changes by \(change)")
                check("hover: the fill is there and quiet (\(suffix))", change > 0.01 && change < 0.1)
            } else {
                print("skip hover: the fill is drawn, no screen capture")
            }

            // The pointer stays, the list moves: nothing is told to look again.
            // Its x is kept: the list reaches under column 1.
            let origin = scroll.contentView.bounds.origin
            scroll.contentView.scroll(to: NSPoint(x: origin.x, y: origin.y + rows[2].bounds.height * 3))
            scroll.reflectScrolledClipView(scroll.contentView)
            await wait(until: {
                let current = hovered()
                return current.count == 1 && current != [rows[2]]
                    && current.allSatisfy { $0.visibleRect.contains($0.convert(pointer!, from: nil)) }
            })
            let now = hovered()
            check("hover: the list scrolled under a resting pointer",
                  now.count == 1 && now != [rows[2]] && now.allSatisfy { $0.visibleRect.contains($0.convert(pointer!, from: nil)) })
            point(at: nil)
            check("hover: gone when the pointer leaves", hovered().isEmpty)
            window.orderOut(nil)
            session.stop()
        }
    }
}
#endif
