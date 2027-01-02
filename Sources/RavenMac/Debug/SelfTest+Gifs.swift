#if DEBUG
import AppKit
import os
@testable import RavenKit
import SwiftUI

/// KLIPY in memory. A page is asked for as "query:number", and "" is trending. No request leaves this Mac.
nonisolated final class FakeKlipy: URLProtocol, @unchecked Sendable {
    struct Page: Sendable {
        var status = 200
        var numbers: [Int] = []
        var hasNext = false
    }

    private struct State {
        var pages: [String: Page] = [:]
        var held: Set<String> = []
        var waiting: [String: FakeKlipy] = [:]
        var log: [URLRequest] = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())
    /// Widths and heights that differ, so the columns get out of step.
    static let shapes = [(200, 150), (200, 240), (200, 112), (200, 200), (200, 130), (200, 260)]

    static func client(_ pages: [String: Page] = [:]) -> KlipyClient {
        state.withLock { $0 = State(pages: pages) }
        return KlipyClient(KlipyConfig(apiKey: "check-key", customerID: "cust"), session: KlipyClient.makeSession(protocolClasses: [FakeKlipy.self]))
    }

    static func answer(_ key: String, _ page: Page) { state.withLock { $0.pages[key] = page } }
    static func hold(_ key: String) { _ = state.withLock { $0.held.insert(key) } }
    static func release(_ key: String) { state.withLock { $0.waiting.removeValue(forKey: key) }?.reply(key) }
    static func isWaiting(_ key: String) -> Bool { state.withLock { $0.waiting[key] != nil } }
    static var log: [URLRequest] { state.withLock { $0.log } }
    /// The pages asked for, and the shares.
    static var asked: [String] { log.filter { $0.url?.host() == "api.klipy.com" }.map(key) }

    static func gif(_ number: Int, title: String? = nil) -> KlipyGif {
        KlipyGif(json(number, title: title))!
    }

    private static func json(_ number: Int, title: String? = nil) -> [String: Any] {
        let (width, height) = shapes[number % shapes.count]
        func file(_ size: String) -> [String: Any] {
            ["webp": ["url": "https://static.klipy.com/\(size)/\(number)-\(width)x\(height)", "width": width, "height": height]]
        }
        return ["slug": "g\(number)", "title": title ?? "GIF number \(number)", "file": ["sm": file("sm"), "md": file("md")]]
    }

    private static func key(_ request: URLRequest) -> String {
        let path = request.url?.path() ?? ""
        if path.contains("/share/") { return "share \(request.url?.lastPathComponent ?? "")" }
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String { items.first { $0.name == name }?.value ?? "" }
        return "\(value("q")):\(value("page"))"
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let key = Self.key(request)
        let isHeld = Self.state.withLock { state in
            state.log.append(request)
            if state.held.remove(key) != nil {
                state.waiting[key] = self
                return true
            }
            return false
        }
        if !isHeld { reply(key) }
    }

    private func reply(_ key: String) {
        let url = request.url!
        var status = 200
        let body: Data
        if url.host() != "api.klipy.com" {
            body = Self.picture(url.lastPathComponent)
        } else {
            let page = Self.state.withLock { $0.pages[key] } ?? Page()
            status = page.status
            let reply: [String: Any] = ["data": ["data": page.numbers.map { Self.json($0) }, "has_next": page.hasNext]]
            body = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()
        }
        // 0 is no answer at all.
        guard status != 0 else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    /// A made-up picture for "7-200x150": a color by number, with a sun and a hill so the crop can be seen.
    private static func picture(_ name: String) -> Data {
        let parts = name.split(whereSeparator: { $0 == "-" || $0 == "x" }).compactMap { Int($0) }
        let (number, width, height) = parts.count == 3 ? (parts[0], parts[1], parts[2]) : (0, 200, 200)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return Data() }
        let hue = CGFloat(number % 9) / 9
        context.setFillColor(NSColor(hue: hue, saturation: 0.45, brightness: 0.92, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(NSColor(hue: hue, saturation: 0.7, brightness: 0.55, alpha: 1).cgColor)
        context.fillEllipse(in: CGRect(x: -width / 4, y: -height / 2, width: width * 3 / 2, height: height * 9 / 10))
        context.setFillColor(NSColor.white.cgColor)
        context.fillEllipse(in: CGRect(x: width * 2 / 3, y: height * 2 / 3, width: height / 5, height: height / 5))
        guard let image = context.makeImage() else { return Data() }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) ?? Data()
    }
}

extension SelfTest {
    private typealias Page = FakeKlipy.Page

    /// The web app's page with this boot in it.
    private static func page(_ boot: String) -> String {
        let literal = (try? JSONSerialization.data(withJSONObject: boot, options: .fragmentsAllowed)) ?? Data()
        return "<script>window.csrf_token = 'x';\n frappe.boot = JSON.parse(\(String(decoding: literal, as: UTF8.self)));</script>"
    }

    private static func pause(_ milliseconds: Int = 300) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    static func checkGifs() async {
        await checkGifSetting()
        await checkGifSearch()
        await checkGifKeys()
        await checkGifStaging()
        await checkGifSends()
    }

    private static func checkGifSetting() async {
        let keyed = page(#"{"klipy_api_key": "k1", "raven_klipy_customer_id": "c1", "user": {"name": "u0"}}"#)
        func start(_ answer: String?) -> Session {
            let session = syntheticSession(client: FakeSite.client())
            FakeSite.answer("raven", answer)
            return session
        }
        var session = start(keyed)
        check("gifs: no button before the site has named a key", !session.offersGifs(in: "general") && FakeSite.count("raven") == 0)
        session.handle(.connected(isReconnect: false))
        await wait("gifs: once connected the site's page names the key") { session.gifs.klipy != nil }
        check("gifs: and the button is there", session.gifs.klipy?.config == KlipyConfig(apiKey: "k1", customerID: "c1")
            && session.offersGifs(in: "general"))
        session.handle(.connected(isReconnect: true))
        await pause()
        check("gifs: the page is asked for once", FakeSite.count("raven") == 1)
        check("gifs: none where I am not a member", !session.offersGifs(in: "news"))
        var mine = message(1, by: "u0", "hello")
        mine.channelID = "general"
        session.seed([mine], in: "general")
        session.beginEdit(mine)
        check("gifs: none while a message is edited", session.edits["general"] != nil && !session.offersGifs(in: "general"))
        session.cancelEdit(in: "general")
        session.gifs.trending = (KlipyPage(items: [FakeKlipy.gif(1)], hasNext: false), .now)
        session.stop()
        check("gifs: logging out forgets the key and what was seen", session.gifs.klipy == nil && session.gifs.trending == nil)

        session = start(nil)
        session.handle(.connected(isReconnect: false))
        await wait("gifs: a page that did not come") { FakeSite.count("raven") == 1 && session.gifs.fetch == nil }
        check("gifs: is no answer yet", session.gifs.klipy == nil && !session.gifs.isAnswered)
        FakeSite.answer("raven", keyed)
        session.handle(.connected(isReconnect: true))
        await wait("gifs: so a reconnect asks again") { session.gifs.klipy != nil && FakeSite.count("raven") == 2 }
        session.stop()

        for (name, answer) in [("a site without a key", page(#"{"user": {"name": "u0"}}"#)),
                               ("a login page", "<html><form>Login</form></html>"),
                               ("a guest's page", page(#"{"klipy_api_key": "k", "user": {"name": "Guest"}}"#))] {
            session = start(answer)
            session.handle(.connected(isReconnect: false))
            await wait("gifs: \(name) is answered") { session.gifs.isAnswered }
            session.handle(.connected(isReconnect: true))
            await pause()
            check("gifs: \(name) means no button, and no asking again",
                  session.gifs.klipy == nil && !session.offersGifs(in: "general") && FakeSite.count("raven") == 1 && session.notice == nil)
            session.stop()
        }
    }

    private static func checkGifSearch() async {
        check("gifs: each tile goes to the shorter column, the left one when level",
              GifSearch.columns([100, 100, 50, 10, 10]) == [[0, 2], [1, 3, 4]])

        let state = GifState()
        let klipy = FakeKlipy.client([
            ":1": Page(numbers: [0, 1, 2], hasNext: true), ":2": Page(numbers: [3, 4]),
            "cat:1": Page(numbers: [10, 11], hasNext: true), "cat:2": Page(status: 500),
            "dog:1": Page(numbers: [20]), "cow:1": Page(numbers: [30, 31]),
        ])
        var search = GifSearch(klipy: klipy, state: state)
        search.open()
        check("gifs: it opens loading trending", search.status == .loading && search.items.isEmpty)
        await wait("gifs: trending comes, in KLIPY's order") { search.items.map(\.slug) == ["g0", "g1", "g2"] && search.status == .idle }
        search.loadMore()
        await wait("gifs: the next page is added at the end") { search.items.map(\.slug) == ["g0", "g1", "g2", "g3", "g4"] }
        search.loadMore()
        await pause(100)
        check("gifs: none after the last page", FakeKlipy.asked == [":1", ":2"])

        search = GifSearch(klipy: klipy, state: state)
        search.open()
        check("gifs: trending is remembered, the first page of it",
              search.status == .idle && search.items.count == 3 && FakeKlipy.asked.count == 2)
        state.trending?.at = .now - .seconds(301)
        search = GifSearch(klipy: klipy, state: state)
        search.open()
        check("gifs: for five minutes", search.status == .loading)
        await wait(until: { search.status == .idle })

        let before = FakeKlipy.asked.count
        for text in ["c", "ca", "cat "] { search.text = text }
        await pause(100)
        check("gifs: typing waits for a pause", FakeKlipy.asked.count == before && search.query.isEmpty)
        await wait("gifs: then one search goes out") { search.query == "cat" && search.items.count == 2 }
        check("gifs: one, not one a letter", FakeKlipy.asked.dropFirst(before) == ["cat:1"])
        search.loadMore()
        await wait("gifs: a second page that fails") { search.status == .failed(isRateLimited: false) }
        check("gifs: keeps the first", search.items.map(\.slug) == ["g10", "g11"])
        search.loadMore()
        await pause(100)
        check("gifs: and scrolling does not ask again", FakeKlipy.asked.filter { $0 == "cat:2" }.count == 1)
        FakeKlipy.answer("cat:2", Page(numbers: [12]))
        search.retry()
        await wait("gifs: Try Again asks for that page") { search.items.map(\.slug) == ["g10", "g11", "g12"] && search.status == .idle }

        FakeKlipy.hold("dog:1")
        search.text = "dog"
        search.searchNow()
        await wait(until: { FakeKlipy.isWaiting("dog:1") })
        search.text = "cow"
        search.searchNow()
        await wait(until: { search.items.count == 2 })
        FakeKlipy.release("dog:1")
        await pause(100)
        check("gifs: an old answer is dropped", search.query == "cow" && search.items.map(\.slug) == ["g30", "g31"] && search.status == .idle)

        search.text = "nothing"
        check("gifs: Return does not pick from the list of other words", search.pick() == nil && search.query == "nothing")
        await wait("gifs: nothing found") { search.status == .idle && search.items.isEmpty }

        FakeKlipy.answer("offline:1", Page(status: 0))
        search.text = "offline"
        search.searchNow()
        await wait("gifs: offline") { search.status == .failed(isRateLimited: false) }
        FakeKlipy.answer("offline:1", Page(numbers: [1]))
        search.retry()
        await wait("gifs: Try Again brings them") { search.items.count == 1 }
        FakeKlipy.answer("busy:1", Page(status: 429))
        search.text = "busy"
        search.searchNow()
        await wait("gifs: rate limited says so") { search.status == .failed(isRateLimited: true) }

        FakeKlipy.hold("late:1")
        FakeKlipy.answer("late:1", Page(numbers: [1]))
        search.text = "late"
        search.searchNow()
        await wait(until: { FakeKlipy.isWaiting("late:1") })
        search.cancel()
        FakeKlipy.release("late:1")
        await pause(100)
        check("gifs: closed, it takes nothing more", search.items.isEmpty)
        check("gifs: no login, cookie or site address goes to KLIPY", FakeKlipy.log.allSatisfy {
            $0.value(forHTTPHeaderField: "Authorization") == nil && $0.value(forHTTPHeaderField: "Cookie") == nil
                && $0.url?.host() == "api.klipy.com" && !($0.url?.absoluteString.contains("127.0.0.1") ?? true)
        })
    }

    /// The real field in a window that is never shown.
    private static func checkGifKeys() async {
        let klipy = FakeKlipy.client([
            ":1": Page(numbers: [0, 1, 2, 3, 4, 5]), "cat:1": Page(numbers: [10, 11]),
        ])
        let search = GifSearch(klipy: klipy, state: GifState())
        var picked: [String] = [], closed = 0
        let window = offscreenWindow(
            GifPicker(search: search, onPick: { picked.append("\($0.slug) \($1)") }, onClose: { closed += 1 }),
            width: 320, height: 420)
        defer { window.contentView = nil }
        func editor() -> NSTextView? {
            (window.firstResponder as? NSTextView).flatMap { $0.delegate is NSSearchField ? $0 : nil }
        }
        await wait("gif keys: the search field has the keyboard") { editor() != nil && search.items.count == 6 }
        guard let editor = editor() else { return }
        func press(_ command: Selector) { editor.doCommand(by: command) }
        let columns = search.columns
        check("gif keys: the first tile is highlighted", search.highlighted == 0 && columns[0].first == 0)
        press(#selector(NSResponder.moveDown(_:)))
        check("gif keys: ↓ goes down the column", search.highlighted == columns[0][1])
        press(#selector(NSResponder.moveRight(_:)))
        check("gif keys: → to the other column", columns[1].contains(search.highlighted))
        press(#selector(NSResponder.moveLeft(_:)))
        check("gif keys: ← back", columns[0].contains(search.highlighted))
        press(#selector(NSResponder.moveUp(_:)))
        press(#selector(NSResponder.moveUp(_:)))
        check("gif keys: ↑ stops at the top", search.highlighted == 0)
        press(#selector(NSResponder.moveDown(_:)))
        press(#selector(NSResponder.insertNewline(_:)))
        check("gif keys: Return picks the highlighted tile", picked == ["g\(columns[0][1]) "])
        editor.insertText("cat", replacementRange: editor.selectedRange())
        press(#selector(NSResponder.moveLeft(_:)))
        check("gif keys: while typing ← is the caret's", search.text == "cat" && editor.selectedRange().location == 2)
        await wait("gif keys: what is typed is searched") { search.items.count == 2 }
        press(#selector(NSResponder.insertNewline(_:)))
        check("gif keys: Return picks from it", picked.last == "g10 cat")
        press(#selector(NSResponder.cancelOperation(_:)))
        check("gif keys: Esc closes", closed == 1)
    }

    private static func checkGifStaging() async {
        let session = syntheticSession(client: FakeSite.client())
        session.gifs.klipy = FakeKlipy.client()
        session.seed([], in: "general")
        session.seed([], in: "design")
        session.select("general")
        let (first, second) = (FakeKlipy.gif(1), FakeKlipy.gif(2))
        let focus = session.composerFocus.count
        session.stageGif(first, query: "a", in: "general")
        check("gif staging: it waits in the draft, and the composer gets the keyboard",
              session.drafts["general"]?.gif == StagedGif(gif: first, query: "a") && session.composerFocus.id == "general"
                  && session.composerFocus.count > focus)
        check("gif staging: it can be sent alone, and counts as a draft", session.canSend(in: "general") && session.draftIDs == ["general"])
        session.stageGif(second, query: "b", in: "general")
        session.stageGif(first, query: "c", in: "design")
        check("gif staging: one each, a second pick replaces it",
              session.drafts["general"]?.gif?.gif == second && session.drafts["design"]?.gif?.gif == first)
        session.select("design")
        check("gif staging: kept while elsewhere, and the list says so",
              session.drafts["general"]?.gif?.gif == second && session.inactiveDraftText["general"] == "GIF")
        session.select("general")
        var mine = message(1, by: "u0", "hello")
        mine.channelID = "general"
        session.seed([mine], in: "general")
        check("gif staging: ↑ does not start an edit over it", !session.editLastMessage(in: "general"))
        session.beginEdit(mine)
        session.stageGif(first, query: "", in: "general")
        check("gif staging: an edit has none", session.drafts["general"]?.gif == nil)
        session.cancelEdit(in: "general")
        check("gif staging: and gives it back", session.drafts["general"]?.gif?.gif == second)

        // Backspace, in the real composer.
        let window = offscreenWindow(ComposerView(session: session, channelID: "general"), width: 560, height: 200)
        defer {
            window.contentView = nil
            session.stop()
        }
        await wait(until: { !views(InputTextView.self, in: window.contentView!).isEmpty })
        guard let input = views(InputTextView.self, in: window.contentView!).first else { return check("gif staging: a composer", false) }
        func backspace(isHeld: Bool = false) {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: isHeld, keyCode: 51)!
            NSApp.postEvent(event, atStart: true)
            _ = NSApp.nextEvent(matching: .keyDown, until: nil, inMode: .default, dequeue: true)
            input.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        }
        input.insertText("hi", replacementRange: NSRange(location: 0, length: 0))
        backspace()
        check("gif staging: Backspace deletes text first", session.drafts["general"]?.text == "h" && session.drafts["general"]?.gif != nil)
        backspace()
        backspace(isHeld: true)
        check("gif staging: a key held past the text leaves the GIF",
              session.drafts["general"]?.text == "" && session.drafts["general"]?.gif != nil)
        backspace()
        check("gif staging: a new Backspace removes it", session.drafts["general"] == nil && !session.draftIDs.contains("general"))
    }

    /// What each `send_message` posted.
    private static func posted(_ method: String = "send_message") -> [[String: Any]] {
        FakeSite.bodies(method).compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }

    private static func sentReply(_ id: String, in channel: String) -> String {
        #"{"name": "\#(id)", "channel_id": "\#(channel)", "owner": "u0", "creation": "2026-12-31 12:00:00", "#
            + #""message_type": "Text", "text": "<p>x</p>", "content": "x"}"#
    }

    private static func checkGifSends() async {
        func room() -> Session {
            let session = syntheticSession(client: FakeSite.client())
            session.gifs.klipy = FakeKlipy.client()
            session.seed([], in: "general")
            session.select("general")
            FakeSite.answer("send_message", sentReply("s1", in: "general"))
            return session
        }
        func shares() -> [String] { FakeKlipy.asked.filter { $0.hasPrefix("share") } }
        let gif = FakeKlipy.gif(1, title: "Tom & \"Jerry\"")

        var session = room()
        FakeSite.hold("send_message")
        session.stageGif(gif, query: "tom", in: "general")
        session.send(in: "general")
        let row = session.items(in: "general").last?.message
        check("gif send: alone, the row says \"Sent a GIF\" until the server answers",
              row?.plainText == "Sent a GIF" && row?.html == gif.html && row.map(previewText) == "Sent a GIF"
                  && session.drafts["general"] == nil)
        await wait("gif send: it goes out") { FakeSite.count("send_message") == 1 }
        check("gif send: as the web app's HTML", posted().first?["text"] as? String == gif.html && gif.html.contains("Tom &amp; &quot;"))
        await wait("gif send: and KLIPY hears of the share") { shares() == ["share g1"] }
        FakeSite.release("send_message", sentReply("s1", in: "general"))
        await wait(until: { session.outbox["general"]?.isEmpty != false })

        var quoted = message(1, by: "u1", "Well?")
        quoted.channelID = "general"
        session.drafts["general"] = .init(text: "this one", replyTo: quoted)
        session.stageGif(gif, query: "tom", in: "general")
        session.send(in: "general")
        await wait("gif send: with text and a reply") { FakeSite.count("send_message") == 2 }
        let body = posted().last
        check("gif send: text, then the GIF, in one message that quotes",
              body?["text"] as? String == MessageHTML.escape("this one") + gif.html && body?["linked_message"] as? String == quoted.id)
        // A share still on its way would count as the next part's.
        await wait("gif send: and its share") { shares() == ["share g1", "share g1"] }
        session.stop()

        // A failure, and Retry.
        session = room()
        FakeSite.answer("send_message", nil)
        session.stageGif(gif, query: "tom", in: "general")
        session.send(in: "general")
        func failed() -> TranscriptItem? {
            session.outbox["general"]?.first { if case .failed = $0.item.state { true } else { false } }?.item
        }
        await wait("gif send: a refused one stays, failed") { failed() != nil }
        // Only the row's own retry must find it again: the lost-answer search asks for the latest page.
        FakeSite.answer("get_messages", #"{"messages": [], "has_old_messages": false}"#)
        FakeSite.answer("send_message", sentReply("s2", in: "general"))
        if let item = failed() { session.retry(item) }
        await wait("gif send: Retry sends it again") { FakeSite.count("send_message") == 2 && session.outbox["general"]?.isEmpty == true }
        await wait(until: { !shares().isEmpty })
        check("gif send: the same, and the share is told once",
              posted().map { $0["text"] as? String } == [gif.html, gif.html] && shares() == ["share g1"])
        session.stop()

        // With a file: the GIF is the caption's.
        session = room()
        FakeSite.answer("upload_file", #"{"name": "f1", "file_url": "/private/files/a.txt", "file_name": "a.txt", "file_size": 2}"#)
        FakeSite.answer("send_message_with_attachments", "[]")
        session.stageImageData(Data("hi".utf8), name: "a.txt", in: "general")
        session.stageGif(gif, query: "", in: "general")
        FakeSite.hold("send_message_with_attachments")
        session.send(in: "general")
        let rows = session.items(in: "general").map(\.message)
        check("gif send: with a file, the file's row and then the GIF's",
              rows.map(\.kind) == [.file, .text] && rows.last?.html == gif.html && rows.last?.plainText == "Sent a GIF")
        await wait("gif send: the batch goes out") { FakeSite.count("send_message_with_attachments") == 1 }
        check("gif send: the GIF is in its content", posted("send_message_with_attachments").first?["content"] as? String == gif.html
            && FakeSite.count("send_message") == 0)
        await wait("gif send: and the share once") { shares() == ["share g1"] }
        session.stop()

        // A thread that is still to be made.
        session = room()
        var root = message(2, by: "u1", "Which?")
        root.channelID = "general"
        session.seed([root], in: "general")
        FakeSite.answer("create_thread", #"{"thread_id": "m2"}"#)
        FakeSite.answer("send_message", sentReply("s3", in: "m2"))
        session.replyInThread(on: root)
        session.stageGif(gif, query: "", in: "m2")
        check("gif send: a thread not made yet takes one, and asks nothing",
              session.drafts["m2"]?.gif != nil && FakeSite.count("create_thread") == 0)
        session.send(in: "m2")
        await wait("gif send: the first send makes the thread") { FakeSite.count("send_message") == 1 }
        let writes = FakeSite.log.map(\.method).filter { ["create_thread", "send_message"].contains($0) }
        check("gif send: then the GIF goes to it", writes == ["create_thread", "send_message"]
            && posted().first?["channel_id"] as? String == "m2" && posted().first?["text"] as? String == gif.html)
        session.stop()

        // A lost answer is found by the text, and two GIFs can have one title.
        func pending(_ number: Int) -> (PendingSend, Message) {
            let gif = FakeKlipy.gif(number, title: "Hi")
            var sent = message(5, by: "u0", "Sent a GIF")
            sent.html = gif.html
            return (PendingSend(item: TranscriptItem(message: sent, id: "l"), sentAfter: "", wasAttempted: true), sent)
        }
        let (one, its) = pending(1)
        check("gif send: a lost answer finds its own message, not another GIF of the same title",
              one.match(in: [its], claimed: []) != nil && one.match(in: [pending(2).1], claimed: []) == nil)
    }

    // MARK: Scenes

    static func gifScene(_ name: String, _ note: String, width: CGFloat, height: CGFloat) -> UIScene {
        UIScene(name: name, note: note, size: CGSize(width: width, height: height)) { size, appearance in
            let klipy = FakeKlipy.client([":1": Page(numbers: Array(0..<10), hasNext: false)])
            let session = syntheticSession()
            session.gifs.klipy = klipy
            let content: AnyView
            if name == "gif-picker" {
                content = AnyView(GifPicker(search: GifSearch(klipy: klipy, state: session.gifs), onPick: { _, _ in }, onClose: {}))
            } else {
                session.seed([], in: "general")
                session.drafts["general"] = .init(text: "That went well")
                session.stageGif(FakeKlipy.gif(4), query: "", in: "general")
                content = AnyView(ComposerView(session: session, channelID: "general"))
            }
            let window = offscreenWindow(content, width: size.width, height: size.height, appearance: appearance)
            // Lists fill on the next turns of the run loop, and then the pictures load.
            try? await Task.sleep(for: .milliseconds(700))
            guard let host = window.contentView else { return nil }
            return UIScene.Stage(window: window, host: host, session: session) { @MainActor in
                window.contentView = nil
                session.stop()
            }
        }
    }
}
#endif
