#if DEBUG
import AppKit
import RavenKit
import SwiftUI

extension SelfTest {
    /// Messages with every part of a row that can be clicked: a quote, a file, a link, reactions and a thread.
    static func hoverTranscript(filler: Int = 0) -> TranscriptView {
        let session = syntheticSession()
        func full(_ id: String, _ minute: Int) -> Message {
            Message(
                id: id, channelID: "general", authorID: "u1", kind: .file,
                html: #"<p>Numbers are at <a href="https://frappe.io">frappe.io</a></p>"#,
                plainText: "Numbers are at frappe.io", createdAt: "2026-12-31 10:\(minute):00.000000",
                filePath: "/private/files/Quarterly-Report.pdf", fileSize: 1_240_000,
                reactions: [
                    Reaction(value: "👍", key: "👍", userIDs: ["u2"]),
                    Reaction(value: "🎉", key: "🎉", userIDs: [session.me.id, "u2"]),
                ],
                quote: .init(messageID: "m0", authorID: "u2", preview: "Which database should we use?"), isThread: true,
                links: "https://frappe.io\n")
        }
        let messages = (0..<filler).map { message($0 + 1, by: "u2") } + [full("h1", 40), full("h2", 50)]
        var actions = TranscriptActions(
            loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in }, react: { _, _ in },
            openThread: { _ in }, openChannel: { _ in }, openInBrowser: { _ in }, loadData: { _ in SelfTest.logo() },
            replyInThread: { _ in }, threadAppeared: { _ in })
        actions.files = session.attachments
        let summary = ThreadSummary(memberIDs: ["u1", "u2"], replyCount: 3)
        return TranscriptView(
            channelID: "general", items: messages.map { TranscriptItem(message: $0, id: $0.id) }, users: session.users,
            channelNames: session.channelNames, currentUserID: session.me.id, timeZone: .gmt, hasOlder: false,
            isLoadingOlder: false, firstUnreadID: nil, threads: ["h1": summary, "h2": summary], onlineIDs: [],
            canCreateThread: false, linkPreviews: ["https://frappe.io": sampleFrappePreview(image: nil)], actions: actions)
    }

    static func checkPartHover() async {
        let window = OffscreenWindow(
            contentRect: NSRect(x: -30000, y: -30000, width: 600, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        guard !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) })
        else { return check("hover: the test window is off every screen", false) }
        let host = NSHostingView(rootView: hoverTranscript(filler: 20))
        host.sizingOptions = []
        window.contentView = host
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
        else { return check("hover: a transcript to check", false) }
        let model = controller.modelForChecks, scrollView = table.enclosingScrollView!
        var pointer: NSPoint?
        controller.pointerLocation = { pointer }

        func part(_ message: String, _ name: String) -> String { TranscriptModel.part(message, name) }
        func anchor(_ message: String, _ name: String) -> PartAnchorView? {
            views(PartAnchorView.self, in: table).first { $0.part == part(message, name) }
        }
        func spot(_ message: String, _ name: String, x: CGFloat? = nil) -> NSPoint? {
            anchor(message, name).map { $0.convert(NSPoint(x: x ?? $0.bounds.midX, y: $0.bounds.midY), to: scrollView) }
        }
        func move(_ point: NSPoint?) async {
            pointer = point
            controller.updateHover()
            await rest()
        }
        let row = "h2"

        let names = ["quote", "file", "save", "link", "reaction 👍", "reaction 🎉", "thread"]
        guard names.allSatisfy({ anchor(row, $0) != nil }) else { return check("hover: every part says where it is", false) }
        check("hover: nothing without a pointer", model.hoveredParts.isEmpty)
        for name in names {
            // The file card is wide, and its button is a part of its own.
            await move(spot(row, name, x: name == "file" ? 60 : nil))
            let expected = name == "save" ? ["file", "save"] : [name]
            check("hover: \(name) alone, in the hovered row (\(model.hoveredParts.count))",
                  model.hoveredParts == Set(expected.map { part(row, $0) }) && model.hoveredID == "message \(row)")
        }

        await move(spot(row, "file", x: 60))
        let root = window.contentView!
        let hit = pointer.flatMap { root.hitTest(scrollView.convert($0, to: root.superview)) }
        check("hover: the file card's click, drag and menu are still AppKit's", hit is AttachmentSourceView)

        await move(spot(row, "thread").map { NSPoint(x: 500, y: $0.y) })
        check("hover: beside a part, the row only", model.hoveredParts.isEmpty && model.hoveredID == "message \(row)")
        await move(spot(row, "reaction 👍"))
        await move(spot("h1", "reaction 👍"))
        check("hover: the other message's same chip, not both", model.hoveredParts == [part("h1", "reaction 👍")])
        await move(nil)
        check("hover: gone with the row's hover", model.hoveredParts.isEmpty && model.hoveredID == nil)

        // SwiftUI would keep this one: the list moves a little under a resting pointer, and the row is still the same.
        await move(spot(row, "reaction 👍"))
        let before = model.hoveredParts
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: scrollView.contentView.bounds.minY - 30))
        await rest(150)
        // The link card, above the chips, is under the pointer now.
        check("hover: a scroll under a resting pointer takes it to what is there now",
              before == [part(row, "reaction 👍")] && model.hoveredParts == [part(row, "link")] && model.hoveredID == "message \(row)")
        controller.jumpToNewestForChecks()
        await rest(150)
        check("hover: and brings it back", model.hoveredParts == before)

        guard let index = controller.rows.firstIndex(where: { $0.id == "message \(row)" })
        else { return check("hover: a row to measure", false) }
        let width = table.tableColumns[0].width
        func height() -> CGFloat { controller.measureForChecks(controller.rows[index], width: width, fresh: true) }
        await move(nil)
        let plain = height(), rect = table.rect(ofRow: index)
        model.hoveredParts = Set(names.map { part(row, $0) })
        model.hoveredID = "message \(row)"
        await rest()
        check("hover: a row is as high with it as without (\(plain))", height() == plain && table.rect(ofRow: index) == rect)
    }
}
#endif
