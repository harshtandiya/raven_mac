#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// "Add Reaction" in the real window: real clicks on the button, the real composers, a site in memory.
/// The picker never opens: `present` is replaced, and the pick comes in through `insertText`, as the picker's does.
extension SelfTest {
    static func checkReactionPicker() async {
        let (session, root) = seededSession(client: FakeSite.client())
        let main = "dm1", thread = root.id
        FakeSite.answer("react", "\"Ok\"")
        session.seed((1...30).map { reply($0, in: main) }, in: main)
        session.seed((1...3).map { reply($0, in: thread) }, in: thread)
        session.select(main)
        session.openThread(reply(2, in: main))
        guard let (window, host) = realWindow(
            session, width: MainView.minimumWidth, height: 600, store: UserDefaults(suiteName: "local.raven-mac.picker-check")!)
        else { return check("picker: a window off the screen", false) }
        lookKey(window)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            session.stop()
        }

        let stage = Stage(window: window, host: host)
        func rest(_ milliseconds: Int = 150) async { await stage.rest(milliseconds) }
        func controller(_ conversation: String) -> TranscriptController? { stage.controller(conversation) }
        func input(_ conversation: String) -> InputTextView? { inputs(in: host).first { $0.channelID == conversation } }
        await wait(until: { controller(main) != nil && controller(thread) != nil && input(main) != nil && input(thread) != nil })
        await rest(700)
        guard let channel = controller(main), let side = controller(thread), let composer = input(main), let replies = input(thread)
        else { return check("picker: a channel and a thread, each with a composer", false) }

        var presented: [ReactionPickerView] = []
        for controller in [channel, side] {
            controller.picker.present = { [unowned picker = controller.picker] in presented.append(picker) }
        }

        func click(_ spot: NSPoint) async { await stage.click(spot) }
        func hover(_ id: String, in controller: TranscriptController) async { await stage.hover(id, in: controller) }
        func slot(_ number: Int, of controller: TranscriptController) -> NSPoint { stage.slot(number, of: controller) }
        func add(_ id: String, in controller: TranscriptController) async { await stage.add(id, in: controller) }
        func insert(_ text: Any, into controller: TranscriptController) {
            controller.picker.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        func key(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags = []) async {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            NSApp.sendEvent(event)
            await rest(60)
        }
        var seen = 0
        /// The reactions sent since the last time, as "message emoji".
        func sent() async -> [String] {
            await rest(250)
            let bodies = FakeSite.bodies("react")
            defer { seen = bodies.count }
            return bodies.dropFirst(seen).map { body in
                let fields = (try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]) ?? [:]
                return "\(fields["message_id"] ?? "?") \(fields["reaction"] ?? "?")"
            }
        }
        func draft() -> String { session.drafts[main]?.text ?? "" }
        /// The composer as someone left it: a draft, with two letters selected.
        func write(_ text: String = "half a sentence") async {
            session.drafts[main] = .init(text: text)
            await wait(until: { composer.string == text })
            window.makeFirstResponder(composer)
            composer.setSelectedRange(NSRange(location: 2, length: 2))
        }
        func isAsBefore() -> Bool {
            window.firstResponder === composer && composer.selectedRange() == NSRange(location: 2, length: 2)
                && composer.string == "half a sentence" && draft() == "half a sentence"
        }

        await write()
        let target = "\(main)-29"
        await hover(target, in: channel)
        check("picker: the toolbar is on the message", !channel.toolbar.isHidden && channel.toolbar.rootView.message?.id == target)
        await click(slot(0, of: channel))
        var calls = await sent()
        check("picker: the quick reactions come first (\(calls))", calls == ["\(target) 👍"] && presented.isEmpty)

        let before = channel.toolbar.frame
        await click(slot(4, of: channel))
        check("picker: the button after them asks for the picker, once", presented.count == 1 && presented.first === channel.picker)
        check("picker: and takes the focus from the composer", window.firstResponder === channel.picker)
        check("picker: the picker opens at the button",
              before.insetBy(dx: -1, dy: -1).contains(channel.picker.frame) && abs(channel.picker.frame.midX - (before.minX + 145.5)) < 2
                  && channel.picker.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
                  == window.convertToScreen(channel.picker.convert(channel.picker.bounds, to: nil)))
        check("picker: the view is one the system can type into", channel.picker.inputContext != nil)
        check("picker: nothing shows and nothing is clicked there", channel.picker.hitTest(NSPoint(x: channel.picker.frame.midX, y: channel.picker.frame.midY)) == nil)
        check("picker: the toolbar does not jump", channel.toolbar.frame == before)
        check("picker: no reaction before a pick", await sent().isEmpty)

        // The mouse passes over other rows, messages come in, and the table scrolls far from the one clicked.
        await hover("\(main)-20", in: channel)
        for number in 31...45 { session.handle(.messageCreated(reply(number, in: main))) }
        await rest(300)
        channel.table.scrollRowToVisible(0)
        await rest(300)
        insert("👍🏽", into: channel)
        calls = await sent()
        check("picker: the pick goes to the message that was clicked (\(calls))", calls == ["\(target) 👍🏽"])
        check("picker: the focus, caret and draft are as before", isAsBefore())
        insert("🎉", into: channel)
        check("picker: one pick is one reaction, and none lands in the composer", await sent().isEmpty && isAsBefore())

        channel.jumpToNewestForChecks()
        await rest(300)
        let last = "\(main)-45"
        for emoji in ["👨‍👩‍👧‍👦", "🇮🇳", "1️⃣", "❤️", "🏳️‍🌈"] {
            await add(last, in: channel)
            insert(emoji, into: channel)
            calls = await sent()
            check("picker: \(emoji) arrives whole (\(calls))", calls.map { Array($0.unicodeScalars) } == [Array("\(last) \(emoji)".unicodeScalars)])
        }
        await add(last, in: channel)
        insert(NSAttributedString(string: "🚀"), into: channel)
        check("picker: an attributed emoji is one too", await sent() == ["\(last) 🚀"])
        for text in ["a", "1", "#", "→", "❤", "ab", "😀😀", "hi 😀", "", "<script>"] {
            await add(last, in: channel)
            insert(text, into: channel)
            let calls = await sent()
            check("picker: \"\(text)\" reacts with nothing", calls.isEmpty && isAsBefore())
        }

        // Closed without a pick: the next key is the composer's.
        await add(last, in: channel)
        await key("x", code: 7)
        check("picker: a typed letter goes to the composer, over its selection (\(composer.string))",
              window.firstResponder === composer && composer.string == "hax a sentence" && draft() == composer.string)
        insert("🎉", into: channel)
        check("picker: and there is no reaction any more", await sent().isEmpty)
        for (name, characters, code, expected) in [
            ("space", " ", UInt16(49), "ha  a sentence"), ("Delete", "\u{7f}", 51, "ha a sentence"),
        ] {
            await write()
            await add(last, in: channel)
            await key(characters, code: code)
            check("picker: \(name) is not lost (\(composer.string))", window.firstResponder === composer && composer.string == expected)
        }
        await write()
        session.reply(to: reply(40, in: main))
        await rest()
        await add(last, in: channel)
        await key("\u{1b}", code: 53)
        check("picker: Esc still works, and drops the quoted reply", window.firstResponder === composer && session.drafts[main]?.replyTo == nil)

        await write()
        await add(last, in: channel)
        let shortcut = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
        _ = window.performKeyEquivalent(with: shortcut)
        check("picker: a shortcut goes where the focus was", isAsBefore())
        insert("🎉", into: channel)
        check("picker: and ends the pick", await sent().isEmpty)

        await add(last, in: channel)
        await click(channel.scrollView.convert(NSPoint(x: 6, y: channel.scrollView.bounds.midY), to: nil))
        check("picker: a click elsewhere ends it", isAsBefore())
        insert("🎉", into: channel)
        check("picker: with no reaction", await sent().isEmpty)
        await add(last, in: channel)
        // By hand: a text view ignores a made-up first click in a window that is not truly key.
        window.makeFirstResponder(replies)
        check("picker: focus that something else takes stays there", window.firstResponder === replies)
        insert("🎉", into: channel)
        check("picker: and reacts with nothing", await sent().isEmpty && draft() == "half a sentence")

        // Twice in a row without a pick: the focus still goes back to where it came from.
        await write()
        await add(last, in: channel)
        channel.picker.open { _ in }
        insert("a", into: channel)
        check("picker: opening it twice keeps where it came from", isAsBefore())
        _ = await sent()

        // The thread has its own button, message and composer.
        session.drafts[thread] = .init(text: "to the thread")
        await wait(until: { replies.string == "to the thread" })
        window.makeFirstResponder(replies)
        replies.setSelectedRange(NSRange(location: 3, length: 0))
        presented = []
        let reply3 = "\(thread)-3"
        await add(reply3, in: side)
        check("picker: the thread's button opens its own", presented.count == 1 && presented.first === side.picker)
        insert("👏", into: side)
        calls = await sent()
        check("picker: in a thread, its message and its composer (\(calls))",
              calls == ["\(reply3) 👏"] && window.firstResponder === replies && replies.selectedRange() == NSRange(location: 3, length: 0)
                  && replies.string == "to the thread")

        // Both toolbars at the narrowest the columns get.
        for (name, controller, id, width) in [
            ("channel", channel, last, PaneWidths.conversationMinimum), ("thread", side, reply3, PaneWidths.threadLimits.lowerBound),
        ] {
            await hover(id, in: controller)
            let size = controller.toolbar.fittingSize, frame = controller.toolbar.frame
            // It sits 16 in from the right. With room for one more button, the one that edits.
            check("picker: the \(name) toolbar fits \(Int(width)) points (\(Int(size.width)) wide)", size.width + 32 + 16 <= width)
            check("picker: and lies inside the \(name) as it is here (\(Int(frame.minX)) of \(Int(controller.scrollView.frame.width)))",
                  !controller.toolbar.isHidden && frame.minX >= 0 && frame.maxX <= controller.scrollView.frame.width)
        }

        // Nothing to react to any more.
        await write()
        await add(last, in: channel)
        session.handle(.messageDeleted(channelID: main, messageID: last))
        await rest(300)
        insert("🎉", into: channel)
        check("picker: a message deleted before the pick gets nothing", await sent().isEmpty && isAsBefore())

        FakeSite.answer("react", nil)
        await add("\(main)-44", in: channel)
        insert("🎉", into: channel)
        _ = await sent()
        await wait(until: { session.notice?.hasPrefix("Couldn't react.") == true })
        check("picker: a failed call says so, as the quick ones do (\(session.notice ?? "nothing"))",
              session.notice?.hasPrefix("Couldn't react.") == true)
        FakeSite.answer("react", "\"Ok\"")

        await add("\(main)-44", in: channel)
        session.select("design")
        await rest(300)
        insert("🎉", into: channel)
        check("picker: another conversation gets nothing", await sent().isEmpty)

        session.select(main)
        await wait(until: { controller(main) != nil })
        await rest(500)
        guard let again = controller(main) else { return check("picker: the channel again", false) }
        again.picker.present = {}
        await add("\(main)-44", in: again)
        let waiting = again.picker
        check("picker: open before logging out", window.firstResponder === waiting)
        window.contentView = nil
        try? await Task.sleep(for: .milliseconds(300))
        waiting.insertText("🎉", replacementRange: NSRange(location: NSNotFound, length: 0))
        try? await Task.sleep(for: .milliseconds(300))
        check("picker: nothing after the window's content is gone", FakeSite.bodies("react").count == seen)
    }

    /// Alice picks in her real window, through the picker's `insertText`. Bob's own session has to see that emoji.
    static func checkReactionPickerLive(_ aliceLogin: Credentials, _ bobLogin: Credentials, dm: String) async {
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier())
        else { return check("picker live: both sessions open", false) }
        alice.start()
        bob.start()
        defer {
            alice.stop()
            bob.stop()
        }
        bob.select(dm)
        await wait("picker live: bob has the DM") { bob.windows[dm]?.isLoaded == true }
        // Subscriptions have no confirmation.
        try? await Task.sleep(for: .seconds(2))
        guard let sent = try? await bob.client.send(html: "<p>selftest react to me</p>", to: dm)
        else { return check("picker live: bob can send", false) }
        alice.select(dm)
        guard let (window, host) = realWindow(
            alice, width: 1000, height: 600, store: UserDefaults(suiteName: "local.raven-mac.picker-check")!)
        else { return check("picker live: a window off the screen", false) }
        lookKey(window)
        let stage = Stage(window: window, host: host)
        await wait("picker live: alice sees the message") {
            stage.controller(dm)?.rows.contains { $0.item?.message.id == sent.id } == true
        }
        await stage.rest(1000)
        guard let controller = stage.controller(dm) else { return check("picker live: a transcript", false) }
        controller.picker.present = {}

        func bobSees() -> [Reaction] { bob.items(in: dm).first { $0.message.id == sent.id }?.message.reactions ?? [] }
        func pick(_ emoji: String) async {
            await stage.add(sent.id, in: controller)
            check("picker live: the button takes the focus", window.firstResponder === controller.picker)
            controller.picker.insertText(emoji, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        // A skin tone, a family, the longest kind of sequence, a flag, a keycap and a selector.
        for emoji in ["👍🏽", "👨‍👩‍👧‍👦", "👩🏽‍❤️‍💋‍👨🏻", "🏴󠁧󠁢󠁥󠁮󠁧󠁿", "1️⃣", "❤️"] {
            await pick(emoji)
            await wait("picker live: bob sees alice's \(emoji)") {
                bobSees().map { Array($0.value.unicodeScalars) } == [Array(emoji.unicodeScalars)]
                    && bobSees().first?.userIDs == [alice.me.id]
            }
            // Her own app has it too, so the second pick is the toggle a person would make.
            await wait("picker live: alice has it as well") {
                alice.items(in: dm).first { $0.message.id == sent.id }?.message.reactions.isEmpty == false
            }
            await pick(emoji)
            await wait("picker live: picking \(emoji) again takes it away") { bobSees().isEmpty }
        }
        window.orderOut(nil)
        window.contentView = nil
        await delete([sent.id], as: bob)
    }

    /// For `scripts/ui.sh`: the pointer rests on a message.
    static func showToolbar(on id: String, in window: NSWindow, _ host: NSView) async {
        let stage = Stage(window: window, host: host)
        guard let controller = stage.controller(holding: id) else { return check("no message \(id) to hover", false) }
        await stage.hover(id, in: controller)
    }

    /// The window of a check, and what a person does in it.
    private struct Stage {
        let window: NSWindow
        let host: NSView

        func rest(_ milliseconds: Int = 150) async {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(milliseconds))
            host.layoutSubtreeIfNeeded()
        }

        func controller(_ conversation: String) -> TranscriptController? {
            controllers.first { $0.rows.contains { $0.item?.message.channelID == conversation } }
        }

        func controller(holding id: String) -> TranscriptController? {
            controllers.first { $0.rows.contains { $0.item?.message.id == id } }
        }

        private var controllers: [TranscriptController] {
            SelfTest.views(TranscriptNSTableView.self, in: host).compactMap { $0.delegate as? TranscriptController }
        }

        func click(_ spot: NSPoint) async {
            func mouse(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(
                    with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            NSApp.postEvent(mouse(.leftMouseUp), atStart: false)
            // Through the application, as a real one goes, so that the monitors see it.
            NSApp.sendEvent(mouse(.leftMouseDown))
            if let up = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) { NSApp.sendEvent(up) }
            await rest()
        }

        /// The pointer on a message, so that the toolbar is on it.
        func hover(_ id: String, in controller: TranscriptController) async {
            guard let row = controller.rows.firstIndex(where: { $0.item?.message.id == id }) else { return }
            controller.table.scrollRowToVisible(row)
            await rest()
            let rect = controller.table.convert(controller.table.rect(ofRow: row), to: controller.scrollView)
            controller.pointerLocation = { NSPoint(x: rect.midX, y: rect.midY) }
            controller.updateHover()
            await rest()
        }

        /// Buttons are 31 wide and 1 apart, behind 2 of padding.
        func slot(_ number: Int, of controller: TranscriptController) -> NSPoint {
            controller.toolbar.convert(NSPoint(x: 2 + CGFloat(number) * 32 + 15.5, y: controller.toolbar.bounds.midY), to: nil)
        }

        /// A real click on "Add Reaction", the button after the four quick ones.
        func add(_ id: String, in controller: TranscriptController) async {
            await hover(id, in: controller)
            await click(slot(4, of: controller))
        }
    }
}
#endif
