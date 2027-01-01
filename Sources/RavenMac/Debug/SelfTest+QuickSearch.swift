#if DEBUG
import AppKit
import RavenKit
import SwiftUI

extension SelfTest {
    static func checkSearchField() async {
        LocalSettings.store.removeObject(forKey: QuickSearch.recentsKey)
        await checkSuggestions()
        await checkLateAnswersAndErrors()
        checkRecentSearches()
        await checkFieldInWindow()
        await checkFieldAfterLogout()
        LocalSettings.store.removeObject(forKey: QuickSearch.recentsKey)
    }

    private nonisolated static func hits(_ words: String...) -> String {
        let rows = words.enumerated().map {
            jsonRow(id: $0.element, content: "a <mark>\($0.element)</mark> b", creation: String(format: "2026-12-31 10:00:%02d", 59 - $0.offset))
        }
        return #"{"message": [\#(rows.joined(separator: ","))]}"#
    }

    private static func titles(_ search: QuickSearch) -> [String] { search.sections.map { $0.title ?? "-" } }
    private static func ids(_ search: QuickSearch, _ title: String) -> [String] {
        search.sections.first { $0.title == title }?.rows.map(\.id) ?? []
    }

    private static func checkSuggestions() async {
        let (session, _) = seededSession(client: SearchFakeSite.client { _ in .init(body: hits("s1", "s2", "s3", "s4", "s5", "s6", "s7")) })
        let search = session.quickSearch
        session.go(to: "design")
        session.go(to: "dm1")
        session.go(to: "general")
        check("field, empty: recent conversations, newest visit first, without the one on screen",
              Array(ids(search, "Recent Conversations").prefix(2)) == ["c:dm1", "c:design"] && !ids(search, "Recent Conversations").contains("c:general"))
        check("field, empty: at most 5, filled up by the latest messages",
              ids(search, "Recent Conversations") == ["c:dm1", "c:design", "c:dm4", "c:dm3", "c:dm2"])
        check("field, empty: no searches yet, nothing highlighted", titles(search) == ["Recent Conversations"] && search.highlightedID == nil)
        let spoken = { (id: String) in search.rows.first { $0.id == id }.map { QuickSearchMenu(session: session, search: search) { _ in }.spoken($0) } ?? "" }
        check("field, empty: an unread count, none for a muted one", spoken("c:dm2").contains("120 unread") && !spoken("c:dm3").contains("unread"))

        search.text = "de"
        check("field, text: Go To at once, the best match highlighted, then See All",
              titles(search) == ["Go To", "-"] && search.highlightedID == "c:design" && search.rows.last?.id == "all")
        let goTo = ids(search, "Go To")
        search.move(1)
        search.move(-1)
        await wait("field, text: messages come in, at most 5") { ids(search, "Messages").count == 5 }
        check("field, text: and Go To and the selection stay", ids(search, "Go To") == goTo && search.highlightedID == "c:design"
            && titles(search) == ["Go To", "Messages", "-"])
        search.text = "d"
        search.text = "a"
        check("field, text: at most 5 to go to", ids(search, "Go To").count == 5)

        search.text = "zzzz"
        check("field, no match: nothing highlighted", search.highlightedID == nil && search.sections.first?.title != "Go To")
        search.move(1)
        check("field, keys: ↓ starts at the top", search.highlightedID == search.rows.first?.id)
        for _ in 0..<20 { search.move(1) }
        check("field, keys: ↓ stops at the end", search.highlightedID == "all")
        search.move(-1)
        check("field, keys: ↑ goes back", search.highlightedID == search.rows.dropLast().last?.id)
        search.text = ""
        check("field: emptied, the messages are gone", search.loader.items.isEmpty && !titles(search).contains("Messages"))
        session.stop()
    }

    private static func checkLateAnswersAndErrors() async {
        let session = syntheticSession(client: SearchFakeSite.client(held: true) { _ in nil })
        let search = session.quickSearch
        for text in ["a", "al", "alpha"] { search.text = text }
        await wait("field: the typing is debounced to one request") { SearchFakeSite.waitingQueries() == ["alpha"] }
        search.text = "design"
        await wait("field: the newer query goes out") { SearchFakeSite.waitingQueries() == ["design"] }
        SearchFakeSite.release(query: "design", body: hits("new"))
        await wait("field: its answer shows") { ids(search, "Messages") == ["m:new"] }
        SearchFakeSite.release(query: "alpha", body: hits("old"))
        try? await Task.sleep(for: .milliseconds(100))
        check("field: an old answer never replaces it", ids(search, "Messages") == ["m:new"])
        check("field: its own loader, the Search area is untouched", session.searchText.isEmpty && session.searchLoader.items.isEmpty)

        search.text = "desi"
        await wait("field: asked again") { SearchFakeSite.waitingQueries() == ["desi"] }
        SearchFakeSite.release(query: "desi", status: 500, body: "{}")
        await wait("field: the error is in") { search.loader.error != nil }
        check("field, error: Go To and See All stay, no messages", titles(search) == ["Go To", "-"] && search.highlightedID == "c:design")
        search.seeAll()
        await wait("field, error: See All asks again") { SearchFakeSite.waitingQueries() == ["desi"] }
        SearchFakeSite.release(query: "desi", status: 500, body: "{}")
        await wait("field, error: and the Search area shows it") { session.area == .search && session.searchLoader.error != nil }
        session.stop()
    }

    private static func checkRecentSearches() {
        LocalSettings.store.removeObject(forKey: QuickSearch.recentsKey)
        let session = syntheticSession(client: SearchFakeSite.client { _ in .init(body: #"{"message": []}"#) })
        let search = session.quickSearch
        session.go(to: "general")
        let result = SearchResult(id: "r1", messageID: "m1", channelID: "design", authorID: "u1", createdAt: "2026-12-31 10:00:00", snippet: "x")

        search.text = "typed only"
        search.escape()
        check("recents: typing records nothing", search.recents.isEmpty && search.text.isEmpty)
        search.text = "general"
        search.openHighlighted()
        check("recents: nor does going to a conversation", search.recents.isEmpty && session.selectedID == "general")

        session.show(.directMessages)
        let area = session.area
        search.text = "  opened  "
        search.open(.message(result))
        check("pick a message: conversation shown, column 2 as it was",
              session.selectedID == "design" && session.area == area && session.openedRow == "r1" && session.composerFocus.id == "design")
        check("recents: opening a message records the search", search.recents == ["opened"] && search.text.isEmpty)

        search.text = "Two"
        search.seeAll()
        check("see all: the Search area with the text, and it is recorded",
              session.area == .search && session.searchText == "Two" && search.recents == ["Two", "opened"])
        search.text = "zzzz nothing"
        search.openHighlighted()
        check("Return with nothing to go to: see all", session.searchText == "zzzz nothing" && search.recents.first == "zzzz nothing")
        for text in ["three", "OPENED", "four", "five", "six"] {
            search.text = text
            search.seeAll()
        }
        check("recents: 5, newest first, no duplicates in any case", search.recents == ["six", "five", "four", "OPENED", "three"])
        check("recents: kept for the account", syntheticSession().quickSearch.recents == search.recents)

        session.show(.directMessages)
        search.open(.recent("four"))
        check("a recent search: back in the field, its messages asked", search.text == "four" && search.loader.activeQuery.text == "four"
            && session.area == .directMessages)
        check("and that alone records nothing", search.recents.first == "six")
        search.escape()

        let other = Session(
            credentials: session.credentials, site: session.site, me: User(id: "someone else", fullName: "Else"), users: [], channels: [],
            unread: [:], notifier: Notifier())
        check("recents: another account has none", other.quickSearch.recents.isEmpty)
        other.stop()

        AppModel().logOut()
        check("recents: logging out removes them",
              LocalSettings.store.object(forKey: QuickSearch.recentsKey) == nil && syntheticSession().quickSearch.recents.isEmpty)
        session.stop()
        search.text = "late"
        search.seeAll()
        check("recents: a stopped session stores nothing", LocalSettings.store.object(forKey: QuickSearch.recentsKey) == nil)
    }

    static func searchTextField(in window: NSWindow) -> QuickSearchTextField? {
        window.contentView?.superview.flatMap { views(QuickSearchTextField.self, in: $0).first }
    }

    /// A release that nothing tracked is still in the queue, where the click of a later check would find it.
    private static func releaseMouse() {
        while let up = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) { NSApp.sendEvent(up) }
    }

    /// Off screen there is no panel. The list goes into the window, where it can be clicked and drawn.
    static func embedSuggestions(of field: QuickSearchTextField) {
        field.suggestions.present = { [weak field] frame in
            guard let field else { return }
            let host = field.suggestions.hosting
            host.removeFromSuperview()
            guard let frame, let window = field.window, let root = window.contentView?.superview else { return }
            host.frame = root.convert(window.convertFromScreen(frame), from: nil)
            root.addSubview(host)
        }
    }

    private static func checkFieldInWindow() async {
        let (session, _) = seededSession(client: SearchFakeSite.client { _ in .init(body: hits("w1", "w2")) })
        session.go(to: "dm1")
        guard let (window, host) = realWindow(session, width: MainView.minimumWidth, height: 600) else { return }
        defer { session.stop() }
        lookKey(window)
        func settle(_ milliseconds: Int = 150) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        await wait(until: { searchTextField(in: window) != nil && window.firstResponder is InputTextView })
        guard let field = searchTextField(in: window) else { return check("field: in the strip", false) }
        embedSuggestions(of: field)
        let search = session.quickSearch
        let list = field.suggestions.hosting
        func composing() -> Bool { (window.firstResponder as? InputTextView)?.channelID == session.selectedID }
        func inField() -> Bool { field.currentEditor() != nil && window.firstResponder === field.currentEditor() }
        func strip() -> CGFloat { window.frame.height - window.contentLayoutRect.maxY }
        func composerFrame() -> CGRect {
            inputs(in: host).first.map { $0.convert($0.bounds, to: nil) } ?? .zero
        }

        check("field: the composer has the keyboard at the start, not the field", composing() && !search.isFocused && list.window == nil)
        let frame = field.convert(field.bounds, to: nil)
        let before = (strip(), composerFrame())
        check("field: 400 points, right of the rail, inside the smallest window (\(frame))",
              frame.width >= 390 && frame.width <= 400 && frame.minX >= AreaList.width && frame.maxX <= MainView.minimumWidth)

        func mouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        /// The release waits in the queue: a text field tracks the mouse until it comes.
        func click(_ point: NSPoint) async {
            NSApp.postEvent(mouse(.leftMouseUp, at: point), atStart: false)
            NSApp.sendEvent(mouse(.leftMouseDown, at: point))
            releaseMouse()
            await settle()
        }
        await click(NSPoint(x: frame.midX, y: frame.midY))
        await wait(until: { search.isFocused && list.window === window })
        check("field: a click gives it the keyboard", inField() && search.isFocused)
        check("field: and the list opens under it", list.window === window && list.frame.width >= 400)
        check("field: the strip is as high as before, and nothing below has moved (\(before.0) \(strip()))",
              strip() == before.0 && composerFrame() == before.1 && abs(strip() - 40) <= 1)

        func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        /// As AppKit does once the input method has had the key. A window off screen has no input method to pass it on.
        func press(_ command: Selector) async {
            (field.currentEditor() as? NSTextView)?.doCommand(by: command)
            await settle(60)
        }
        func type(_ text: String) async {
            (field.currentEditor() as? NSTextView)?.insertText(text, replacementRange: NSRange(location: 0, length: field.stringValue.utf16.count))
            await settle(60)
        }

        let empty = list.frame.height
        await type("de")
        check("field: typing reaches the suggestions", search.text == "de" && search.highlightedID == "c:design")
        await wait("field: messages in the open list") { ids(search, "Messages").count == 2 && list.frame.height > empty }
        check("field: the list ends in the window or below it, never over the strip",
              list.convert(list.bounds, to: nil).maxY <= frame.minY)

        // TypeAnywhere must leave a typed key alone.
        func anywhere(_ view: NSView) -> TypeAnywhereView? { views(TypeAnywhereView.self, in: view).first }
        anywhere(host)?.redirect(key("x", 7))
        check("field: typing with it focused does not go to the composer", inField())

        await press(#selector(NSResponder.moveDown(_:)))
        check("field: ↓ moves the highlight and keeps the keyboard", search.highlightedID == search.rows[1].id && inField())
        await press(#selector(NSResponder.moveUp(_:)))
        check("field: ↑ moves it back", search.highlightedID == "c:design" && inField())

        if let editor = field.currentEditor() as? NSTextView {
            editor.setMarkedText("न", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            let taken = [#selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:))]
                .filter { field.control(field, textView: editor, doCommandBy: $0) }
            check("field: while an input method composes, arrows, Return and Esc are its own",
                  editor.hasMarkedText() && taken.isEmpty && session.selectedID == "dm1" && inField())
            check("field: and so is ⌘Return", !field.performKeyEquivalent(with: key("\r", 36, .command)) && session.area != .search)
            editor.unmarkText()
        } else {
            check("field: has a field editor", false)
        }

        await type("de")
        await press(#selector(NSResponder.cancelOperation(_:)))
        await wait(until: { composing() && !search.isFocused })
        check("field: Esc closes, empties and gives the keyboard to the composer",
              list.window == nil && search.text.isEmpty && field.stringValue.isEmpty && composing() && !search.isFocused)

        // ⌘K and ⌘F.
        session.focusSearchField()
        await wait(until: { search.isFocused })
        check("field: ⌘K and ⌘F give it the keyboard in place", inField() && session.area != .search && !search.wantsFocus)

        await type("des")
        await press(#selector(NSResponder.insertNewline(_:)))
        await wait(until: { composing() && session.selectedID == "design" })
        check("field: Return goes to the best match, composer focused",
              session.selectedID == "design" && composing() && search.text.isEmpty && field.stringValue.isEmpty && list.window == nil)

        session.focusSearchField()
        await wait(until: { search.isFocused })
        await type("quarterly")
        check("field: ⌘Return is taken", window.performKeyEquivalent(with: key("\r", 36, .command)))
        await wait(until: { session.area == .search })
        check("field: and shows all results", session.area == .search && session.searchText == "quarterly" && search.text.isEmpty)
        await settle(300)
        check("field: column 2's search field has the keyboard then", !inField() && !search.isFocused
            && (window.firstResponder as? NSTextView)?.isFieldEditor == true)

        session.show(.directMessages)
        session.go(to: "dm1")
        await wait(until: { composing() })
        // A row by the mouse, in a window of its own as in the app: a click there leaves the field its keyboard.
        let panel = NonKeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        field.suggestions.present = { frame in
            guard let frame else { return panel.orderOut(nil) }
            panel.contentView = list
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
        }
        session.focusSearchField()
        await wait(until: { search.isFocused && panel.isVisible })
        check("field: the window of the list is off screen too", panel.screen == nil)
        await settle()
        // The second of Recent Conversations, under the header.
        let second = search.rows[1].id
        // Through the app's queue, as real ones go: a button takes the release from it.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: list.bounds.midX, y: list.bounds.height - 5 - 24 - 28 - 14), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1)!, atStart: false)
        }
        while let event = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: .now, inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
        await wait(until: { !search.isFocused && composing() })
        check("field: a click on a row opens it", second == "c:\(session.selectedID ?? "")" && !panel.isVisible && composing())
        embedSuggestions(of: field)

        session.focusSearchField()
        await wait(until: { search.isFocused })
        await click(NSPoint(x: window.frame.width - 30, y: window.frame.height / 2))
        await wait(until: { !search.isFocused })
        check("field: losing the keyboard closes the list", !search.isFocused && list.window == nil && !inField())

        window.orderOut(nil)
        window.contentView = nil
    }

    /// Logging out takes the whole view away, and another login gets a new one.
    private static func checkFieldAfterLogout() async {
        let (session, _) = seededSession()
        let model = AppModel()
        model.showForChecks(session)
        let window = OffscreenWindow(
            contentRect: NSRect(x: -30000, y: -30000, width: 1000, height: 600),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unifiedCompact
        let host = NSHostingView(rootView: RootView(model: model))
        host.sceneBridgingOptions = .all
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFrontRegardless()
        guard window.screen == nil else {
            window.orderOut(nil)
            return check("field: the window stays off screen", false)
        }
        lookKey(window)
        await wait(until: { searchTextField(in: window) != nil })
        guard let field = searchTextField(in: window) else { return check("field: in the strip of the app's window", false) }
        embedSuggestions(of: field)
        let search = session.quickSearch
        session.focusSearchField()
        await wait(until: { search.isFocused && field.suggestions.hosting.window === window })
        search.text = "secret"
        model.logOut()
        await wait(until: { !search.isFocused && searchTextField(in: window) == nil })
        check("field: after logout it is gone, with its keyboard and its list",
              searchTextField(in: window) == nil && !search.isFocused && field.suggestions.hosting.window == nil)
        window.orderOut(nil)
        window.contentView = nil
    }
}
#endif
