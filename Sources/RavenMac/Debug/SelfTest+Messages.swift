#if DEBUG
import AppKit
import RavenKit
import SwiftUI

@Observable
private final class Feed {
    var items: [TranscriptItem] = []
}

private struct FeedView: View {
    let feed: Feed

    var body: some View {
        TranscriptView(
            channelID: "general", items: feed.items, users: [:], channelNames: [:], currentUserID: "me", timeZone: .gmt,
            hasOlder: false, isLoadingOlder: false, firstUnreadID: nil, threads: [:], onlineIDs: [], canCreateThread: false,
            actions: TranscriptActions(
                loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in }, react: { _, _ in },
                openThread: { _ in }, openChannel: { _ in }, openInBrowser: { _ in },
                loadData: { _ in throw CancellationError() }, replyInThread: { _ in }, threadAppeared: { _ in }))
    }
}

extension SelfTest {
    static func checkMessages() async {
        func thumbs(_ users: String...) -> Reaction { Reaction(value: "👍", key: "👍", userIDs: users) }
        var plain = message(1), one = message(1), two = message(1)
        one.reactions = [thumbs("bob")]
        two.reactions = [thumbs("bob", "me")]
        let chip = TranscriptModel.chip("m1", "👍")
        check("messages: a new chip moves", TranscriptController.movingChips(from: plain, to: one) == [chip])
        check("messages: a changed count moves", TranscriptController.movingChips(from: one, to: two) == [chip])
        plain.isEdited = true
        check("messages: an edit moves no chip", TranscriptController.movingChips(from: message(1), to: plain).isEmpty)
        check("messages: a chip that went moves nothing", TranscriptController.movingChips(from: one, to: message(1)).isEmpty)

        let new = Entrance.start(isNew: true, scale: 0.9, reduceMotion: false)
        let reduced = Entrance.start(isNew: true, scale: 0.9, reduceMotion: true)
        let old = Entrance.start(isNew: false, scale: 0.9, reduceMotion: false)
        check("messages: new comes in from small and clear", new == (0, 0.9))
        check("messages: with Reduce Motion it only fades", reduced == (0, 1))
        check("messages: what was there does not move", old == (1, 1))

        // A transcript in a window that is never shown.
        let feed = Feed()
        feed.items = (1...60).map { number in
            var message = message(number)
            message.reactions = [thumbs("bob")]
            return TranscriptItem(message: message, id: message.id)
        }
        let window = offscreenWindow(FeedView(feed: feed), width: 600, height: 400)
        defer { window.contentView = nil }
        guard let host = window.contentView, let table = views(NSTableView.self, in: host).first,
              let controller = table.delegate as? TranscriptController
        else { return check("messages: a transcript to check", false) }
        let model = controller.modelForChecks
        func rest(_ milliseconds: Int = 80) async {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(milliseconds))
            host.layoutSubtreeIfNeeded()
        }
        /// Another user joins the reaction of one message. The chips that would move, at once.
        func react(_ index: Int, by user: String) async -> Set<String> {
            feed.items[index].message.reactions[0].userIDs.append(user)
            await rest(30)
            return model.movingChips
        }

        await rest(300)
        check("messages: nothing moves when a channel loads", model.movingChips.isEmpty)
        var moved = await react(59, by: "u1")
        check("messages: a reaction on a row in view moves its chip", moved == [TranscriptModel.chip("m60", "👍")])
        await wait(until: { model.movingChips.isEmpty })
        check("messages: and only once", model.movingChips.isEmpty)
        moved = await react(0, by: "u1")
        check("messages: a reaction out of view moves nothing", moved.isEmpty)
        table.scrollRowToVisible(0)
        await rest(200)
        check("messages: nothing moves when a row scrolls into view", model.movingChips.isEmpty)
        table.scrollRowToVisible(controller.rows.count - 1)
        await wait(until: { NSLocationInRange(controller.rows.count - 1, table.rows(in: table.visibleRect)) })
        host.layoutSubtreeIfNeeded()

        model.react(feed.items[59].message, "👍", event: .keyDown)
        moved = await react(59, by: "u2")
        check("messages: a reaction made with a key does not move", moved.isEmpty)
        model.react(feed.items[59].message, "👍", event: .leftMouseUp)
        moved = await react(59, by: "u3")
        check("messages: one made with a click does", !moved.isEmpty)
    }
}
#endif
