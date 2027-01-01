#if DEBUG
import AppKit
import os
@testable import RavenKit
import SwiftUI

extension SelfTest {
    static func checkLinks() async {
        await checkLinkPreviewSidecarAndBatching()
        await checkLinkPreviewFailureBackoff()
        await checkLinkPreviewInFlightRace()
        await checkLinkPreviewRealtimeAndHide()
        await checkLinkPreviewRulesAndHostileCards()
        await checkLinkPreviewHeightsAndScroll()
        await checkLinkPreviewConsistency()
        await checkLinkPreviewMenuAndAccessibility()
    }

    static func sampleBannerPNG(width: Int = 320, height: Int = 180) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(srgbRed: 0.12, green: 0.34, blue: 0.62, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSColor(srgbRed: 0.92, green: 0.96, blue: 1.0, alpha: 0.9).setFill()
        NSBezierPath(roundedRect: NSRect(x: 24, y: 24, width: width - 48, height: height - 48), xRadius: 14, yRadius: 14).fill()
        NSColor(srgbRed: 0.12, green: 0.34, blue: 0.62, alpha: 0.35).setFill()
        NSBezierPath(roundedRect: NSRect(x: 42, y: height / 2, width: width - 120, height: 18), xRadius: 6, yRadius: 6).fill()
        NSBezierPath(roundedRect: NSRect(x: 42, y: height / 2 - 28, width: width - 160, height: 12), xRadius: 5, yRadius: 5).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }

    static func sampleFrappePreview(image: String? = "https://frappe.io/files/selftest-banner.png") -> LinkPreview {
        LinkPreview(
            url: "https://frappe.io/", provider: "Frappe", status: .fetched,
            title: "Frappe: Open Source Software",
            description: "We are a remote technology company committed to building excellent applications and services.",
            image: image, imageWidth: 1280, imageHeight: 720, siteName: "frappe.io")
    }

    private static func linkMessage(_ id: String, channel: String = "general", by author: String = "u1", rawURL: String, hidden: Bool = false) -> Message {
        Message(
            id: id, channelID: channel, authorID: author,
            html: #"<p>See <a href="\#(rawURL)">\#(rawURL)</a></p>"#,
            plainText: "See \(rawURL)", createdAt: "2026-12-31 10:00:\(String(format: "%02d", abs(id.hashValue % 59))).000000",
            links: "\(rawURL)\n", hideLinkPreview: hidden)
    }

    private static func checkLinkPreviewSidecarAndBatching() async {
        let client = FakeSite.client()
        FakeSite.answer("get_messages", """
        {
          "messages": [
            {"name": "m1", "channel_id": "general", "owner": "u1", "creation": "2026-12-31 10:00:01",
             "text": "<p><a href=\\"https://a.example\\">a</a></p>", "links": "https://a.example\\n"},
            {"name": "m2", "channel_id": "general", "owner": "u1", "creation": "2026-12-31 10:00:02",
             "text": "<p><a href=\\"https://missing.example\\">b</a></p>", "links": "https://missing.example\\n"}
          ],
          "has_old_messages": false,
          "previews": {
            "https://a.example": {"url": "https://a.example/", "provider": "Other", "status": "Fetched", "title": "Site A", "description": "Desc", "image": "", "image_width": 0, "image_height": 0, "site_name": "a.example"},
            "https://missing.example": null
          }
        }
        """)
        let session = syntheticSession(client: client)
        session.load("general")
        await session.waitForLoad("general")
        try? await Task.sleep(for: .milliseconds(160))
        check("links: page side-car renders cards with zero extra get_previews requests",
              FakeSite.count("get_previews") == 0 && session.linkPreviews["https://a.example"]??.title == "Site A"
                  && session.linkPreviews.keys.contains("https://missing.example"))

        // Three live messages with links -> ONE batched get_previews call
        FakeSite.answer("get_previews", """
        {
          "https://one.example": {"url": "https://one.example/", "provider": "Other", "status": "Fetched", "title": "One", "description": "", "image": "", "image_width": 0, "image_height": 0, "site_name": "one.example"},
          "https://two.example": {"url": "https://two.example/", "provider": "Other", "status": "Fetched", "title": "Two", "description": "", "image": "", "image_width": 0, "image_height": 0, "site_name": "two.example"},
          "https://three.example": null
        }
        """)
        session.handle(.messageCreated(linkMessage("l1", rawURL: "https://one.example")))
        session.handle(.messageCreated(linkMessage("l2", rawURL: "https://two.example")))
        session.handle(.messageCreated(linkMessage("l3", rawURL: "https://three.example")))
        session.handle(.messageCreated(linkMessage("l4", rawURL: "https://one.example"))) // duplicate URL
        await wait("links: live messages batch into a single get_previews call") {
            FakeSite.count("get_previews") == 1 && session.linkPreviews["https://two.example"]??.title == "Two"
        }
        check("links: duplicate live link shares the single batch and stores null",
              FakeSite.count("get_previews") == 1 && session.linkPreviews.keys.contains("https://three.example"))
        session.stop()
    }

    private static func checkLinkPreviewFailureBackoff() async {
        let client = FakeSite.client()
        FakeSite.answer("get_previews", nil) // 500
        let session = syntheticSession(client: client)
        session.seed([linkMessage("f1", rawURL: "https://fail.example")], in: "general")
        let msg = linkMessage("f1", rawURL: "https://fail.example")
        session.requestPreviews(for: [msg])
        await wait("links: failing batch runs once") { session.failedPreviewURLsForChecks.contains("https://fail.example") }
        let afterFail = FakeSite.count("get_previews")
        // Re-requesting repeatedly must not retry endlessly
        for _ in 0..<5 { session.requestPreviews(for: [msg]) }
        try? await Task.sleep(for: .milliseconds(200))
        check("links: failing batch is not repeated without end", FakeSite.count("get_previews") == afterFail && afterFail == 1)

        // Reconnect clears failed set so a future attempt can succeed
        FakeSite.answer("get_previews", """
        {"https://fail.example": {"url": "https://fail.example/", "provider": "Other", "status": "Fetched", "title": "Recovered", "description": "", "image": "", "image_width": 0, "image_height": 0, "site_name": "fail.example"}}
        """)
        session.handle(.connected(isReconnect: true))
        session.requestPreviews(for: [msg])
        await wait("links: reconnect allows failed batch to retry") {
            session.linkPreviews["https://fail.example"]??.title == "Recovered"
        }
        session.stop()
    }

    private static func checkLinkPreviewInFlightRace() async {
        let client = FakeSite.client()
        let session = syntheticSession(client: client)
        let raw = "https://inflight.example"
        let msg = linkMessage("if1", rawURL: raw)
        FakeSite.hold("get_previews")
        session.handle(.messageCreated(msg))
        session.seed([msg], in: "general")
        session.requestPreviews(for: [msg])
        await wait("links: in-flight get_previews call 1 sent") { FakeSite.count("get_previews") == 1 }

        // Realtime event arrives WHILE call #1 is still in flight.
        session.handle(.linkPreviewsUpdated(channelID: "general", previews: [
            LinkPreview(url: "https://inflight.example/", provider: "Other", status: .fetched, title: "InFlight Card", siteName: "inflight.example"),
        ]))
        // Call #1 finishes late with null — must trigger exactly ONE follow-up call.
        FakeSite.release("get_previews", #"{"https://inflight.example": null}"#, at: 0)
        await wait("links: in-flight race triggers follow-up get_previews call 2") { FakeSite.count("get_previews") == 2 }
        FakeSite.release("get_previews", #"{"https://inflight.example": {"url": "https://inflight.example/", "provider": "Other", "status": "Fetched", "title": "InFlight Card", "description": "", "image": "", "image_width": 0, "image_height": 0, "site_name": "inflight.example"}}"#, at: 0)
        await wait("links: in-flight race delivers card on call 2") {
            session.linkPreviews[raw]??.title == "InFlight Card"
        }
        try? await Task.sleep(for: .milliseconds(150))
        check("links: in-flight race makes exactly 2 calls", FakeSite.count("get_previews") == 2)
        session.stop()
    }

    private static func checkLinkPreviewRealtimeAndHide() async {
        let client = FakeSite.client()
        let session = syntheticSession(client: client)
        let raw = "https://frappe.io"
        let msg = linkMessage("r1", by: session.me.id, rawURL: raw)
        session.seed([msg], in: "general")
        session.setPreviewForChecks(nil, for: raw) // server originally returned null

        FakeSite.answer("get_previews", """
        {"https://frappe.io": {"url": "https://frappe.io/", "provider": "Frappe", "status": "Fetched", "title": "Frappe Live", "description": "Hello", "image": "", "image_width": 0, "image_height": 0, "site_name": "frappe.io"}}
        """)
        session.handle(.linkPreviewsUpdated(channelID: "general", previews: [
            LinkPreview(url: "https://frappe.io/", provider: "Frappe", status: .fetched, title: "Frappe Live", siteName: "frappe.io"),
        ]))
        await wait("links: link_previews_updated re-asks get_previews for raw null links") {
            session.linkPreviews[raw]??.title == "Frappe Live"
        }

        // Sender hides preview -> optimistic flip, server 403 rolls back
        FakeSite.answer("hide_link_preview", nil)
        session.setLinkPreviewHidden(true, on: msg)
        check("links: hide_link_preview updates optimistically", session.windows["general"]?.items.first?.message.hideLinkPreview == true)
        await wait("links: failed hide_link_preview rolls back") {
            session.windows["general"]?.items.first?.message.hideLinkPreview == false && session.notice != nil
        }

        // Live message_edited updates hideLinkPreview and links
        session.handle(.messageEdited(MessageEdit(
            channelID: "general", messageID: "r1",
            html: #"<p><a href="https://edited.example">edited</a></p>"#, plainText: "edited",
            isEdited: true, isThread: false, reactions: [], links: "https://edited.example\n", hideLinkPreview: true)))
        let edited = session.windows["general"]?.items.first?.message
        check("links: message_edited updates links and hideLinkPreview",
              edited?.links == "https://edited.example\n" && edited?.hideLinkPreview == true)
        session.stop()
    }

    private static func checkLinkPreviewRulesAndHostileCards() async {
        let previewTall = LinkPreview(
            url: "https://tall.example/", provider: "Other", status: .fetched,
            title: "<b>HTML</b> " + String(repeating: "long ", count: 1000) + "\u{202E}rtl",
            description: String(repeating: "desc ", count: 1000),
            image: "https://tall.example/pic.png", imageWidth: 1, imageHeight: 100_000, siteName: "tall.example")
        let tallSize = LinkPreviewMetrics.imageSize(for: previewTall, cardWidth: 480)
        check("links: 1x100000 image is clamped to sane bounds",
              tallSize.width >= 36 && tallSize.width <= 120 && tallSize.height <= 256)

        let narrowSize = LinkPreviewMetrics.imageSize(for: previewTall, cardWidth: 240)
        check("links: narrow column stacks image with bounded height",
              narrowSize.width == 240 && narrowSize.height <= LinkPreviewMetrics.narrowImageMaxHeight)

        let hostileView = LinkPreviewCard(
            messageLink: "https://tall.example/", preview: previewTall, siteURL: nil) { _ in Data("not an image".utf8) }
        let host = NSHostingController(rootView: hostileView.frame(width: 480))
        let fitted = host.sizeThatFits(in: NSSize(width: 480, height: CGFloat.greatestFiniteMagnitude))
        check("links: hostile card stays well-formed and bounded",
              fitted.width <= 512 && fitted.height > 40 && fitted.height < 400)

        let hidden = linkMessage("h1", rawURL: "https://frappe.io", hidden: true)
        check("links: hidden preview yields no previewLink", hidden.previewLink() == nil)
        let mail = linkMessage("m1", rawURL: "mailto:a@b.com")
        check("links: mailto yields no previewLink", mail.previewLink() == nil)

        // Unified card look: Frappe and Other with identical content and image dims render identically.
        let pFrappe = LinkPreview(url: "https://frappe.io/", provider: "Frappe", title: "Same", description: "Desc", image: "https://frappe.io/a.png", imageWidth: 1200, imageHeight: 630, siteName: "frappe.io")
        let pOther = LinkPreview(url: "https://other.io/", provider: "Other", title: "Same", description: "Desc", image: "https://other.io/a.png", imageWidth: 1200, imageHeight: 630, siteName: "frappe.io")
        let hFrappe = NSHostingController(rootView: LinkPreviewCard(messageLink: "https://frappe.io", preview: pFrappe, siteURL: nil, loadImage: nil))
            .sizeThatFits(in: NSSize(width: 480, height: CGFloat.greatestFiniteMagnitude)).height
        let hOther = NSHostingController(rootView: LinkPreviewCard(messageLink: "https://other.io", preview: pOther, siteURL: nil, loadImage: nil))
            .sizeThatFits(in: NSSize(width: 480, height: CGFloat.greatestFiniteMagnitude)).height
        check("links: all providers share one layout and height",
              LinkPreviewMetrics.placement(for: pFrappe, cardWidth: 480) == .bannerTop
                  && LinkPreviewMetrics.placement(for: pOther, cardWidth: 480) == .bannerTop
                  && hFrappe == hOther)

        // 1,000 messages decoded with `"links": null` must NOT fall back to parsing HTML.
        let json = """
        {"name": "nl", "channel_id": "general", "owner": "u1", "creation": "2026-12-31 10:00:00",
         "text": "<p>No links according to server <a href=\\"https://should-not-parse.example\\">x</a></p>",
         "links": null}
        """
        let decoded = Message(WireObject(json)!)
        check("links: server links:null decoded as empty string skips HTML fallback",
              decoded?.links == "" && decoded?.firstPreviewableLink() == nil)
        let batch = (0..<1000).map { i in
            Message(id: "nl\(i)", channelID: "general", authorID: "u1",
                    html: "<p>" + String(repeating: "plain text ", count: 20) + #"<a href="https://skip.example">x</a></p>"#,
                    plainText: "plain", createdAt: "2026-12-31 10:00:00", links: "")
        }
        let start = ContinuousClock.now
        let found = batch.compactMap { $0.firstPreviewableLink() }
        let elapsed = ContinuousClock.now - start
        check("links: 1,000 rows with links:\"\" skip HTML parsing quickly (\(elapsed))",
              found.isEmpty && elapsed < .milliseconds(50))
    }

    private static func checkLinkPreviewHeightsAndScroll() async {
        let session = syntheticSession()
        let raw = "https://frappe.io"
        let msgs = (1...25).map { i in
            var m = SelfTest.message(i, by: "u1", i == 20 ? "Look: \(raw)" : "Message \(i)")
            m.id = "hm\(i)"
            if i == 20 { m.links = "\(raw)\n"; m.html = #"<p>Look: <a href="\#(raw)">\#(raw)</a></p>"# }
            return m
        }
        session.seed(msgs, in: "general")
        session.select("general")

        let cardBefore = NSHostingController(rootView: LinkPreviewCard(
            messageLink: raw, preview: sampleFrappePreview(), siteURL: nil, loadImage: nil))
        let measuredBefore = cardBefore.sizeThatFits(in: NSSize(width: 480, height: CGFloat.greatestFiniteMagnitude)).height.rounded(.up)

        // With image loaded in cache
        let imgURL = "https://frappe.io/files/selftest-banner.png"
        _ = await ImageStore.image(imgURL, maxPixels: 1024) { _ in sampleBannerPNG() }
        let cardAfter = NSHostingController(rootView: LinkPreviewCard(
            messageLink: raw, preview: sampleFrappePreview(), siteURL: nil, loadImage: nil))
        let measuredAfter = cardAfter.sizeThatFits(in: NSSize(width: 480, height: CGFloat.greatestFiniteMagnitude)).height.rounded(.up)
        check("links: measured height equals height after picture loads", measuredBefore == measuredAfter)

        // Failed image keeps the exact same height
        let cardFailed = NSHostingController(rootView: LinkPreviewCard(
            messageLink: raw, preview: sampleFrappePreview(image: "https://fail-pic.example/missing.png"),
            siteURL: nil) { _ in throw URLError(.cannotFindHost) })
        let measuredFailed = cardFailed.sizeThatFits(in: NSSize(width: 480, height: CGFloat.greatestFiniteMagnitude)).height.rounded(.up)
        check("links: measured height equals height when picture fails", measuredBefore == measuredFailed)

        // In a real offscreen transcript: at bottom stays at bottom, scrolled up holds place when preview arrives
        guard let (window, host) = realWindow(session, width: 1000, height: 600) else { return session.stop() }
        try? await Task.sleep(for: .milliseconds(400))
        guard let scroll = views(TranscriptScrollView.self, in: host).first,
              let table = scroll.documentView as? NSTableView,
              let controller = table.delegate as? TranscriptController
        else {
            window.orderOut(nil)
            session.stop()
            return check("links: transcript controller found", false)
        }

        // At bottom: preview arrives on msg 20 -> stays at bottom
        session.setPreviewForChecks(sampleFrappePreview(), for: raw)
        try? await Task.sleep(for: .milliseconds(350))
        let distFromBottom = max(0, table.frame.height + 10 - scroll.contentView.bounds.height - scroll.contentView.bounds.minY)
        check("links: at bottom stays at bottom when preview arrives", distFromBottom <= 24)
        check("links: transcript corrections stay zero after preview renders", controller.corrections == 0)

        // Scrolled up: reset preview, scroll up to msg 10, then add preview on msg 5 (above viewport!)
        session.setPreviewForChecks(nil, for: raw)
        var msgs2 = msgs
        msgs2[4].links = "\(raw)\n"
        msgs2[4].html = #"<p><a href="\#(raw)">\#(raw)</a></p>"#
        session.seed(msgs2, in: "general")
        try? await Task.sleep(for: .milliseconds(250))
        let row10Idx = controller.rows.firstIndex { $0.item?.message.id == "hm10" } ?? 10
        let targetY = table.rect(ofRow: row10Idx).minY
        scroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        scroll.reflectScrolledClipView(scroll.contentView)
        try? await Task.sleep(for: .milliseconds(200))
        let row10DocBefore = table.rect(ofRow: row10Idx).minY
        let row10ViewportBefore = row10DocBefore - scroll.contentView.bounds.minY
        session.setPreviewForChecks(sampleFrappePreview(), for: raw)
        try? await Task.sleep(for: .milliseconds(350))
        let row10DocAfter = table.rect(ofRow: row10Idx).minY
        let row10ViewportAfter = row10DocAfter - scroll.contentView.bounds.minY
        check("links: scrolled up holds reading position when preview arrives above",
              row10DocAfter > row10DocBefore && abs(row10ViewportAfter - row10ViewportBefore) <= 1)

        // While a page of older messages with a link preview loads above: anchor row holds its place
        let older = (1...5).map { i -> Message in
            var m = SelfTest.message(i, by: "u1", i == 2 ? "Older link \(raw)" : "Older \(i)")
            m.id = "old\(i)"
            m.createdAt = String(format: "2026-12-31 09:00:%02d.000000", i)
            if i == 2 { m.links = "\(raw)\n"; m.html = #"<p>Older link <a href="\#(raw)">\#(raw)</a></p>"# }
            return m
        }
        let anchorID = "hm10"
        let anchorIdxBefore = controller.rows.firstIndex { $0.item?.message.id == anchorID } ?? row10Idx
        let anchorDocBefore = table.rect(ofRow: anchorIdxBefore).minY
        let anchorViewportBefore = anchorDocBefore - scroll.contentView.bounds.minY
        var win = session.windows["general"]!
        win.prepend(MessagePage(messages: older, hasOlder: false, previews: [raw: sampleFrappePreview()]), before: msgs2[0].id)
        session.setForChecks(window: win, in: "general")
        try? await Task.sleep(for: .milliseconds(300))
        let anchorIdxAfter = controller.rows.firstIndex { $0.item?.message.id == anchorID } ?? anchorIdxBefore
        let anchorDocAfter = table.rect(ofRow: anchorIdxAfter).minY
        let anchorViewportAfter = anchorDocAfter - scroll.contentView.bounds.minY
        check("links: older page with preview holds reading position",
              anchorDocAfter > anchorDocBefore && abs(anchorViewportAfter - anchorViewportBefore) <= 1)
        window.orderOut(nil)
        session.stop()
    }

    private static func checkLinkPreviewConsistency() async {
        let client = FakeSite.client()
        FakeSite.answer("get_previews", """
        {"https://frappe.io": {"url": "https://frappe.io/", "provider": "Frappe", "status": "Fetched", "title": "Frappe Consistent", "description": "Same everywhere", "image": "", "image_width": 0, "image_height": 0, "site_name": "frappe.io"}}
        """)
        let session = syntheticSession(client: client)
        // Root came from get_all_threads without `links` column!
        let root = Message(
            id: "troot", channelID: "general", authorID: "u1",
            html: #"<p>Thread <a href="https://frappe.io">frappe</a></p>"#,
            plainText: "Thread frappe", createdAt: "2026-12-31 10:00:00",
            isThread: true, links: nil)
        session.seed([root], in: "general")
        session.select("general")
        session.openThread(root)
        await wait("links: thread root without links column fetches preview") {
            session.linkPreviews["https://frappe.io"]??.title == "Frappe Consistent"
        }
        // After reconnect, same card remains (and thread head omits the image while keeping link and text)
        session.handle(.connected(isReconnect: true))
        check("links: reconnect preserves preview in transcript and thread head",
              session.linkPreviews["https://frappe.io"]??.title == "Frappe Consistent")
        let bannerPreview = sampleFrappePreview()
        let fullCard = NSHostingController(rootView: LinkPreviewCard(
            messageLink: "https://frappe.io", preview: bannerPreview, siteURL: nil, showsImage: true, loadImage: nil))
        let headCard = NSHostingController(rootView: LinkPreviewCard(
            messageLink: "https://frappe.io", preview: bannerPreview, siteURL: nil, showsImage: false, loadImage: nil))
        let fullH = fullCard.sizeThatFits(in: NSSize(width: 480, height: CGFloat.greatestFiniteMagnitude)).height
        let headH = headCard.sizeThatFits(in: NSSize(width: 480, height: CGFloat.greatestFiniteMagnitude)).height
        check("links: thread head card omits picture and matches link and text",
              headH < fullH - 100 && fullCard.rootView.accessibilityLabelText == headCard.rootView.accessibilityLabelText
                  && root.previewLink(siteURL: session.credentials.siteURL) == "https://frappe.io")
        session.stop()
    }

    private static func checkLinkPreviewMenuAndAccessibility() async {
        let preview = sampleFrappePreview()
        let card = LinkPreviewCard(messageLink: "https://frappe.io", preview: preview, siteURL: nil, loadImage: nil)
        check("links: VoiceOver label is Link: title, site",
              card.accessibilityLabelText == "Link: Frappe: Open Source Software, frappe.io")

        let model = TranscriptModel()
        model.currentUserID = "alice"
        model.linkPreviews = ["https://frappe.io": preview]
        let ownMsg = linkMessage("own", by: "alice", rawURL: "https://frappe.io")
        let otherMsg = linkMessage("other", by: "bob", rawURL: "https://frappe.io")
        let actions = TranscriptActions(
            loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in },
            reply: { _ in }, react: { _, _ in }, openThread: { _ in }, openChannel: { _ in },
            openInBrowser: { _ in }, loadData: { _ in Data() }, replyInThread: { _ in }, threadAppeared: { _ in },
            loadPreviewImage: { _ in Data() }, setLinkPreviewHidden: { _, _ in })
        let controller = TranscriptController(model: model)
        controller.update(TranscriptView(
            channelID: "general", items: [], users: [:], channelNames: [:], currentUserID: "alice",
            timeZone: .gmt, hasOlder: false, isLoadingOlder: false, firstUnreadID: nil,
            threads: [:], onlineIDs: [], canCreateThread: false, openThreadID: nil, reveal: nil,
            linkPreviews: model.linkPreviews, siteURL: nil, actions: actions))

        let ownTitles = controller.menuForChecks(TranscriptRow(id: "m own", content: .message(TranscriptItem(message: ownMsg, id: "own"), date: .now, isFirst: true)))?.items.map(\.title) ?? []
        let otherTitles = controller.menuForChecks(TranscriptRow(id: "m other", content: .message(TranscriptItem(message: otherMsg, id: "other"), date: .now, isFirst: true)))?.items.map(\.title) ?? []
        check("links: sender menu has Copy Link and Remove Preview",
              ownTitles.contains("Copy Link") && ownTitles.contains("Remove Preview"))
        check("links: other user menu has Copy Link and no Remove Preview",
              otherTitles.contains("Copy Link") && !otherTitles.contains("Remove Preview") && !otherTitles.contains("Show Preview"))
        let hiddenMsg = linkMessage("hid", by: "alice", rawURL: "https://frappe.io", hidden: true)
        let hiddenTitles = controller.menuForChecks(TranscriptRow(id: "m hid", content: .message(TranscriptItem(message: hiddenMsg, id: "hid"), date: .now, isFirst: true)))?.items.map(\.title) ?? []
        check("links: sender hidden message menu has Show Preview", hiddenTitles.contains("Show Preview"))
    }

    // MARK: Live

    static func checkLinksLive(_ aliceLogin: Credentials, _ bobLogin: Credentials, room: String) async {
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier())
        else { return check("links live: both sessions open", false) }
        alice.start()
        bob.start()
        alice.select(room)
        bob.select(room)
        await wait("links live: both load channel") {
            alice.windows[room]?.isLoaded == true && bob.windows[room]?.isLoaded == true
        }
        try? await Task.sleep(for: .seconds(2))

        let raw = "https://frappe.io"
        let tag = "selftest-link-\(UUID().uuidString.prefix(8))"
        alice.drafts[room] = .init(text: "\(tag) \(raw)")
        alice.send(in: room)
        await wait("links live: bob sees alice's link message") {
            bob.items(in: room).contains { $0.message.plainText.contains(tag) }
        }
        await wait("links live: bob gets the link preview card") {
            bob.linkPreviews[raw]??.isDisplayable == true
        }
        guard let sent = alice.items(in: room).first(where: { $0.message.plainText.contains(tag) })?.message else {
            alice.stop(); bob.stop()
            return check("links live: alice has sent message", false)
        }

        // Bob tries to hide Alice's preview -> 403
        var bobRefused = false
        do {
            try await bob.client.setLinkPreviewHidden(true, on: sent.id)
        } catch RavenError.server(403, _) {
            bobRefused = true
        } catch {}
        check("links live: bob gets 403 trying to hide alice's preview", bobRefused)

        // Alice hides preview -> Bob sees hideLinkPreview == true live
        alice.setLinkPreviewHidden(true, on: sent)
        await wait("links live: bob sees preview removed") {
            bob.items(in: room).first { $0.message.id == sent.id }?.message.hideLinkPreview == true
        }

        // Alice restores preview -> Bob sees hideLinkPreview == false live
        alice.setLinkPreviewHidden(false, on: sent)
        await wait("links live: bob sees preview restored") {
            bob.items(in: room).first { $0.message.id == sent.id }?.message.hideLinkPreview == false
        }

        await delete([sent.id], as: alice)
        alice.stop()
        bob.stop()
    }
}
#endif
