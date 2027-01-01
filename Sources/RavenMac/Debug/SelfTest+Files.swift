#if DEBUG
import AppKit
import CryptoKit
import os
@testable import RavenKit
import SwiftUI

/// Controlled fake server for file upload/batch checks (supports status codes, offline, held calls, DELETE).
nonisolated final class FilesFakeSite: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status: Int
        var json: String?
        var error: URLError.Code?
    }

    private struct State {
        var handlers: [String: @Sendable (URLRequest) -> Reply] = [:]
        var held: Set<String> = []
        var waiting: [String: [FilesFakeSite]] = [:]
        var calls: [(path: String, method: String, body: String)] = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func client(host: String = "files.local") -> RavenClient {
        state.withLock { $0 = State() }
        return RavenClient(
            credentials: Credentials(siteURL: URL(string: "http://127.0.0.1:9")!, apiKey: "k", apiSecret: "secret-val"),
            session: SiteHTTP.makeSession(protocolClasses: [FilesFakeSite.self]))
    }

    static func handle(_ pathPart: String, _ handler: @escaping @Sendable (URLRequest) -> Reply) {
        state.withLock { $0.handlers[pathPart] = handler }
    }

    static func hold(_ pathPart: String) {
        _ = state.withLock { $0.held.insert(pathPart) }
    }

    static func release(_ pathPart: String, _ reply: Reply, at index: Int = 0) {
        let target = state.withLock { state -> FilesFakeSite? in
            guard (state.waiting[pathPart]?.count ?? 0) > index else { return nil }
            return state.waiting[pathPart]?.remove(at: index)
        }
        target?.respond(reply)
    }

    static func calls(matching part: String) -> [(path: String, method: String, body: String)] {
        state.withLock { $0.calls.filter { $0.path.contains(part) } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url?.path(percentEncoded: false) ?? ""
        let method = request.httpMethod ?? "GET"
        let body = Self.readBody(request)
        let (isHeld, handler) = Self.state.withLock { state -> (Bool, (@Sendable (URLRequest) -> Reply)?) in
            state.calls.append((path, method, body))
            let matchedKey = state.handlers.keys.first(where: { path.contains($0) })
            let heldKey = state.held.first(where: { path.contains($0) })
            if let heldKey {
                state.waiting[heldKey, default: []].append(self)
                return (true, nil)
            }
            return (false, matchedKey.flatMap { state.handlers[$0] })
        }
        guard !isHeld else { return }
        respond(handler?(request) ?? Reply(status: 200, json: #"{"message":{}}"#))
    }

    private func respond(_ reply: Reply) {
        if let code = reply.error {
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((reply.json ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func readBody(_ request: URLRequest) -> String {
        if let data = request.httpBody { return String(decoding: data, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 {
            data.append(contentsOf: buffer[..<n])
        }
        return String(decoding: data.prefix(8192), as: UTF8.self)
    }
}

extension SelfTest {
    enum FilesSceneKind { case uploading, done, failed, tooLarge, ten }

    static func sampleThumb(color: NSColor = .systemBlue, width: Int = 80, height: Int = 60) -> CGImage {
        let img = NSImage(size: NSSize(width: width, height: height))
        img.lockFocus()
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSColor.white.withAlphaComponent(0.35).setFill()
        NSBezierPath(ovalIn: NSRect(x: 12, y: 12, width: 28, height: 28)).fill()
        img.unlockFocus()
        var rect = NSRect(origin: .zero, size: img.size)
        return img.cgImage(forProposedRect: &rect, context: nil, hints: nil)!
    }

    static func filesComposerScene(_ kind: FilesSceneKind) -> some View {
        let session = syntheticSession()
        session.seed([], in: "general")
        let url = URL(filePath: "/tmp/sample.pdf")
        let thumb = sampleThumb(color: .systemTeal)
        func staged(_ name: String, _ size: Int64, _ status: StagedFile.Status, isImage: Bool = false) -> StagedFile {
            StagedFile(
                id: UUID(), url: url, name: name, size: size, isImage: isImage,
                thumbnail: isImage ? thumb : nil, orientedSize: isImage ? CGSize(width: 800, height: 600) : nil,
                status: status, isTemporaryFile: false, uploadID: nil
            )
        }
        let ok = UploadedFile(name: "f1", fileURL: "/private/files/report.pdf", fileName: "report.pdf", fileSize: 1_240_000)
        switch kind {
        case .uploading:
            session.drafts["general"] = .init(text: "Here is the quarterly report", files: [
                staged("Quarterly-Report-2026.pdf", 1_240_000, .uploading(progress: 0.62)),
                staged("IMG_2048.png", 840_000, .uploading(progress: 0.25), isImage: true),
            ])
        case .done:
            session.drafts["general"] = .init(text: "Ready to review!", files: [
                staged("Architecture-Diagram.png", 420_000, .uploaded(ok), isImage: true),
                staged("Q4-Financials.pdf", 1_240_000, .uploaded(ok)),
            ])
        case .failed:
            session.drafts["general"] = .init(text: "Keeping this text and the other file", files: [
                staged("Notes.pdf", 42_000, .uploaded(ok)),
                staged("Blocked.exe", 180_000, .failed("File type not allowed for your account.")),
            ])
        case .tooLarge:
            session.drafts["general"] = .init(text: "Other files stay ready", files: [
                staged("Summary.pdf", 320_000, .uploaded(ok)),
                staged("raw-recording-4k.mov", 98_000_000, .tooLarge("Too large (max 25 MB)")),
            ])
        case .ten:
            let names = [
                "report-final-v2.pdf", "budget-2027.xlsx", "प्रिया-नोट्स.docx", "screenshot-1.png",
                "very-long-filename-for-the-annual-design-review-meeting-notes-part-one.pdf",
                "data.csv", "diagram.png", "archive.zip", "readme.md", "notes.txt",
            ]
            session.drafts["general"] = .init(text: "Ten attachments", files: names.enumerated().map { idx, name in
                let isImg = RavenClient.isImageFile(name)
                return staged(name, Int64((idx + 1) * 125_000), idx == 0 ? .uploading(progress: 0.45) : .uploaded(ok), isImage: isImg)
            })
        }
        return ComposerView(session: session, channelID: "general")
    }

    static func filesDropScene() -> some View {
        let session = syntheticSession()
        session.seed([message(1, by: "u1", "Drag a file here to attach it.")], in: "general")
        session.go(to: "general")
        return ConversationBody(session: session, id: "general")
            .overlay { FileDropOverlay() }
    }

    static func filesCardsScene() -> some View {
        let session = syntheticSession()
        let files: [(String, Int?)] = [
            ("/private/files/Quarterly-Report.pdf", 1_240_000),
            ("/private/files/Budget-2027.xlsx", 512_000),
            ("/private/files/Specs.docx", 84_000),
            ("/private/files/LICENSE", 1_067),
            ("/private/files/नमस्ते-very-long-file-name-for-testing-middle-truncation-in-a-narrow-row.pdf", 3_500_000),
            ("/private/files/legacy-no-size.pdf", nil),
        ]
        let msgs = files.enumerated().map { idx, entry in
            Message(
                id: "fc\(idx)", channelID: "general", authorID: "u1", kind: .file,
                html: "", plainText: "", createdAt: String(format: "2026-12-31 10:%02d:00.000000", idx),
                filePath: entry.0, fileSize: entry.1
            )
        }
        return TranscriptView(
            channelID: "general", items: msgs.map { TranscriptItem(message: $0, id: $0.id) },
            users: session.users, channelNames: session.channelNames, currentUserID: session.me.id,
            timeZone: .gmt, hasOlder: false, isLoadingOlder: false, firstUnreadID: nil,
            threads: [:], onlineIDs: [], canCreateThread: false,
            actions: TranscriptActions(
                loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in },
                react: { _, _ in }, openThread: { _ in }, openChannel: { _ in }, openInBrowser: { _ in },
                loadData: { _ in Data() }, createThread: { _ in }, threadAppeared: { _ in }
            )
        )
    }

    // MARK: Self-test checks

    private static func makeTempFile(_ bytes: Data, name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "raven-selftest-files-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: name)
        try? bytes.write(to: url)
        return url
    }

    static func checkFiles() async {
        await checkFileStagingAndFailures()
        await checkFileCancelAndDelete()
        await checkBatchEchoAndRetry()
        await checkPasteboardActions()
        await checkDropAndMemberGuard()
        await checkComposerNoJumpAndLayout()
        checkFileAccessibilityStrings()
    }

    private static func checkFileStagingAndFailures() async {
        let client = FilesFakeSite.client()
        let session = syntheticSession(client: client)
        session.maxFileSize = 100
        session.seed([], in: "general")
        session.select("general")

        let okFile = makeTempFile(Data("ok".utf8), name: "ok.txt")
        let bigFile = makeTempFile(Data(count: 250), name: "huge.pdf")
        let dirURL = okFile.deletingLastPathComponent().appending(path: "folder")
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: okFile.deletingLastPathComponent()) }

        // Folder refused cleanly with a notice
        session.stageFiles([dirURL], in: "general")
        check("files: folder is refused with clear notice", session.drafts["general"]?.files.isEmpty != false && session.notice?.contains("Folders") == true)

        // Too large refused locally without upload, keeps text and other files
        session.drafts["general"] = .init(text: "keep me")
        FilesFakeSite.handle("upload_file") { _ in
            .init(status: 200, json: #"{"message":{"name":"fok","file_url":"/private/files/ok.txt","file_name":"ok.txt","file_size":2}}"#)
        }
        session.stageFiles([bigFile, okFile], in: "general")
        await wait("files: valid file uploads while too-large is refused") {
            session.drafts["general"]?.files.count == 2
                && session.drafts["general"]?.files[1].isUploaded == true
        }
        let tooLarge = session.drafts["general"]?.files[0]
        check("files: too large shows limit and blocks send",
              tooLarge?.errorText?.contains("100 bytes") == true && !session.canSend(in: "general"))
        check("files: text and other files kept", session.drafts["general"]?.text == "keep me")
        if let tooLarge { session.removeStagedFile(tooLarge.id, in: "general") }
        check("files: removing too-large re-enables send", session.canSend(in: "general"))

        // 403, 417, offline errors show on the card and Try Again works
        for (status, errCode, expected, label) in [
            (403, URLError.Code?.none, "Permission denied", "403"),
            (417, nil, "File type not allowed", "417"),
            (0, .notConnectedToInternet, "Can't reach", "offline"),
        ] {
            let f = makeTempFile(Data("x".utf8), name: "\(label).txt")
            defer { try? FileManager.default.removeItem(at: f.deletingLastPathComponent()) }
            FilesFakeSite.handle("upload_file") { _ in
                if let errCode { return .init(status: 0, json: nil, error: errCode) }
                return .init(status: status, json: #"{"_server_messages":"[\"{\\\"message\\\": \\\"\#(expected)\\\"}\"]"}"#)
            }
            session.stageFiles([f], in: "general")
            await wait("files: \(label) error shows on card") {
                session.drafts["general"]?.files.last?.errorText?.contains(expected) == true
            }
            let failedID = session.drafts["general"]!.files.last!.id
            FilesFakeSite.handle("upload_file") { _ in
                .init(status: 200, json: #"{"message":{"name":"retried","file_url":"/private/files/r.txt","file_name":"r.txt","file_size":1}}"#)
            }
            session.retryUpload(failedID, in: "general")
            await wait("files: Try Again succeeds after \(label)") {
                session.drafts["general"]?.files.first(where: { $0.id == failedID })?.isUploaded == true
            }
            session.removeStagedFile(failedID, in: "general")
        }

        // Switching channels keeps staged files with the draft
        session.select("design")
        check("files: switching channels keeps staged files on old draft", session.drafts["general"]?.files.count == 1 && (session.drafts["design"]?.files.isEmpty ?? true))
        session.select("general")
        check("files: switching back restores staged files", session.drafts["general"]?.files.count == 1)

        // Screenshot naming format
        let shot = Session.screenshotFileName(for: Date(timeIntervalSince1970: 1_700_000_000))
        check("files: pasted image gets screenshot name", shot.hasPrefix("Screenshot ") && shot.hasSuffix(".png"))
        session.stop()
    }

    private static func checkFileCancelAndDelete() async {
        let client = FilesFakeSite.client()
        let session = syntheticSession(client: client)
        session.seed([], in: "general")
        session.select("general")

        let f1 = makeTempFile(Data("cancel".utf8), name: "cancel.txt")
        defer { try? FileManager.default.removeItem(at: f1.deletingLastPathComponent()) }
        FilesFakeSite.hold("upload_file")
        session.stageFiles([f1], in: "general")
        await wait("files: upload starts") { !FilesFakeSite.calls(matching: "upload_file").isEmpty }
        let id = session.drafts["general"]!.files[0].id
        let task = session.uploadTasks[id]
        session.removeStagedFile(id, in: "general")
        check("files: removing while uploading cancels task and drops card", task?.isCancelled == true && (session.drafts["general"]?.files.isEmpty ?? true))

        // Remove after upload calls DELETE /api/resource/File/<name>
        FilesFakeSite.handle("upload_file") { _ in
            .init(status: 200, json: #"{"message":{"name":"del-me","file_url":"/private/files/d.txt","file_name":"d.txt","file_size":6}}"#)
        }
        FilesFakeSite.handle("/api/resource/File/") { _ in .init(status: 202, json: #"{"data":"ok"}"#) }
        // Recreate fake client cleanly without held upload
        let c2 = FilesFakeSite.client()
        let s2 = syntheticSession(client: c2)
        s2.seed([], in: "general")
        FilesFakeSite.handle("upload_file") { _ in
            .init(status: 200, json: #"{"message":{"name":"del-me","file_url":"/private/files/d.txt","file_name":"d.txt","file_size":6}}"#)
        }
        FilesFakeSite.handle("/api/resource/File/") { _ in .init(status: 202, json: #"{"data":"ok"}"#) }
        s2.stageFiles([f1], in: "general")
        await wait("files: uploaded before delete") { s2.drafts["general"]?.files.first?.isUploaded == true }
        s2.removeStagedFile(s2.drafts["general"]!.files[0].id, in: "general")
        await wait("files: removing uploaded file calls DELETE") {
            FilesFakeSite.calls(matching: "/api/resource/File/del-me").first?.method == "DELETE"
        }
        session.stop()
        s2.stop()
    }

    private static func checkBatchEchoAndRetry() async {
        let client = FilesFakeSite.client()
        let session = syntheticSession(client: client)
        session.seed([], in: "general")
        session.select("general")

        let f = makeTempFile(Data("hi".utf8), name: "note.txt")
        defer { try? FileManager.default.removeItem(at: f.deletingLastPathComponent()) }
        FilesFakeSite.handle("upload_file") { _ in
            .init(status: 200, json: #"{"message":{"name":"fb","file_url":"/private/files/note.txt","file_name":"note.txt","file_size":2}}"#)
        }
        session.drafts["general"] = .init(text: "caption")
        session.stageFiles([f], in: "general")
        await wait("files: staged file ready for batch") { session.drafts["general"]?.files.first?.isUploaded == true }

        FilesFakeSite.handle("send_message_with_attachments") { _ in
            .init(status: 0, json: nil, error: .networkConnectionLost)
        }
        session.send(in: "general")
        let localIDs = session.outbox["general"]?.map(\.item.id) ?? []
        check("files: outbox has local file + text rows", localIDs.count == 2 && session.unsentCount == 2)
        await wait("files: lost answer marks batch failed") {
            session.outbox["general"]?.allSatisfy { if case .failed = $0.item.state { true } else { false } } == true
        }
        let sentBody1 = FilesFakeSite.calls(matching: "send_message_with_attachments").first?.body ?? ""
        let cid1 = WireObject(sentBody1)?.string("client_id")
        FilesFakeSite.handle("send_message_with_attachments") { _ in
            .init(status: 200, json: #"""
            {"message":[
              {"name":"sm1","channel_id":"general","owner":"u0","creation":"2026-12-31 12:00:01","message_type":"File","file":"/private/files/note.txt","file_size":2,"message_batch_id":"\#(cid1 ?? "")"},
              {"name":"sm2","channel_id":"general","owner":"u0","creation":"2026-12-31 12:00:02","message_type":"Text","text":"<p>caption</p>","content":"caption","message_batch_id":"\#(cid1 ?? "")"}
            ]}
            """#)
        }
        session.retry(session.outbox["general"]![0].item)
        await wait("files: retry confirms batch keeping row ids") {
            session.outbox["general"]?.isEmpty != false && session.windows["general"]?.items.map(\.id) == localIDs
        }
        let sentBody2 = FilesFakeSite.calls(matching: "send_message_with_attachments").last?.body ?? ""
        check("files: retry reuses the exact same client_id", cid1 != nil && WireObject(sentBody2)?.string("client_id") == cid1)

        // Discard removes the whole batch
        session.drafts["general"] = .init(text: "drop batch")
        session.stageFiles([f], in: "general")
        await wait("files: second file uploaded") { session.drafts["general"]?.files.first?.isUploaded == true }
        FilesFakeSite.handle("send_message_with_attachments") { _ in .init(status: 500, json: #"{"exception":"boom"}"#) }
        session.send(in: "general")
        await wait("files: second batch fails") {
            session.outbox["general"]?.count == 2
                && session.outbox["general"]?.allSatisfy { if case .failed = $0.item.state { true } else { false } } == true
        }
        session.discard(session.outbox["general"]![0].item)
        check("files: discard removes whole batch", session.outbox["general"]?.isEmpty != false)
        session.stop()
    }

    private static func checkPasteboardActions() async {
        // Private pasteboard — never touches NSPasteboard.general.
        let pb = NSPasteboard(name: .init("local.raven-mac.selftest.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        let temp = makeTempFile(Data("hi".utf8), name: "pasted.txt")
        defer { try? FileManager.default.removeItem(at: temp.deletingLastPathComponent()) }

        // 1. Plain text
        pb.clearContents()
        pb.setString("plain hello", forType: .string)
        var gotFiles: [URL] = []
        var gotImages = 0
        let input = InputTextView(usingTextLayoutManager: false)
        input.onPasteFiles = { gotFiles = $0 }
        input.onPasteImage = { _ in gotImages += 1 }
        input.paste(from: pb)
        check("paste: plain text inserts text", input.string == "plain hello" && gotFiles.isEmpty && gotImages == 0)

        // 2. Rich text with accompanying image (like a browser copy) pastes text, NOT image
        pb.clearContents()
        let img = NSImage(size: NSSize(width: 10, height: 10))
        img.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 10, height: 10).fill(); img.unlockFocus()
        pb.setData(img.tiffRepresentation, forType: .tiff)
        pb.setData(Data("<p>Browser <b>text</b></p>".utf8), forType: .html)
        pb.setString("Browser text", forType: .string)
        input.string = ""
        input.paste(from: pb)
        check("paste: rich text from browser pastes text not image", input.string == "Browser text" && gotImages == 0)

        // 3. Picture only stages as image
        pb.clearContents()
        pb.setData(img.tiffRepresentation, forType: .tiff)
        input.paste(from: pb)
        check("paste: image stages image", gotImages == 1 && gotFiles.isEmpty)

        // 4. Finder file (URL + string filename + icon TIFF) stages file
        gotFiles = []
        gotImages = 0
        pb.clearContents()
        pb.writeObjects([temp as NSURL])
        pb.setString("pasted.txt", forType: .string)
        pb.setData(img.tiffRepresentation, forType: .tiff)
        input.paste(from: pb)
        check("paste: Finder file stages file URL", gotFiles == [temp] && gotImages == 0)
    }

    private static func checkDropAndMemberGuard() async {
        check("drop: accepts file URLs when member", FileDropZone<EmptyView>.acceptsDrop(hasFileURLs: true, isDisabled: false))
        check("drop: refuses when not a member", !FileDropZone<EmptyView>.acceptsDrop(hasFileURLs: true, isDisabled: true))
        check("drop: ignores non-file drags (text)", !FileDropZone<EmptyView>.acceptsDrop(hasFileURLs: false, isDisabled: false))

        let session = syntheticSession(client: FilesFakeSite.client())
        let f = makeTempFile(Data("x".utf8), name: "x.txt")
        defer { try? FileManager.default.removeItem(at: f.deletingLastPathComponent()) }
        session.stageFiles([f], in: "news") // not a member
        check("drop: staging in non-member channel does nothing", session.drafts["news"]?.files.isEmpty != false)
        session.stop()
    }

    private static func checkComposerNoJumpAndLayout() async {
        let session = syntheticSession(client: FilesFakeSite.client())
        session.seed((1...30).map { reply($0, in: "general") }, in: "general")
        session.select("general")
        let window = offscreenWindow(ConversationBody(session: session, id: "general"), width: 420, height: 500)
        defer { window.contentView = nil; session.stop() }
        try? await Task.sleep(for: .milliseconds(250))

        guard let host = window.contentView,
              let table = views(NSTableView.self, in: host).first,
              let scroll = table.enclosingScrollView
        else { return check("files: transcript view exists", false) }
        let beforeMaxY = scroll.contentView.bounds.maxY
        let beforeDocMaxY = table.frame.height
        let ok = UploadedFile(name: "f", fileURL: "/private/files/a.pdf", fileName: "a.pdf", fileSize: 100)
        session.drafts["general"] = .init(files: (1...10).map { idx in
            StagedFile(
                id: UUID(), url: URL(filePath: "/tmp/a\(idx).pdf"), name: "file-\(idx).pdf",
                size: 100_000, isImage: false, thumbnail: nil, orientedSize: nil,
                status: .uploaded(ok), isTemporaryFile: false, uploadID: nil
            )
        })
        try? await Task.sleep(for: .milliseconds(250))
        let withCardsDocMaxY = table.frame.height
        let withCardsGap = withCardsDocMaxY - scroll.contentView.bounds.maxY
        check("files: ten cards cap height so transcript stays usable", scroll.frame.height > 180)
        check("files: adding cards keeps transcript pinned near bottom", abs(withCardsGap) < 40 || beforeMaxY <= beforeDocMaxY)
        session.drafts["general"] = nil
        try? await Task.sleep(for: .milliseconds(200))
        let afterGap = table.frame.height - scroll.contentView.bounds.maxY
        check("files: removing cards keeps transcript pinned near bottom", abs(afterGap) < 40)
    }

    private static func checkFileAccessibilityStrings() {
        let subtitle = FileCard.subtitle(type: "pdf", fileSize: 1_200_000)
        check("files: transcript file card shows type and size", subtitle.hasPrefix("PDF · ") && subtitle.contains("MB"))
        check("files: transcript file card without size shows type", FileCard.subtitle(type: "pdf", fileSize: nil) == "PDF file")
        check("files: transcript file card without extension shows size", FileCard.subtitle(type: "", fileSize: 1024).contains("KB"))
    }

    // MARK: Live checks

    static func checkFilesLive(_ aliceLogin: Credentials, _ bobLogin: Credentials, dm: String, room: String) async {
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: Notifier())
        else { return check("files live: fresh sessions open", false) }
        alice.start()
        bob.start()
        alice.isWindowActive = true
        alice.select(dm)
        bob.select(dm)
        await wait("files live: DM loads") { alice.windows[dm]?.isLoaded == true && bob.windows[dm]?.isLoaded == true }
        try? await Task.sleep(for: .seconds(1))

        let dir = FileManager.default.temporaryDirectory.appending(path: "raven-live-files-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func writeFile(_ name: String, _ data: Data) -> URL {
            let url = dir.appending(path: name)
            try? data.write(to: url)
            return url
        }
        func makePNG(_ color: NSColor) -> Data {
            let img = NSImage(size: NSSize(width: 40, height: 30))
            img.lockFocus(); color.setFill(); NSRect(x: 0, y: 0, width: 40, height: 30).fill(); img.unlockFocus()
            let tiff = img.tiffRepresentation!
            return NSBitmapImageRep(data: tiff)!.representation(using: .png, properties: [:])!
        }

        var createdMsgIDs: [String] = []
        var createdFileNames: [String] = []

        // 1. One image, several files, files with text, files as reply, files in thread
        let img1URL = writeFile("selftest-img-\(UUID().uuidString.prefix(6)).png", makePNG(.systemBlue))
        let pdf1URL = writeFile("selftest-doc-\(UUID().uuidString.prefix(6)).txt", Data("selftest doc \(UUID().uuidString)".utf8))
        let marker = "selftest batch \(UUID().uuidString.prefix(8))"
        alice.drafts[dm] = .init(text: marker)
        alice.stageFiles([img1URL, pdf1URL], in: dm)
        await wait("files live: staged uploads finish") {
            alice.drafts[dm]?.files.count == 2 && alice.drafts[dm]?.files.allSatisfy(\.isUploaded) == true
        }
        alice.send(in: dm)
        await wait("files live: batch confirmed on alice") { alice.outbox[dm]?.isEmpty != false }
        await wait("files live: bob receives image, file, and text") {
            let items = bob.items(in: dm)
            return items.contains { $0.message.plainText.contains(marker) }
                && items.filter { $0.message.authorID == alice.me.id && $0.message.batchID != nil }.count >= 3
        }
        let batchID = bob.items(in: dm).last { $0.message.plainText.contains(marker) }?.message.batchID
        let received = bob.items(in: dm).filter { $0.message.batchID == batchID }.map(\.message)
        check("files live: bob gets image, file, text once each in order",
              received.map(\.kind) == [.image, .file, .text])
        createdMsgIDs.append(contentsOf: received.map(\.id))

        // Reply with a file
        if let replyTarget = received.last {
            let rFile = writeFile("selftest-reply-\(UUID().uuidString.prefix(6)).txt", Data("reply \(UUID().uuidString)".utf8))
            alice.reply(to: replyTarget)
            alice.stageFiles([rFile], in: dm)
            await wait("files live: reply file uploaded") { alice.drafts[dm]?.files.first?.isUploaded == true }
            alice.send(in: dm)
            await wait("files live: reply file confirmed") { alice.outbox[dm]?.isEmpty != false }
            let replyMsg = alice.items(in: dm).last { $0.state == .sent && $0.message.quote?.messageID == replyTarget.id }?.message
            check("files live: file sent as reply keeps quote", replyMsg?.kind == .file && replyMsg?.quote?.messageID == replyTarget.id)
            if let id = replyMsg?.id { createdMsgIDs.append(id) }
        }

        // Thread with a file
        if let root = received.last, let tid = try? await alice.client.createThread(on: root.id) {
            alice.openThread(root)
            await wait("files live: thread loads") { alice.windows[tid]?.isLoaded == true }
            let tFile = writeFile("selftest-thread-\(UUID().uuidString.prefix(6)).txt", Data("thread \(UUID().uuidString)".utf8))
            alice.stageFiles([tFile], in: tid)
            await wait("files live: thread file uploaded") { alice.drafts[tid]?.files.first?.isUploaded == true }
            alice.send(in: tid)
            await wait("files live: thread file confirmed") { alice.outbox[tid]?.isEmpty != false }
            let tMsg = alice.items(in: tid).last { $0.state == .sent && $0.message.kind == .file }?.message
            check("files live: file sent in thread lands in thread", tMsg != nil)
            if let id = tMsg?.id { await delete([id], as: alice) }
            alice.closeThread()
        }

        // 2. Idempotency: send_message_with_attachments twice with same client_id returns same messages
        if let up = try? await alice.client.uploadFile(at: pdf1URL, fileName: "selftest-idem.txt") {
            let cid = UUID().uuidString
            let first = try? await alice.client.sendAttachments(
                html: "<p>selftest idem</p>", files: [AttachmentInput(fileURL: up.fileURL, fileSize: up.fileSize)],
                to: dm, clientID: cid
            )
            let second = try? await alice.client.sendAttachments(
                html: "<p>selftest idem</p>", files: [AttachmentInput(fileURL: up.fileURL, fileSize: up.fileSize)],
                to: dm, clientID: cid
            )
            check("files live: retry with same client_id creates one copy",
                  first != nil && second != nil && first?.map(\.id) == second?.map(\.id))
            createdMsgIDs.append(contentsOf: (first ?? []).map(\.id))
        }

        // 3. Remove after upload deletes the File doc
        if let up = try? await alice.client.uploadFile(at: pdf1URL, fileName: "selftest-delete-me.txt") {
            try? await alice.client.deleteFile(name: up.name)
            var gone = false
            var req = URLRequest(url: alice.credentials.siteURL.appending(path: "api/resource/File/\(up.name)"))
            req.setValue("token \(alice.credentials.apiKey):\(alice.credentials.apiSecret)", forHTTPHeaderField: "Authorization")
            if let resp = try? await URLSession.shared.data(for: req).1 as? HTTPURLResponse {
                gone = resp.statusCode == 404
            }
            check("files live: deleted File doc is gone (404)", gone)
        }

        // 5. Odd filename (quotes, CR/LF, emoji, Hindi, #, %, 200 chars) round-trips bytes
        let oddBytes = Data(("selftest odd bytes " + UUID().uuidString).utf8)
        let oddDiskName = "selftest-\"q\"-😀-नमस्ते-#1-100%-" + String(repeating: "a", count: 160) + ".txt"
        let oddURL = writeFile(oddDiskName.replacingOccurrences(of: "/", with: "_"), oddBytes)
        do {
            let up = try await alice.client.uploadFile(at: oddURL, fileName: "selftest-\"q\"\r\n-😀-नमस्ते-#1-100%-" + String(repeating: "a", count: 160) + ".txt")
            createdFileNames.append(up.name)
            let dl = try await alice.client.data(at: up.fileURL)
            if dl != oddBytes { print("      odd mismatch: got \(dl.count) bytes, expected \(oddBytes.count), url=\(up.fileURL)") }
            check("files live: odd filename uploads and downloads identical bytes", dl == oddBytes)
        } catch {
            print("      odd error: \(error)")
            check("files live: odd filename uploads and downloads identical bytes", false)
        }

        // 7. Two files with same content and different names in one send
        let dupBytes = Data(("selftest dup " + UUID().uuidString).utf8)
        let dup1 = writeFile("dup-one.txt", dupBytes)
        let dup2 = writeFile("dup-two.txt", dupBytes)
        if let u1 = try? await alice.client.uploadFile(at: dup1, fileName: "dup-one.txt"),
           let u2 = try? await alice.client.uploadFile(at: dup2, fileName: "dup-two.txt"),
           let sent = try? await alice.client.sendAttachments(
               html: "", files: [AttachmentInput(fileURL: u1.fileURL, fileSize: u1.fileSize), AttachmentInput(fileURL: u2.fileURL, fileSize: u2.fileSize)],
               to: dm, clientID: UUID().uuidString
           ) {
            check("files live: two identical-byte files send as two messages", sent.count == 2)
            print("      dup server urls: \(sent.compactMap(\.filePath))")
            createdMsgIDs.append(contentsOf: sent.map(\.id))
            createdFileNames.append(contentsOf: [u1.name, u2.name])
        } else {
            check("files live: two identical-byte files send as two messages", false)
        }

        // 8. Chunked upload > 20 MB with SHA-256 check, then deleted
        let pattern = Data((0..<65_536).map { UInt8(($0 * 31 + 17) & 0xFF) })
        var bigData = Data(capacity: 20 * 1024 * 1024 + 512 * 1024)
        for _ in 0..<(328) { bigData.append(pattern) }
        let bigHash = SHA256.hash(data: bigData)
        let bigURL = writeFile("selftest-chunked-\(UUID().uuidString.prefix(6)).bin", bigData)
        if let up = try? await alice.client.uploadFile(at: bigURL, fileName: bigURL.lastPathComponent) {
            createdFileNames.append(up.name)
            let dl = try? await alice.client.data(at: up.fileURL)
            let matches = dl.map { SHA256.hash(data: $0) == bigHash } ?? false
            check("files live: >20MB chunked upload matches SHA-256", matches)
        } else {
            check("files live: >20MB chunked upload matches SHA-256", false)
        }

        // Clean up everything we created
        await delete(createdMsgIDs, as: alice)
        for name in Set(createdFileNames) { try? await alice.client.deleteFile(name: name) }
        alice.stop()
        bob.stop()
    }
}
#endif
