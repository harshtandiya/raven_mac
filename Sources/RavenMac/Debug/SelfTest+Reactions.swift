#if DEBUG
import AppKit
import RavenKit
import SwiftUI

@Observable
private final class Feed {
    var channelID = "general"
    var items: [TranscriptItem] = []
    @ObservationIgnored var reactions: [String] = []
}

private struct FeedView: View {
    let feed: Feed

    var body: some View {
        TranscriptView(
            channelID: feed.channelID, items: feed.items, users: SelfTest.reactors, channelNames: [:], currentUserID: "me",
            timeZone: .gmt, hasOlder: false, isLoadingOlder: false, firstUnreadID: nil, threads: [:], onlineIDs: [],
            canCreateThread: false,
            actions: TranscriptActions(
                loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in },
                react: { feed.reactions.append("\($0.id) \($1)") }, openThread: { _ in }, openChannel: { _ in },
                openInBrowser: { _ in }, loadData: { _ in SelfTest.logo() }, replyInThread: { _ in }, threadAppeared: { _ in }))
    }
}

extension SelfTest {
    fileprivate static let reactors = Dictionary(uniqueKeysWithValues: [
        ("me", "Alice Tester"), ("bob", "Bob Builder"), ("carol", "Carol"), ("empty@example.com", ""),
    ].map { ($0.0, User(id: $0.0, fullName: $0.1)) })

    /// The card's content alone, for `scripts/ui.sh`: the popover around it is the system's.
    static func reactionCard(_ names: [String], custom: Bool = false) -> AnyView {
        let model = TranscriptModel()
        model.users = Dictionary(uniqueKeysWithValues: names.enumerated().map { ("u\($0)", User(id: "u\($0)", fullName: $1)) })
        model.currentUserID = "u0"
        model.actions = TranscriptActions(
            loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in }, react: { _, _ in },
            openThread: { _ in }, openChannel: { _ in }, openInBrowser: { _ in }, loadData: { _ in SelfTest.logo() },
            replyInThread: { _ in }, threadAppeared: { _ in })
        let reaction = Reaction(
            value: custom ? "/files/party.png" : "👍", key: custom ? "party-parrot" : "👍", isCustom: custom,
            userIDs: names.indices.map { "u\($0)" })
        return AnyView(ReactionCard(reaction: reaction, names: model.reactorNames(reaction), model: model))
    }

    static func checkReactionCard() async {
        func reaction(_ users: [String], _ key: String = "👍") -> Reaction { Reaction(value: key, key: key, userIDs: users) }
        let model = TranscriptModel()
        model.users = reactors
        model.currentUserID = "me"
        func names(_ users: [String]) -> String { model.reactorNames(reaction(users)) }
        check("reactions: I come first, the rest in order", names(["bob", "me", "carol"]) == "You, Bob Builder and Carol")
        check("reactions: one and two people", names(["me"]) == "You" && names(["bob", "carol"]) == "Bob Builder and Carol")
        let others = (1...25).map { "u\($0)@example.com" }
        check("reactions: ten names, then the number of the others",
              names(others) == "u1, u2, u3, u4, u5, u6, u7, u8, u9, u10 and 15 more")
        check("reactions: exactly ten has no \"more\"", names(Array(others.prefix(10))).hasSuffix("u9 and u10"))
        check("reactions: eleven is \"and 1 more\"", names(Array(others.prefix(11))).hasSuffix("u10 and 1 more"))
        check("reactions: me among many is still named", names(others + ["me"]).hasPrefix("You, u1,"))
        check("reactions: an unknown person is the part before the @",
              names(["zed.k@example.com", "empty@example.com", "ghost"]) == "zed.k, empty and ghost")
        check("reactions: the fade is quick, and gone with Reduce Motion",
              ReactionCardPresenter.fadeDuration(reduceMotion: false) <= 0.15 && ReactionCardPresenter.fadeDuration(reduceMotion: true) == 0)

        // A transcript and a composer's stand-in, in a window that is off every screen.
        let feed = Feed()
        func item(_ number: Int, _ reactions: [Reaction]) -> TranscriptItem {
            var message = message(number)
            message.reactions = reactions
            return TranscriptItem(message: message, id: message.id)
        }
        feed.items = (1...30).map { item($0, [reaction(["bob"]), reaction(["me", "carol"], "🎉")]) }
        let window = OffscreenWindow(
            contentRect: NSRect(x: -30000, y: -30000, width: 600, height: 460), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Only this puts it off every screen: the frame given above is moved back onto one.
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        guard !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) })
        else { return check("reactions: the test window is off every screen", false) }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 460))
        let host = NSHostingView(rootView: FeedView(feed: feed))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 60, width: 600, height: 400)
        let composer = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 50))
        composer.string = "half a sentence"
        content.addSubview(host)
        content.addSubview(composer)
        window.contentView = content
        window.orderFrontRegardless()
        lookKey(window)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        func rest(_ milliseconds: Int = 80) async {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(milliseconds))
            host.layoutSubtreeIfNeeded()
        }
        await rest(500)
        guard let table = views(NSTableView.self, in: host).first, let controller = table.delegate as? TranscriptController
        else { return check("reactions: a transcript to check", false) }
        let card = controller.card, scrollView = table.enclosingScrollView!
        // The check stops at the decision: which card for which chip. No popover is ever opened here.
        var shown: ReactionCard?
        card.present = { content, _ in shown = content }
        var pointer: NSPoint?
        controller.pointerLocation = { pointer }
        window.makeFirstResponder(composer)
        composer.setSelectedRange(NSRange(location: 5, length: 1))

        func chips(_ message: String) -> [ChipAnchorView] {
            views(ChipAnchorView.self, in: table).filter { $0.messageID == message }
                .sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        }
        func middle(_ chip: ChipAnchorView) -> NSPoint { chip.convert(NSPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: scrollView) }
        func point(at chip: ChipAnchorView?) {
            pointer = chip.map(middle) ?? NSPoint(x: 300, y: 4)
            controller.updateHover()
        }
        func text() -> String { shown?.names ?? "" }
        func isUp() -> Bool { shown != nil && card.isShown }

        let last = chips("m30")
        guard last.count == 2 else { return check("reactions: two chips on the last message (\(last.count))", false) }
        let (first, second) = (last[0], last[1])
        let rowBefore = table.rect(ofRow: table.numberOfRows - 1), chipBefore = first.convert(first.bounds, to: nil)

        point(at: first)
        check("reactions: nothing at once", !isUp())
        await rest(150)
        check("reactions: nothing after half the delay", !isUp())
        await rest(350)
        check("reactions: the card comes when the pointer rests", isUp() && text() == "Bob Builder")
        await rest(200)
        check("reactions: nothing shifts in the row",
              table.rect(ofRow: table.numberOfRows - 1) == rowBefore && first.convert(first.bounds, to: nil) == chipBefore)
        check("reactions: it hangs on that chip", card.anchor === first)
        // Laid out with no window.
        let crowd = reaction(["me"] + (1...30).map { "someone.with.a.very.long.name.\($0)@example.com" })
        let size = NSHostingController(rootView: ReactionCard(reaction: crowd, names: model.reactorNames(crowd), model: model))
            .sizeThatFits(in: NSSize(width: 2000, height: 2000))
        check("reactions: long and many names wrap in a small card (\(Int(size.width)) x \(Int(size.height)))",
              size.width <= ReactionCard.maxWidth && size.height > 100 && size.height < 400)
        check("reactions: the composer keeps the keyboard and its selection",
              window.firstResponder === composer && composer.selectedRange() == NSRange(location: 5, length: 1))

        point(at: second)
        check("reactions: the next chip shows at once", isUp() && text() == "You and Carol")
        point(at: nil)
        check("reactions: it closes at once when the pointer leaves", !isUp())
        point(at: first)
        check("reactions: across the gap between chips there is no delay", isUp() && text() == "Bob Builder")
        point(at: nil)
        await rest(500)
        point(at: second)
        check("reactions: after a pause it waits again", !isUp())
        await rest(450)

        feed.items[29].message.reactions[1] = reaction(["me", "carol", "bob"], "🎉")
        await rest(200)
        check("reactions: an open card follows the reactions (\(text()))", isUp() && text() == "You, Carol and Bob Builder")
        feed.items[29].message.reactions.remove(at: 1)
        await rest(200)
        check("reactions: it closes when its reaction goes", !isUp())
        feed.items[29].message.reactions.append(reaction(["me", "carol"], "🎉"))
        await rest(300)

        // A real click, first time, with the card open.
        guard let chip = chips("m30").first else { return check("reactions: a chip to click", false) }
        point(at: nil)
        await rest(500)
        point(at: chip)
        await rest(450)
        let wasShown = isUp()
        let spot = chip.convert(NSPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(mouse(.leftMouseUp), atStart: false)
        // Through the application, as a real one goes, so that the card sees it.
        NSApp.sendEvent(mouse(.leftMouseDown))
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) { NSApp.sendEvent(up) }
        await rest(200)
        check("reactions: the first click toggles while the card is open (\(feed.reactions))", wasShown && feed.reactions == ["m30 👍"])
        check("reactions: the click closes the card", !isUp())
        check("reactions: and the composer still has the keyboard", window.firstResponder === composer)
        point(at: chip)
        await rest(450)
        check("reactions: the clicked chip stays quiet", !isUp())
        point(at: nil)
        point(at: chip)
        await rest(450)
        check("reactions: until the pointer has left it", isUp())

        scrollView.contentView.scroll(to: NSPoint(x: 0, y: scrollView.contentView.bounds.minY - 12))
        check("reactions: scrolling closes it", !isUp())
        pointer = nil
        controller.jumpToNewestForChecks()
        await rest(200)

        func open() async -> Bool {
            point(at: nil)
            await rest(400)
            guard let chip = chips("m30").first else { return false }
            point(at: chip)
            await rest(450)
            return isUp()
        }
        var opened = await open()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        check("reactions: a window left behind closes it", opened && !isUp())
        opened = await open()
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: controller.menuStandInForChecks)
        check("reactions: a menu closes it", opened && !isUp())
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: controller.menuStandInForChecks)
        await rest()
        opened = await open()
        pointer = nil
        feed.channelID = "random"
        await rest(200)
        check("reactions: another channel closes it", opened && !isUp())

        check("reactions: VoiceOver gets the same names", model.chipLabel(reaction(["me", "bob"])) == "👍, 2, You and Bob Builder")
    }
}
#endif
