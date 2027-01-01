#if DEBUG
import AppKit
import AVFoundation
import CryptoKit
import os
import QuickLookUI
import RavenKit
import SwiftUI
import UniformTypeIdentifiers

extension SelfTest {
    static func checkAttachments() async {
        let real = (
            AttachmentScreen.showPreview, AttachmentScreen.open, AttachmentScreen.share,
            AttachmentScreen.chooseDestination, AttachmentScreen.startDrag, AttachmentScreen.isActive)
        // Nothing of a check may come up on the screen.
        AttachmentScreen.showPreview = {}
        AttachmentScreen.open = { _ in true }
        AttachmentScreen.share = { _, _ in }
        AttachmentScreen.chooseDestination = { _, _ in nil }
        AttachmentScreen.startDrag = { _, _, _, _ in }
        AttachmentScreen.isActive = { true }
        defer {
            (AttachmentScreen.showPreview, AttachmentScreen.open, AttachmentScreen.share,
             AttachmentScreen.chooseDestination, AttachmentScreen.startDrag, AttachmentScreen.isActive) = real
            QuickLook.shared.close()
        }
        checkAttachmentRules()
        checkAttachmentIcons()
        await checkAttachmentDownloads()
        await checkAttachmentPruning()
        await checkAttachmentActions()
        await checkAttachmentPreview()
        await checkAttachmentThumbnails()
        await checkAttachmentPromise()
        await checkAttachmentRows()
        checkAttachmentThreadHead()
    }

    private static func checkAttachmentThreadHead() {
        let session = syntheticSession()
        defer { session.stop() }
        func height(_ message: Message) -> CGFloat {
            NSHostingView(rootView: ThreadRoot(session: session, message: message).frame(width: 318)
                .fixedSize(horizontal: false, vertical: true)).fittingSize.height
        }
        let plain = sent("m1", "/private/files/a.pdf")
        var captioned = plain
        (captioned.html, captioned.plainText) = ("<p>Please read</p>", "Please read")
        check("attachments: a thread's head shows the file's caption", height(captioned) > height(plain) + 10)
    }

    private static func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "raven-selftest-attachments-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    private static func filesUnder(_ root: URL) -> [URL] {
        (FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
    }

    private static func attachmentSession(root: URL) -> Session {
        let session = syntheticSession(client: FilesFakeSite.client())
        session.attachments = AttachmentStore(client: session.client, root: root)
        return session
    }

    private static func sent(_ id: String, _ path: String, batch: String? = nil, kind: Message.Kind = .file) -> Message {
        Message(
            id: id, channelID: "general", authorID: "u1", kind: kind, html: "", plainText: "",
            createdAt: "2026-12-31 10:00:00.000000", filePath: path, fileSize: 2048, batchID: batch)
    }

    private static func model(_ messages: [Message], _ session: Session) -> TranscriptModel {
        let model = TranscriptModel()
        model.items = messages.map { TranscriptItem(message: $0, id: $0.id) }
        var actions = TranscriptActions(
            loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in }, react: { _, _ in },
            openThread: { _ in }, openChannel: { _ in }, openInBrowser: { _ in }, loadData: { _ in Data() },
            replyInThread: { _ in }, threadAppeared: { _ in })
        actions.files = session.attachments
        model.actions = actions
        return model
    }

    private static func checkAttachmentRules() {
        let hostile: [(String, String)] = [
            ("../../x", "x"), (".zshrc", "zshrc"), ("a\u{202E}fdp.exe", "afdp.exe"), ("/", "file"), ("", "file"),
            ("..", "file"), ("a\u{200F}b\u{2066}c\u{061C}.txt", "abc.txt"), ("a\r\n\u{0}b.txt", "ab.txt"),
            ("evil.pdf\u{3000}\u{3000}\u{A0}      .exe", "evil.pdf .exe"), ("run.command. . ", "run.command"),
            ("👨‍👩‍👧 नमस्ते क्‍ष.pdf", "👨‍👩‍👧 नमस्ते क्‍ष.pdf"), ("a\u{2028}b:c\\d.md", "a bcd.md"),
        ]
        for (name, want) in hostile {
            let got = AttachmentRules.safeName(name)
            check("attachments: name \(name.debugDescription) becomes \(want.debugDescription)", got == want)
        }
        // Long names keep their real extension and fit on the disk.
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in [
            String(repeating: "a", count: 300) + ".pdf", String(repeating: "न", count: 300) + ".pdf",
            String(repeating: "👨‍👩‍👧", count: 100) + ".tar.gz", "a." + String(repeating: "x", count: 300),
            String(repeating: "é", count: 300),
        ] {
            let safe = AttachmentRules.safeName(name)
            let written = (try? Data("x".utf8).write(to: dir.appending(path: safe))) != nil
            check("attachments: long name \(name.prefix(4))… is short enough to write", safe.utf8.count <= 200 && written)
            if name.hasSuffix(".pdf") { check("attachments: long name keeps .pdf", safe.hasSuffix(".pdf")) }
        }

        let saveOnly = [
            "a.command", "a.sh", "A.SH", "a.zsh", "a.dmg", "a.pkg", "a.mpkg", "a.iso", "a.exe", "a.app", "a.scpt", "a.py", "a.js",
            "a.jar", "a.terminal", "a.webloc", "a.inetloc", "a.url", "a.fileloc", "a.mobileconfig", "a.zzzunknown", "LICENSE",
            "a.pdf.command",
        ]
        for name in saveOnly {
            check("attachments: \(name) can only be saved", AttachmentRules.isSaveOnly(name)
                && !AttachmentRules.canOpen(name) && !AttachmentRules.canQuickLook(name))
        }
        for name in ["a.html", "a.HTM", "a.xhtml", "a.svg", "a.webarchive", "a.mhtml"] {
            check("attachments: \(name) previews and saves but does not open",
                  AttachmentRules.canQuickLook(name) && !AttachmentRules.canOpen(name))
        }
        for name in [
            "a.pdf", "a.PDF", "a.xlsx", "a.docx", "a.pptx", "a.csv", "a.zip", "a.md", "a.mp4", "a.tar.gz", "a.txt", "a.png",
            "a.jpg", "a.heic", "a.mp3", "a.pages", "a.numbers", "a.json", "a.rtf",
        ] {
            check("attachments: \(name) opens", AttachmentRules.canOpen(name) && AttachmentRules.canQuickLook(name))
        }
    }

    private static func checkAttachmentIcons() {
        // The picture itself: two copies of one icon can differ in how they store it.
        func pixels(_ icon: NSImage) -> Data? {
            let view = NSImageView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
            view.image = icon
            return bitmap(of: view)?.tiffRepresentation
        }
        let generic = pixels(NSWorkspace.shared.icon(for: .data))
        for name in ["a.pdf", "a.xlsx", "a.docx", "a.csv", "a.zip", "a.md", "a.mp4", "a.tar.gz", "a.txt"] {
            let type = UTType(filenameExtension: (name as NSString).pathExtension)!
            let icon = pixels(FileIcon.image(for: name))
            check("attachments: \(name) has Finder's icon", icon == pixels(NSWorkspace.shared.icon(for: type)))
        }
        check("attachments: a PDF's icon is not the blank document", pixels(FileIcon.image(for: "a.pdf")) != generic)
        for name in ["LICENSE", "a.zzzunknown"] {
            check("attachments: \(name) has the blank document", pixels(FileIcon.image(for: name)) == generic)
        }
        let before = FileIcon.lookups
        check("attachments: upper case gives the same icon", FileIcon.image(for: "B.PDF") === FileIcon.image(for: "a.pdf"))
        for number in 0..<200 { _ = FileIcon.image(for: "file-\(number).pdf") }
        check("attachments: one lookup for each extension", FileIcon.lookups == before)
        check("attachments: an icon is sharp at 2x", FileIcon.image(for: "a.pdf").representations.contains { $0.pixelsWide >= 64 })
    }

    private static func checkAttachmentDownloads() async {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = attachmentSession(root: root)
        let store = session.attachments
        func calls(_ name: String) -> Int { FilesFakeSite.calls(matching: name).count }
        let file = Attachment(path: "/private/files/report.txt", name: "report.txt", id: "m1")

        FilesFakeSite.hold("report.txt")
        let first = Task { try await store.url(for: file) }
        let second = Task { try await store.url(for: file) }
        await wait("attachments: a download starts") { calls("report.txt") == 1 }
        check("attachments: no progress is shown at once", store.states[file.key] == .downloading(progress: 0, isShown: false))
        await wait("attachments: progress is shown after a moment") {
            store.states[file.key] == .downloading(progress: 0, isShown: true)
        }
        FilesFakeSite.release("report.txt", .init(status: 200, json: "the bytes"))
        let one = try? await first.value, two = try? await second.value
        check("attachments: two quick clicks download once", calls("report.txt") == 1 && one != nil && one == two)
        check("attachments: the bytes are on disk under the file's name",
              one.flatMap { try? String(contentsOf: $0, encoding: .utf8) } == "the bytes" && one?.lastPathComponent == "report.txt")
        _ = try? await store.url(for: file)
        check("attachments: the copy on disk is used again", calls("report.txt") == 1)
        check("attachments: no state stays after it", store.states[file.key] == nil)

        let sameName = Attachment(path: "/private/files/other/report.txt", name: "report.txt", id: "m2")
        FilesFakeSite.handle("other/report") { _ in .init(status: 200, json: "other bytes") }
        FilesFakeSite.release("report.txt", .init(status: 200, json: "x"))
        check("attachments: two files with one name have two places", store.destination(file) != store.destination(sameName))

        for (status, error, want, label) in [
            (403, URLError.Code?.none, "Deleted, or you don't have access.", "403"),
            (404, nil, "This file is no longer on the site.", "404"),
            (0, .notConnectedToInternet, "Can't reach the site.", "offline"),
        ] {
            let bad = Attachment(path: "/private/files/\(label).txt", name: "\(label).txt", id: label)
            FilesFakeSite.handle("\(label).txt") { _ in .init(status: status, json: error == nil ? "{}" : nil, error: error) }
            let url = try? await store.url(for: bad)
            check("attachments: \(label) gives the reason", url == nil && store.states[bad.key] == .failed(want))
            check("attachments: \(label) leaves no file", !exists(store.destination(bad)))
            FilesFakeSite.handle("\(label).txt") { _ in .init(status: 200, json: "ok now") }
            _ = try? await store.url(for: bad)
            check("attachments: trying again after \(label) works", exists(store.destination(bad)) && store.states[bad.key] == nil)
        }

        let slow = Attachment(path: "/private/files/slow.txt", name: "slow.txt", id: "slow")
        FilesFakeSite.hold("slow.txt")
        var wasCancelled = false
        let waiting = Task { do { _ = try await store.url(for: slow) } catch is CancellationError { wasCancelled = true } catch {} }
        await wait("attachments: the slow download starts") { calls("slow.txt") == 1 }
        store.cancel(slow)
        await waiting.value
        check("attachments: cancel ends it without an error text", wasCancelled && store.states[slow.key] == nil)
        FilesFakeSite.release("slow.txt", .init(status: 200, json: "late"))
        try? await Task.sleep(for: .milliseconds(100))
        check("attachments: a cancelled download writes nothing", !exists(store.destination(slow)))

        let last = Attachment(path: "/private/files/last.txt", name: "last.txt", id: "last")
        FilesFakeSite.hold("last.txt")
        let running = Task { try? await store.url(for: last) }
        await wait("attachments: the last download starts") { calls("last.txt") == 1 }
        check("attachments: files are there before log out", !filesUnder(root).isEmpty)
        session.stop()
        FilesFakeSite.release("last.txt", .init(status: 200, json: "after log out"))
        let late = await running.value
        try? await Task.sleep(for: .milliseconds(100))
        check("attachments: log out in the middle leaves no file", late == nil && filesUnder(root).isEmpty && !exists(root))
        let after = try? await store.url(for: file)
        check("attachments: nothing downloads after log out", after == nil && calls("report.txt") == 1)
    }

    private static func checkAttachmentPruning() async {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        func put(_ name: String, bytes: Int, daysOld: Double) -> URL {
            let dir = root.appending(path: name)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? Data(count: bytes).write(to: dir.appending(path: "f"))
            try? FileManager.default.setAttributes(
                [.modificationDate: Date.now.addingTimeInterval(-daysOld * 24 * 3600)], ofItemAtPath: dir.path(percentEncoded: false))
            return dir
        }
        let old = put("old", bytes: 10, daysOld: 8), older = put("a", bytes: 60, daysOld: 3)
        let newer = put("b", bytes: 60, daysOld: 2), newest = put("c", bytes: 60, daysOld: 1)
        _ = AttachmentStore(client: FilesFakeSite.client(), root: root, maxBytes: 130, maxAge: 7 * 24 * 3600)
        check("attachments: old copies go", !exists(old))
        check("attachments: the longest unused go while it is too big", !exists(older) && exists(newer) && exists(newest))
    }

    private static func checkAttachmentActions() async {
        let root = folder()
        let saved = folder()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: saved)
        }
        let session = attachmentSession(root: root)
        defer { session.stop() }
        FilesFakeSite.handle("/private/files/") { _ in .init(status: 200, json: "file body") }
        let window = offscreenWindow(Color.clear, width: 200, height: 100)
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
        window.contentView?.addSubview(view)

        func target(_ name: String) -> AttachmentTarget {
            let file = Attachment(path: "/private/files/\(name)", name: name, id: name)
            return AttachmentTarget(file: file, store: session.attachments) { [file] } isShown: { true }
        }
        func titles(_ name: String) -> [String] { target(name).menu(for: view).items.map(\.title) }
        check("attachments: a PDF's menu", titles("a.pdf") == ["Quick Look", "Open", "Save As…", "Share…"])
        check("attachments: a web page's menu has no Open", titles("a.html") == ["Quick Look", "Save As…", "Share…"])
        for name in ["a.command", "a.sh", "a.dmg", "a.pkg", "a.exe"] {
            check("attachments: \(name) has only Save As…", titles(name) == ["Save As…"])
        }

        var opened: [URL] = [], shared: [URL] = [], asked: [String] = []
        AttachmentScreen.open = { opened.append($0); return true }
        AttachmentScreen.share = { url, _ in shared.append(url) }
        target("a.pdf").open()
        await wait("attachments: Open hands over the downloaded file") {
            opened.first?.lastPathComponent == "a.pdf" && exists(opened[0])
        }
        target("b.sh").open()
        target("b.html").open()
        try? await Task.sleep(for: .milliseconds(100))
        check("attachments: Open does nothing for a script or a web page", opened.count == 1)
        AttachmentScreen.open = { _ in false }
        target("c.pdf").open()
        await wait("attachments: no app for it is said on the card") {
            session.attachments.states[target("c.pdf").file.key] == .failed("No app can open this file.")
        }

        target("a.pdf").share(from: view)
        await wait("attachments: Share gets the downloaded file") { shared.first?.lastPathComponent == "a.pdf" }

        let destination = saved.appending(path: "out.pdf")
        try? Data("was there".utf8).write(to: destination)
        AttachmentScreen.chooseDestination = { name, _ in asked.append(name); return destination }
        target("a.pdf").saveAs(in: window)
        await wait("attachments: Save As writes the file over the chosen one") {
            (try? String(contentsOf: destination, encoding: .utf8)) == "file body"
        }
        check("attachments: Save As offers the file's name", asked == ["a.pdf"])
        AttachmentScreen.chooseDestination = { _, _ in saved.appending(path: "no/such/folder/x") }
        target("d.sh").activate(in: window)
        await wait("attachments: a failed save says why, and a click on a script only saves") {
            if case .failed(let text) = session.attachments.states[target("d.sh").file.key] { return text.hasPrefix("Not saved.") }
            return false
        }
        check("attachments: a click on a script opens no preview", QuickLook.shared.items.isEmpty)
        AttachmentScreen.chooseDestination = { _, _ in nil }

        // The mouse on the part of a card that lies over it.
        let source = AttachmentSourceView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        window.contentView?.addSubview(source)
        source.target = target("a.pdf")
        var clicks = 0
        var drags: [NSDraggingItem] = []
        source.click = { _ in clicks += 1 }
        AttachmentScreen.startDrag = { _, item, _, _ in drags.append(item) }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: source.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        source.mouseDown(with: mouse(.leftMouseDown, 10, 10))
        source.mouseDragged(with: mouse(.leftMouseDragged, 11, 11))
        source.mouseUp(with: mouse(.leftMouseUp, 11, 11))
        check("attachments: a click that shakes a little is a click", clicks == 1 && drags.isEmpty)
        source.mouseDown(with: mouse(.leftMouseDown, 10, 10))
        source.mouseDragged(with: mouse(.leftMouseDragged, 40, 10))
        source.mouseDragged(with: mouse(.leftMouseDragged, 60, 10))
        source.mouseUp(with: mouse(.leftMouseUp, 10, 10))
        check("attachments: a drag starts once and is no click", drags.count == 1 && clicks == 1)
        check("attachments: a drag carries a file promise", drags.first?.item is NSFilePromiseProvider)
        source.mouseDown(with: mouse(.leftMouseDown, 10, 10))
        source.mouseUp(with: mouse(.leftMouseUp, 500, 10))
        check("attachments: letting go outside is no click", clicks == 1)
        check("attachments: the right button gives the menu", source.menu(for: mouse(.rightMouseDown, 10, 10))?.items.count == 4)
        window.contentView = nil
    }

    private static func checkAttachmentPreview() async {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = attachmentSession(root: root)
        defer {
            QuickLook.shared.close()
            session.stop()
        }
        FilesFakeSite.handle("/private/files/") { _ in .init(status: 200, json: "body") }
        let messages = [
            sent("p0", "/private/files/alone.pdf"), sent("p1", "/private/files/one.pdf", batch: "b"),
            sent("p2", "/private/files/two.png", batch: "b", kind: .image), sent("p3", "/private/files/run.sh", batch: "b"),
            sent("p4", "/private/files/three%20x.docx", batch: "b"), sent("p5", "/private/files/else.pdf", batch: "c"),
        ]
        let model = model(messages, session)
        let window = offscreenWindow(Color.clear, width: 200, height: 100)
        var shows = 0
        AttachmentScreen.showPreview = { shows += 1 }

        AttachmentTarget(messages[2], in: model)?.quickLook(in: window)
        await wait("attachments: the preview opens on the clicked file") { shows == 1 }
        let panel = QLPreviewPanel.shared()!
        check("attachments: the controller is in the window's responder chain",
              window.nextResponder === QuickLook.shared && QuickLook.shared.acceptsPreviewPanelControl(panel))
        QuickLook.shared.beginPreviewPanelControl(panel)
        check("attachments: the panel asks this controller", panel.dataSource === QuickLook.shared && !panel.isVisible)
        check("attachments: the files of the group, without the script", QuickLook.shared.numberOfPreviewItems(in: panel) == 3)
        check("attachments: on the clicked one", QuickLook.shared.index == 1)
        let titles = (0..<3).map { QuickLook.shared.previewPanel(panel, previewItemAt: $0)?.previewItemTitle ?? "" }
        check("attachments: their names in order", titles == ["one.pdf", "two.png", "three x.docx"])
        await wait("attachments: a neighbour is fetched when the panel asks for it") {
            QuickLook.shared.items.allSatisfy { $0.url != nil }
        }
        check("attachments: each item is its own file on disk",
              QuickLook.shared.items.map { $0.url?.lastPathComponent } == ["one.pdf", "two.png", "three x.docx"]
                  && QuickLook.shared.items.allSatisfy { $0.url.map(exists) == true })

        func key(_ characters: String, _ code: UInt16) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        check("attachments: Space closes the preview", QuickLook.shared.previewPanel(panel, handle: key(" ", 49)))
        check("attachments: the arrow keys are the panel's", !QuickLook.shared.previewPanel(panel, handle: key("\u{F703}", 124)))
        QuickLook.shared.endPreviewPanelControl(panel)

        AttachmentTarget(messages[0], in: model)?.quickLook(in: window)
        await wait("attachments: a file sent alone is alone") { shows == 2 && QuickLook.shared.items.map(\.title) == ["alone.pdf"] }

        // A second click while the first still downloads, and a conversation left in the meantime.
        FilesFakeSite.hold("else.pdf")
        AttachmentTarget(messages[5], in: model)?.quickLook(in: window)
        await wait("attachments: the slow one starts") { !FilesFakeSite.calls(matching: "else.pdf").isEmpty }
        AttachmentTarget(messages[1], in: model)?.quickLook(in: window)
        await wait("attachments: the later click opens") { shows == 3 }
        FilesFakeSite.release("else.pdf", .init(status: 200, json: "late"))
        try? await Task.sleep(for: .milliseconds(150))
        check("attachments: the earlier download opens nothing after it", shows == 3 && QuickLook.shared.items.count == 3)
        let gone = sent("p9", "/private/files/gone.pdf")
        model.items.append(TranscriptItem(message: gone, id: gone.id))
        FilesFakeSite.hold("gone.pdf")
        AttachmentTarget(gone, in: model)?.quickLook(in: window)
        await wait("attachments: the other one starts") { !FilesFakeSite.calls(matching: "gone.pdf").isEmpty }
        model.items = []
        FilesFakeSite.release("gone.pdf", .init(status: 200, json: "late"))
        try? await Task.sleep(for: .milliseconds(150))
        check("attachments: nothing opens after the conversation changed", shows == 3)

        // Staged files, straight from where they are.
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let staged = ["a.pdf", "b.command", "c.txt"].map { name -> StagedFile in
            let url = dir.appending(path: name)
            try? Data(name.utf8).write(to: url)
            return StagedFile(
                id: UUID(), url: url, name: name, size: 5, isImage: false, thumbnail: nil, orientedSize: nil,
                status: .uploading(progress: 0), isTemporaryFile: false, uploadID: nil)
        }
        StagedFilesStrip.preview(staged[2].id, of: staged, in: window)
        check("attachments: a staged file opens the same way, with the others",
              shows == 4 && QuickLook.shared.items.map(\.url) == [staged[0].url, staged[2].url] && QuickLook.shared.index == 1)
        session.stop()
        check("attachments: log out closes the preview", QuickLook.shared.items.isEmpty && window.nextResponder !== QuickLook.shared)
        window.contentView = nil
    }

    private static func samplePDF(at url: URL) {
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        context.beginPDFPage(nil)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(box)
        context.setFillColor(NSColor.systemRed.cgColor)
        context.fill(CGRect(x: 30, y: 300, width: 240, height: 60))
        context.setFillColor(NSColor.darkGray.cgColor)
        for line in 0..<9 { context.fill(CGRect(x: 30, y: 250 - line * 24, width: 240, height: 10)) }
        context.endPDFPage()
        context.closePDF()
    }

    private static func sampleMovie(at url: URL) async {
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return }
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<5 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { return }
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), 0x60, CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !input.isReadyForMoreMediaData { try? await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 5))
        }
        input.markAsFinished()
        await writer.finishWriting()
    }

    private static func checkAttachmentThumbnails() async {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = attachmentSession(root: dir.appending(path: "cache"))
        defer { session.stop() }
        session.seed([], in: "general")
        session.select("general")
        FilesFakeSite.handle("upload_file") { _ in
            .init(status: 200, json: #"{"message":{"name":"f","file_url":"/private/files/f","file_name":"f","file_size":1}}"#)
        }
        let pdf = dir.appending(path: "doc.pdf"), movie = dir.appending(path: "clip.mp4")
        let text = dir.appending(path: "notes.txt"), broken = dir.appending(path: "broken.pdf")
        samplePDF(at: pdf)
        await sampleMovie(at: movie)
        try? Data("first line\nsecond line\n".utf8).write(to: text)
        try? Data("%PDF-1.7 not really".utf8).write(to: broken)
        session.stageFiles([pdf, movie, text, broken], in: "general")
        func staged(_ name: String) -> StagedFile? { session.drafts["general"]?.files.first { $0.name == name } }
        check("attachments: a staged file has no thumbnail at first", staged("doc.pdf")?.thumbnail == nil)
        await wait("attachments: a PDF shows its first page") { staged("doc.pdf")?.thumbnail != nil }
        await wait("attachments: a movie shows a frame") { staged("clip.mp4")?.thumbnail != nil }
        await wait("attachments: a text file shows its text") { staged("notes.txt")?.thumbnail != nil }
        try? await Task.sleep(for: .milliseconds(700))
        check("attachments: a broken PDF keeps the icon", staged("broken.pdf") != nil && staged("broken.pdf")?.thumbnail == nil)
        let page = staged("doc.pdf")?.thumbnail
        check("attachments: a page is taller than wide and sharp at 2x", page.map { $0.height > $0.width && $0.height >= 56 } == true)

        let moved = dir.appending(path: "moved.pdf"), removed = dir.appending(path: "removed.pdf")
        samplePDF(at: moved)
        samplePDF(at: removed)
        session.stageFiles([moved], in: "general")
        try? FileManager.default.removeItem(at: moved)
        session.stageFiles([removed], in: "general")
        if let id = staged("removed.pdf")?.id { session.removeStagedFile(id, in: "general") }
        try? await Task.sleep(for: .milliseconds(1500))
        check("attachments: a file gone from disk keeps the icon", staged("moved.pdf") != nil && staged("moved.pdf")?.thumbnail == nil)
        check("attachments: a removed file does not come back with its thumbnail", staged("removed.pdf") == nil)
    }

    private static func checkAttachmentPromise() async {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = attachmentSession(root: dir.appending(path: "cache"))
        defer { session.stop() }
        FilesFakeSite.handle("good.txt") { _ in .init(status: 200, json: "promised bytes") }
        FilesFakeSite.handle("bad.txt") { _ in .init(status: 404, json: "{}") }

        func keep(_ name: String, path: String) async -> (name: String, url: URL, error: String?) {
            let file = Attachment(path: "/private/files/\(path)", name: name, id: path)
            let provider = FilePromise.provider(for: file, in: session.attachments)
            let promise = provider.delegate as! FilePromise
            let offered = promise.filePromiseProvider(provider, fileNameForType: provider.fileType)
            let url = dir.appending(path: "drop-\(offered)")
            let error: String? = await withCheckedContinuation { done in
                promise.filePromiseProvider(provider, writePromiseTo: url) { done.resume(returning: $0?.localizedDescription) }
            }
            return (offered, url, error)
        }
        let good = await keep("Good report.txt", path: "good.txt")
        check("attachments: a drop keeps the original name", good.name == "Good report.txt")
        check("attachments: and writes the same bytes",
              good.error == nil && (try? String(contentsOf: good.url, encoding: .utf8)) == "promised bytes")
        let bad = await keep("bad.txt", path: "bad.txt")
        check("attachments: a failed drop says why", bad.error == "This file is no longer on the site.")
        check("attachments: and leaves nothing", !exists(bad.url))
        let taken = await keep("Good report.txt", path: "good.txt")
        check("attachments: a drop over a file that is there leaves it",
              taken.error != nil && (try? String(contentsOf: taken.url, encoding: .utf8)) == "promised bytes")
        check("attachments: a promise says what kind of file it is",
              FilePromise.provider(for: Attachment(path: "p", name: "a.pdf", id: "i"), in: session.attachments).fileType == UTType.pdf.identifier)
    }

    private static func found<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
        (view as? Kind).map { [$0] } ?? view.subviews.flatMap { found(kind, in: $0) }
    }

    /// SwiftUI builds its accessibility tree only once someone asks for it.
    static func askAsVoiceOver() {
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
    }

    static func accessibilityElements(_ element: Any, depth: Int = 0) -> [NSObject] {
        guard depth < 40, let object = element as? NSObject else { return [] }
        // A list's own rows do not answer by key.
        let children = object.responds(to: NSSelectorFromString("accessibilityChildren"))
            ? object.value(forKey: "accessibilityChildren") as? [Any] ?? [] : []
        return [object] + children.flatMap { accessibilityElements($0, depth: depth + 1) }
    }

    private static func checkAttachmentRows() async {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = attachmentSession(root: root)
        defer { session.stop() }
        let store = session.attachments

        let names = ["a.pdf", "b.xlsx", "c.docx", "d.csv", "e.zip", "f.md", "g.mp4", "LICENSE", "h.zzz", "I.TAR.GZ"]
        let messages = (0..<200).map { sent("r\($0)", "/private/files/\($0)-\(names[$0 % names.count])") }
        let model = model(messages, session)

        // One height in every state.
        func height(_ message: Message) -> CGFloat {
            NSHostingController(rootView: FileCard(message: message, model: model).frame(width: 420))
                .sizeThatFits(in: CGSize(width: 420, height: 1000)).height
        }
        let file = Attachment(messages[0])!
        let plain = height(messages[0])
        FilesFakeSite.hold("0-a.pdf")
        let download = Task { try? await store.url(for: file) }
        await wait("attachments: the card has a download") { store.states[file.key] == .downloading(progress: 0, isShown: true) }
        let downloading = height(messages[0])
        FilesFakeSite.release("0-a.pdf", .init(status: 403, json: "{}"))
        _ = await download.value
        check("attachments: a card is as high downloading and failed as at rest", plain == downloading && plain == height(messages[0]))

        // 200 file rows: no request, and one icon lookup for each extension at most.
        let requests = FilesFakeSite.calls(matching: "/").count
        let lookups = FileIcon.lookups
        var actions = model.actions!
        actions.files = store
        let view = TranscriptView(
            channelID: "general", items: messages.map { TranscriptItem(message: $0, id: $0.id) }, users: session.users,
            channelNames: session.channelNames, currentUserID: session.me.id, timeZone: .gmt, hasOlder: false,
            isLoadingOlder: false, firstUnreadID: nil, threads: [:], onlineIDs: [], canCreateThread: false, actions: actions)
        let window = offscreenWindow(view, width: 560, height: 500)
        await wait(until: { found(NSScrollView.self, in: window.contentView!).first?.documentView != nil })
        guard let scroll = found(NSScrollView.self, in: window.contentView!).first, let table = scroll.documentView
        else { return check("attachments: the transcript is there", false) }
        await wait("attachments: 200 rows are in the transcript") { table.frame.height > 200 * 60 }
        var rows = 0
        var y = table.frame.height - scroll.contentView.bounds.height
        while y > 0 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            window.layoutIfNeeded()
            rows += 1
            y -= 300
            try? await Task.sleep(for: .milliseconds(5))
        }
        check("attachments: scrolled through the file rows", rows > 30)
        check("attachments: scrolling asks the site for nothing", FilesFakeSite.calls(matching: "/").count == requests)
        check("attachments: and looks up each extension once at most", FileIcon.lookups - lookups <= names.count)

        // A click on the card lands on the part that lies over it, and not where Save As… is.
        scroll.contentView.scroll(to: .zero)
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(100))
        guard let source = found(AttachmentSourceView.self, in: window.contentView!).first(where: { !$0.visibleRect.isEmpty }) else {
            return check("attachments: a row has the part that takes the mouse", false)
        }
        let middle = source.convert(NSPoint(x: source.bounds.midX, y: source.bounds.midY), to: window.contentView!.superview)
        check("attachments: the mouse on a card reaches it", window.contentView!.hitTest(middle) === source)
        check("attachments: it leaves the Save As… button free", source.bounds.width < 270)

        // VoiceOver.
        askAsVoiceOver()
        let card = offscreenWindow(FileCard(message: messages[0], model: model).padding(), width: 360, height: 90)
        try? await Task.sleep(for: .milliseconds(100))
        let elements = accessibilityElements(card.contentView!)
        let labels = elements.compactMap { $0.value(forKey: "accessibilityLabel") as? String }
        check("attachments: VoiceOver reads the name, type and size",
              labels.contains { $0.hasPrefix("0-a.pdf, \(FileCard.subtitle(type: "pdf", fileSize: 2048))") && $0.contains("access") })
        let actionNames = Set(elements.flatMap { ($0.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction]) ?? [] }.map(\.name))
        check("attachments: VoiceOver offers Quick Look and Save As…", actionNames.isSuperset(of: ["Quick Look", "Save As…"]))
        window.contentView = nil
        card.contentView = nil
    }

    // MARK: Live

    static func checkAttachmentsLive(_ aliceLogin: Credentials, _ bobLogin: Credentials, dm: String) async {
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier())
        else { return check("attachments live: fresh sessions open", false) }
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        bob.attachments = AttachmentStore(client: bob.client, root: dir.appending(path: "bob"))
        alice.start()
        bob.start()
        alice.isWindowActive = true
        alice.select(dm)
        bob.select(dm)
        await wait("attachments live: DM loads") { alice.windows[dm]?.isLoaded == true && bob.windows[dm]?.isLoaded == true }

        let tag = UUID().uuidString.prefix(8)
        let pdf = dir.appending(path: "selftest-\(tag).pdf"), png = dir.appending(path: "selftest-\(tag).png")
        let text = dir.appending(path: "selftest नमस्ते #1 \(tag).txt")
        samplePDF(at: pdf)
        try? sampleBannerPNG().write(to: png)
        try? Data("attachment check \(tag)\n".utf8).write(to: text)
        let sources = [pdf, png, text]
        var fileNames: [String] = [], messageIDs: [String] = []

        alice.stageFiles(sources, in: dm)
        await wait("attachments live: uploads finish") {
            alice.drafts[dm]?.files.count == 3 && alice.drafts[dm]?.files.allSatisfy(\.isUploaded) == true
        }
        fileNames += alice.drafts[dm]?.files.compactMap(\.uploaded?.name) ?? []
        alice.send(in: dm)
        func received() -> [Message] {
            bob.items(in: dm).map(\.message).filter { $0.filePath?.contains(tag.lowercased()) == true || $0.filePath?.contains(tag) == true }
        }
        await wait("attachments live: bob receives the three files") { received().count == 3 }
        messageIDs += received().map(\.id)

        func digest(_ url: URL) -> String {
            (try? Data(contentsOf: url)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "-"
        }
        for (source, message) in zip(sources, received()) {
            guard let file = Attachment(message) else { check("attachments live: a sent message has a file", false); continue }
            let copy = try? await bob.attachments.url(for: file)
            check("attachments live: bob's copy of the \(source.pathExtension) has the same SHA-256",
                  copy.map(digest) == digest(source))
        }
        check("attachments live: one group of three for the preview",
              received().first.map { AttachmentTarget.group(of: $0, among: bob.items(in: dm).map(\.message)).count } == 3)

        // A file that is not Bob's to read, then one that is deleted, and a large one for the progress.
        do {
            let secret = dir.appending(path: "selftest-private-\(tag).txt")
            try Data("only alice \(tag)".utf8).write(to: secret)
            let uploaded = try await alice.client.uploadFile(at: secret, fileName: secret.lastPathComponent)
            fileNames.append(uploaded.name)
            let forbidden = Attachment(path: uploaded.fileURL, name: uploaded.fileName, id: "forbidden")
            let refused = try? await bob.attachments.url(for: forbidden)
            check("attachments live: a file bob may not read is refused with the reason",
                  refused == nil && bob.attachments.states[forbidden.key] == .failed("Deleted, or you don't have access."))
            try await alice.client.deleteFile(name: uploaded.name)
            let gone = Attachment(path: uploaded.fileURL, name: uploaded.fileName, id: "gone")
            let missing = try? await bob.attachments.url(for: gone)
            print("      the server on a deleted file: \(bob.attachments.states[gone.key].map { "\($0)" } ?? "no state")")
            check("attachments live: a deleted file gives a reason",
                  missing == nil && bob.attachments.states[gone.key] == .failed("Deleted, or you don't have access."))

            let big = dir.appending(path: "selftest-big-\(tag).txt")
            try Data(repeating: 65, count: 12 << 20).write(to: big)
            let large = try await alice.client.uploadFile(at: big, fileName: big.lastPathComponent)
            fileNames.append(large.name)
            let seen = OSAllocatedUnfairLock(initialState: [Double]())
            let temporary = try await alice.client.download(large.fileURL) { value in seen.withLock { $0.append(value) } }
            check("attachments live: a large download reports its progress", seen.withLock { $0.contains { $0 > 0 } })
            check("attachments live: and arrives whole", digest(temporary) == digest(big))
            try? FileManager.default.removeItem(at: temporary)
            let running = Task { try await alice.client.download(large.fileURL) }
            running.cancel()
            let after = await running.result
            if case .success(let url) = after { try? FileManager.default.removeItem(at: url) }
            check("attachments live: a cancelled download ends as cancelled", { if case .failure(let error) = after { return error is CancellationError }; return false }())
        } catch {
            check("attachments live: the extra files go up (\(error.userText))", false)
        }

        await delete(messageIDs, as: alice)
        for name in fileNames { try? await alice.client.deleteFile(name: name) }
        alice.stop()
        bob.stop()
    }

    // MARK: Scenes

    private static func sceneTranscript(_ messages: [Message], _ session: Session, states: [Int: AttachmentStore.State] = [:]) -> TranscriptView {
        for (index, state) in states {
            session.attachments.setForChecks(state, for: Attachment(messages[index])!)
        }
        var actions = TranscriptActions(
            loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in }, react: { _, _ in },
            openThread: { _ in }, openChannel: { _ in }, openInBrowser: { _ in }, loadData: { _ in SelfTest.sampleBannerPNG() },
            replyInThread: { _ in }, threadAppeared: { _ in })
        actions.files = session.attachments
        return TranscriptView(
            channelID: "general", items: messages.map { TranscriptItem(message: $0, id: $0.id) }, users: session.users,
            channelNames: session.channelNames, currentUserID: session.me.id, timeZone: .gmt, hasOlder: false,
            isLoadingOlder: false, firstUnreadID: nil, threads: [:], onlineIDs: [], canCreateThread: false, actions: actions)
    }

    private static func sceneFiles(_ names: [String]) -> [Message] {
        names.enumerated().map { index, name in
            var message = sent("s\(index)", "/private/files/\(name)", kind: name.hasSuffix(".png") ? .image : .file)
            message.createdAt = String(format: "2026-12-31 10:%02d:00.000000", index)
            message.fileSize = 1_240_000 / (index + 1)
            if message.kind == .image { (message.imageWidth, message.imageHeight) = (600, 240) }
            return message
        }
    }

    static func attachmentCardsScene() -> some View {
        sceneTranscript(
            sceneFiles([
                "Report.pdf", "Budget.xlsx", "Specs.docx", "Rows.csv", "Photos.zip", "Notes.md", "Demo.mp4", "LICENSE",
                "Blob.zzzunknown", "Backup.TAR.GZ", "नमस्ते-a-very-long-file-name-that-has-to-be-cut-in-the-middle-of-it.pdf",
            ]), syntheticSession())
    }

    static func attachmentStatesScene() -> some View {
        sceneTranscript(
            sceneFiles(["Video.mp4", "Gone.pdf", "Locked.docx", "Photo.png", "Missing.png"]), syntheticSession(),
            states: [
                0: .downloading(progress: 0.43, isShown: true), 1: .failed("This file is no longer on the site."),
                2: .failed("Can't reach the site."),
                3: .downloading(progress: 0.7, isShown: true), 4: .failed("Deleted, or you don't have access."),
            ])
    }

    static func attachmentNarrowScene() -> some View {
        let session = syntheticSession()
        var messages = sceneFiles(["Quarterly-Report-final-v7.pdf", "नमस्ते दुनिया 👋.xlsx", "Big-video.mp4", "Diagram.png"])
        (messages[0].html, messages[0].plainText) = ("<p>Numbers for Monday</p>", "Numbers for Monday")
        return VStack(spacing: 0) {
            ThreadRoot(session: session, message: messages[0])
            Divider()
            sceneTranscript(
                Array(messages.dropFirst()), session, states: [1: .downloading(progress: 0.08, isShown: true)])
        }
        .background(Theme.card)
    }

    /// Real first pages, as the system draws them.
    static func attachmentStagedScene() async -> some View {
        let dir = folder()
        let session = attachmentSession(root: dir.appending(path: "cache"))
        session.seed([], in: "general")
        session.select("general")
        FilesFakeSite.handle("upload_file") { _ in
            .init(status: 200, json: #"{"message":{"name":"f","file_url":"/private/files/f","file_name":"f","file_size":1}}"#)
        }
        let pdf = dir.appending(path: "Quarterly report.pdf"), movie = dir.appending(path: "Demo.mp4")
        samplePDF(at: pdf)
        await sampleMovie(at: movie)
        var urls = [pdf, movie]
        for name in ["notes.txt", "archive.zip", "broken.pdf", "setup.dmg"] {
            let url = dir.appending(path: name)
            try? Data((name == "notes.txt" ? "Release notes\n\n- icons\n- preview\n- drag out\n" : "%PDF nothing").utf8).write(to: url)
            urls.append(url)
        }
        session.stageFiles(urls, in: "general")
        await wait(until: {
            let files = session.drafts["general"]?.files ?? []
            return files.filter { $0.thumbnail != nil }.count >= 3 && files.allSatisfy(\.isUploaded)
        }, for: .seconds(8))
        return VStack(spacing: 0) {
            Spacer()
            ComposerView(session: session, channelID: "general")
        }
        .background(Theme.card)
    }
}
#endif
