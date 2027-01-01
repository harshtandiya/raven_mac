#if DEBUG
import AppKit
import os
@testable import RavenKit
import SwiftUI

/// Configurable URLProtocol for edit/delete state tests (supports holding requests, status codes, and lost answers).
nonisolated final class EditFakeSite: URLProtocol, @unchecked Sendable {
    typealias Reply = (status: Int, body: Data?, error: URLError?)

    private struct State: @unchecked Sendable {
        var handler: (@Sendable (URLRequest) -> Reply?)?
        var held: Set<String> = []
        var waiting: [(key: String, proto: EditFakeSite)] = []
        var calls: [String] = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func client(handler: @escaping @Sendable (URLRequest) -> Reply?) -> RavenClient {
        state.withLock { $0 = State(handler: handler) }
        return RavenClient(
            credentials: Credentials(siteURL: URL(string: "http://127.0.0.1:9")!, apiKey: "k", apiSecret: "secret-token"),
            session: SiteHTTP.makeSession(protocolClasses: [EditFakeSite.self]))
    }

    static func hold(_ method: String) { state.withLock { _ = $0.held.insert(method) } }
    static func calls() -> [String] { state.withLock { $0.calls } }

    static func release(_ method: String, _ reply: Reply) {
        let proto = state.withLock { state -> EditFakeSite? in
            guard let idx = state.waiting.firstIndex(where: { $0.key == method }) else { return nil }
            return state.waiting.remove(at: idx).proto
        }
        proto?.send(reply)
    }

    static func waitingCount(_ method: String) -> Int {
        state.withLock { $0.waiting.count { $0.key == method } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? ""
        let key = "\(method) \(path)"
        let (isHeld, reply) = Self.state.withLock { state in
            state.calls.append(key)
            if state.held.contains(method) || state.held.contains(key) {
                state.waiting.append((state.held.contains(key) ? key : method, self))
                return (true, nil as Reply?)
            }
            return (false, state.handler?(request))
        }
        if !isHeld {
            send(reply ?? (500, Data(#"{"message":null}"#.utf8), nil))
        }
    }

    private func send(_ reply: Reply) {
        if let error = reply.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: reply.status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let body = reply.body { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    static func messageJSON(id: String, channelID: String, owner: String, html: String, plain: String, isEdited: Bool) -> Data {
        let obj: [String: Any] = [
            "data": [
                "name": id,
                "channel_id": channelID,
                "owner": owner,
                "creation": "2026-12-31 10:00:00.000000",
                "message_type": "Text",
                "text": html,
                "content": plain,
                "is_edited": isEdited ? 1 : 0,
            ]
        ]
        return try! JSONSerialization.data(withJSONObject: obj)
    }
}

extension SelfTest {
    // MARK: Scene helpers

    static func editingScene(error: String? = nil, changedRemotely: Bool = false) -> AnyView {
        let session = syntheticSession()
        let msg = Message(
            id: "m-edit", channelID: "general", authorID: "u0",
            html: "<p>Draft release notes for Friday.</p>",
            plainText: "Draft release notes for Friday.",
            createdAt: "2026-12-31 10:01:00.000000"
        )
        var window = ChannelWindow()
        _ = window.beginLoad()
        window.finishLoad([msg], hasOlder: false)
        session.setForChecks(window: window, in: "general")
        session.beginEdit(msg)
        session.drafts["general"]?.text = "Draft release notes for Monday — updated after review."
        session.edits["general"]?.error = error
        session.edits["general"]?.changedRemotely = changedRemotely
        return AnyView(ComposerView(session: session, channelID: "general"))
    }

    static func editedRowScene() -> AnyView {
        let model = TranscriptModel()
        model.currentUserID = "u0"
        model.users = ["u0": User(id: "u0", fullName: "Alice Tester")]
        model.canModifyMessages = true
        let edited = Message(
            id: "m-edited", channelID: "general", authorID: "u0",
            html: "<p>The release is on Thursday.</p>",
            plainText: "The release is on Thursday.",
            createdAt: "2026-12-31 10:02:00.000000",
            isEdited: true
        )
        let editing = Message(
            id: "m-editing", channelID: "general", authorID: "u0",
            html: "<p>Currently editing this message right here.</p>",
            plainText: "Currently editing this message right here.",
            createdAt: "2026-12-31 10:03:00.000000"
        )
        model.editingMessageID = editing.id
        let r1 = TranscriptRow(id: "message m-edited", content: .message(TranscriptItem(message: edited, id: edited.id), date: .now, isFirst: true))
        let r2 = TranscriptRow(id: "message m-editing", content: .message(TranscriptItem(message: editing, id: editing.id), date: .now, isFirst: true))
        return AnyView(
            VStack(alignment: .leading, spacing: 8) {
                RowView(row: r1, model: model)
                RowView(row: r2, model: model)
            }
            .padding(.vertical, 12)
            .background(Theme.card)
        )
    }

    static func editToolbarScene(kind: String) -> AnyView {
        let model = TranscriptModel()
        model.currentUserID = "u0"
        model.canModifyMessages = true
        let msg: Message = switch kind {
        case "other":
            Message(id: "m1", channelID: "general", authorID: "u1", html: "<p>hi</p>", createdAt: "2026-12-31 10:00:00.000000")
        case "web":
            Message(id: "m2", channelID: "general", authorID: "u0", html: "<p><b>bold</b></p>", createdAt: "2026-12-31 10:00:00.000000")
        default:
            Message(id: "m3", channelID: "general", authorID: "u0", html: "<p>plain</p>", createdAt: "2026-12-31 10:00:00.000000")
        }
        return AnyView(
            HoverToolbar(message: msg, canCreateThread: true, canModify: true, model: model)
                .padding(16)
        )
    }

    private static func editPause(_ ms: Int) async {
        try? await Task.sleep(for: .milliseconds(ms))
    }

    // MARK: Offline state & UI checks

    static func checkEdit() async {
        checkDeleteAlertConfig()
        checkEditMenusAndPermissions()
        await checkDraftReplyAndChannelSwitch()
        await checkUnchangedAndEmptySave()
        await checkUpArrowShortcut()
        await checkEditUndoCleared()
        await checkEditFailuresAndLostAnswer()
        await checkEditLateAnswerAndRemoteEvents()
        await checkDeleteOptimisticAndRollback()
        await checkDeletedQuoteDoesNotHang()
        await checkEditHeightAndScrollPosition()
    }

    private static func checkDeleteAlertConfig() {
        let alert = Session.makeDeleteAlert()
        check("delete alert title", alert.messageText == "Delete message?")
        check("delete alert body", alert.informativeText == "It will be removed for everyone. This can't be undone.")
        check("delete alert has two buttons", alert.buttons.count == 2)
        let deleteButton = alert.buttons[0]
        let cancelButton = alert.buttons[1]
        check("delete button is destructive", deleteButton.title == "Delete" && deleteButton.hasDestructiveAction)
        check("return in delete alert does not delete", deleteButton.keyEquivalent != "\r")
        check("escape cancels delete alert", cancelButton.title == "Cancel" && cancelButton.keyEquivalent == "\u{1b}")
    }

    private static func checkEditMenusAndPermissions() {
        let model = TranscriptModel()
        model.currentUserID = "u0"
        model.canModifyMessages = true
        let view = TranscriptView(
            channelID: "general", items: [], users: ["u0": User(id: "u0", fullName: "Alice"), "u1": User(id: "u1", fullName: "Bob")],
            channelNames: [:], currentUserID: "u0", timeZone: .gmt, hasOlder: false, isLoadingOlder: false,
            firstUnreadID: nil, threads: [:], onlineIDs: [], canCreateThread: true,
            canModifyMessages: true, editingMessageID: nil, openThreadID: nil, reveal: nil,
            actions: TranscriptActions(
                loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in },
                reply: { _ in }, react: { _, _ in }, openThread: { _ in }, openChannel: { _ in },
                openInBrowser: { _ in }, loadData: { _ in Data() }, createThread: { _ in }, threadAppeared: { _ in }
            )
        )
        let controller = TranscriptController(model: model)
        controller.update(view)
        func titles(_ item: TranscriptItem) -> [String] {
            let row = TranscriptRow(id: "message \(item.id)", content: .message(item, date: .now, isFirst: true))
            return controller.menuForChecks(row)?.items.map(\.title) ?? []
        }

        let ownPlain = Message(id: "m1", channelID: "general", authorID: "u0", html: "<p>hi</p>", createdAt: "2026-12-31 10:00:00.000000")
        let ownBold = Message(id: "m2", channelID: "general", authorID: "u0", html: "<p><strong>bold</strong></p>", createdAt: "2026-12-31 10:00:00.000000")
        let ownPoll = Message(id: "m3", channelID: "general", authorID: "u0", kind: .poll, html: "<p>Q?</p>", createdAt: "2026-12-31 10:00:00.000000")
        let otherPlain = Message(id: "m4", channelID: "general", authorID: "u1", html: "<p>hi</p>", createdAt: "2026-12-31 10:00:00.000000")

        let plainMenu = titles(TranscriptItem(message: ownPlain, id: ownPlain.id))
        check("own plain message menu has Edit and Delete…", plainMenu.contains("Edit") && plainMenu.contains("Delete…"))

        let boldMenu = titles(TranscriptItem(message: ownBold, id: ownBold.id))
        check("own formatted message menu has Edit on the Web… and Delete…", boldMenu.contains("Edit on the Web…") && !boldMenu.contains("Edit") && boldMenu.contains("Delete…"))

        let pollMenu = titles(TranscriptItem(message: ownPoll, id: ownPoll.id))
        check("own poll menu has Delete… and no Edit", !pollMenu.contains("Edit") && !pollMenu.contains("Edit on the Web…") && pollMenu.contains("Delete…"))

        let sendingMenu = titles(TranscriptItem(message: ownPlain, state: .sending, id: ownPlain.id))
        check("sending message has no Edit or Delete", !sendingMenu.contains("Edit") && !sendingMenu.contains("Delete…"))

        let failedMenu = titles(TranscriptItem(message: ownPlain, state: .failed("offline"), id: ownPlain.id))
        check("failed message has Discard and no Edit", failedMenu.contains("Discard") && !failedMenu.contains("Edit") && !failedMenu.contains("Delete…"))

        let otherMenu = titles(TranscriptItem(message: otherPlain, id: otherPlain.id))
        check("other person message has neither Edit nor Delete", !otherMenu.contains("Edit") && !otherMenu.contains("Edit on the Web…") && !otherMenu.contains("Delete…"))

        // Left channel: no Edit or Delete even on my own message.
        var leftView = view
        leftView.canModifyMessages = false
        controller.update(leftView)
        let leftMenu = titles(TranscriptItem(message: ownPlain, id: ownPlain.id))
        check("own message in channel I left has neither Edit nor Delete", !leftMenu.contains("Edit") && !leftMenu.contains("Edit on the Web…") && !leftMenu.contains("Delete…"))
    }

    private static func checkDraftReplyAndChannelSwitch() async {
        let client = EditFakeSite.client { request in
            (200, EditFakeSite.messageJSON(id: "m1", channelID: "general", owner: "u0", html: "<p>edited</p>", plain: "edited", isEdited: true), nil)
        }
        let session = syntheticSession(client: client)
        let msg = Message(id: "m1", channelID: "general", authorID: "u0", html: "<p>original</p>", plainText: "original", createdAt: "2026-12-31 10:00:00.000000")
        let replyTarget = Message(id: "m0", channelID: "general", authorID: "u1", html: "<p>parent</p>", plainText: "parent", createdAt: "2026-12-31 09:59:00.000000")
        var window = ChannelWindow()
        _ = window.beginLoad()
        window.finishLoad([replyTarget, msg], hasOlder: false)
        session.setForChecks(window: window, in: "general")

        let mention = Mention(kind: .user, id: "u1", label: "Bob", range: NSRange(location: 4, length: 4))
        let originalDraft = Session.Draft(text: "hey @Bob draft", replyTo: replyTarget, mentions: [mention])
        session.drafts["general"] = originalDraft
        session.drafts["design"] = Session.Draft(text: "design note")

        session.beginEdit(msg)
        check("edit opens with message text and clears reply banner", session.edits["general"]?.messageID == "m1" && session.drafts["general"]?.text == "original" && session.drafts["general"]?.replyTo == nil)

        // Switch channels while editing.
        session.select("design", focus: false)
        check("edit stays kept when switching channels", session.edits["general"]?.messageID == "m1" && session.drafts["design"]?.text == "design note")
        session.select("general", focus: false)
        check("switching back keeps active edit", session.edits["general"]?.messageID == "m1" && session.drafts["general"]?.text == "original")

        // Cancel restores full draft (text, reply, mentions).
        session.cancelEdit(in: "general")
        check("cancel restores full draft with reply and mentions", session.edits["general"] == nil && session.drafts["general"] == originalDraft)

        // Save restores full draft too.
        session.beginEdit(msg)
        session.drafts["general"]?.text = "edited"
        session.saveEdit(in: "general")
        check("save updates message optimistically and restores full draft", session.drafts["general"] == originalDraft && session.windows["general"]?.items.last?.message.isEdited == true)
        await wait("save confirms") { session.windows["general"]?.items.last?.message.html == "<p>edited</p>" }
        session.stop()
    }

    private static func checkUnchangedAndEmptySave() async {
        let client = EditFakeSite.client { _ in (500, nil, nil) }
        let session = syntheticSession(client: client)
        let msg = Message(id: "m1", channelID: "general", authorID: "u0", html: "<p>same text</p>", plainText: "same text", createdAt: "2026-12-31 10:00:00.000000")
        var window = ChannelWindow()
        _ = window.beginLoad()
        window.finishLoad([msg], hasOlder: false)
        session.setForChecks(window: window, in: "general")
        session.drafts["general"] = Session.Draft(text: "keep me")

        session.beginEdit(msg)
        session.saveEdit(in: "general")
        check("unchanged save closes edit without network call", session.edits["general"] == nil && session.drafts["general"]?.text == "keep me" && EditFakeSite.calls().isEmpty)

        var deleteAsked: Message?
        session.confirmDelete = { deleteAsked = $0 }
        session.beginEdit(msg)
        session.drafts["general"]?.text = "   "
        session.saveEdit(in: "general")
        check("saving empty text asks to delete instead", deleteAsked?.id == "m1" && EditFakeSite.calls().isEmpty)
        session.stop()
    }

    private static func checkUpArrowShortcut() async {
        let session = syntheticSession()
        let m1 = Message(id: "m1", channelID: "general", authorID: "u0", html: "<p>editable</p>", plainText: "editable", createdAt: "2026-12-31 10:00:00.000000")
        let m2 = Message(id: "m2", channelID: "general", authorID: "u1", html: "<p>other</p>", plainText: "other", createdAt: "2026-12-31 10:01:00.000000")
        var window = ChannelWindow()
        _ = window.beginLoad()
        window.finishLoad([m1, m2], hasOlder: false)
        session.setForChecks(window: window, in: "general")

        // With text in composer, ↑ must not open edit.
        session.drafts["general"] = Session.Draft(text: "typing")
        check("up arrow ignored when composer has text", !session.editLastMessage(in: "general") && session.edits["general"] == nil)

        // Empty composer skips other user's message and opens my last editable message.
        session.drafts["general"] = nil
        check("up arrow opens my last editable message", session.editLastMessage(in: "general") && session.edits["general"]?.messageID == "m1")

        // Already editing -> ignored.
        check("up arrow ignored while already editing", !session.editLastMessage(in: "general"))
        session.cancelEdit(in: "general")

        // When my last message is a poll (not editable), ↑ does NOT fall back to m1.
        let poll = Message(id: "m3", channelID: "general", authorID: "u0", kind: .poll, html: "<p>Poll?</p>", createdAt: "2026-12-31 10:02:00.000000")
        window.apply(.messageCreated(poll))
        session.setForChecks(window: window, in: "general")
        check("up arrow does not fall back past non-editable last message", !session.editLastMessage(in: "general") && session.edits["general"] == nil)
        session.stop()
    }

    private static func checkEditUndoCleared() async {
        let box = TextBox(text: "same")
        let view = ChatTextView(
            text: Binding { box.text } set: { box.text = $0 },
            mentions: .constant([]),
            placeholder: "Message",
            editResetToken: 0,
            channelID: "general",
            onCommand: { _ in false }
        )
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 400, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let input = inputs(in: host).first else { return check("input created for undo check", false) }
        input.insertText(" extra", replacementRange: input.selectedRange())
        check("undo available after typing", input.undoManager?.canUndo == true)

        // Increment editResetToken with identical text: undo stack must still clear!
        host.rootView = ChatTextView(
            text: Binding { box.text } set: { box.text = $0 },
            mentions: .constant([]),
            placeholder: "Edit message",
            editResetToken: 1,
            channelID: "general",
            onCommand: { _ in false }
        )
        host.layoutSubtreeIfNeeded()
        check("undo cleared when edit reset token changes even on identical text", input.undoManager?.canUndo == false)
    }

    private final class TextBox {
        var text: String
        init(text: String) { self.text = text }
    }

    private static func checkEditFailuresAndLostAnswer() async {
        let original = Message(id: "m1", channelID: "general", authorID: "u0", html: "<p>old</p>", plainText: "old", createdAt: "2026-12-31 10:00:00.000000")

        // 1) 403
        do {
            let client = EditFakeSite.client { _ in (403, Data(#"{"exc_type":"PermissionError"}"#.utf8), nil) }
            let session = syntheticSession(client: client)
            var w = ChannelWindow(); _ = w.beginLoad(); w.finishLoad([original], hasOlder: false)
            session.setForChecks(window: w, in: "general")
            session.beginEdit(original)
            session.drafts["general"]?.text = "typed 403"
            session.saveEdit(in: "general")
            await wait("403 reopens edit") { session.edits["general"]?.error != nil }
            check("403 reverts text and reopens edit with typed text", session.windows["general"]?.items.last?.message.html == "<p>old</p>" && session.drafts["general"]?.text == "typed 403")
            session.stop()
        }

        // 2) 417 with server text
        do {
            let client = EditFakeSite.client { _ in
                (417, Data(#"{"_server_messages":"[\"{\\\"message\\\":\\\"Server says no\\\"}\"]"}"#.utf8), nil)
            }
            let session = syntheticSession(client: client)
            var w = ChannelWindow(); _ = w.beginLoad(); w.finishLoad([original], hasOlder: false)
            session.setForChecks(window: w, in: "general")
            session.beginEdit(original)
            session.drafts["general"]?.text = "typed 417"
            session.saveEdit(in: "general")
            await wait("417 reopens edit") { session.edits["general"]?.error?.contains("Server says no") == true }
            check("417 keeps typed text and shows server message", session.drafts["general"]?.text == "typed 417" && session.windows["general"]?.items.last?.message.html == "<p>old</p>")
            session.stop()
        }

        // 3) Offline
        do {
            let client = EditFakeSite.client { _ in (0, nil, URLError(.notConnectedToInternet)) }
            let session = syntheticSession(client: client)
            var w = ChannelWindow(); _ = w.beginLoad(); w.finishLoad([original], hasOlder: false)
            session.setForChecks(window: w, in: "general")
            session.beginEdit(original)
            session.drafts["general"]?.text = "typed offline"
            session.saveEdit(in: "general")
            await wait("offline reopens edit") { session.edits["general"]?.error != nil }
            check("offline reverts text and preserves typed edit", session.drafts["general"]?.text == "typed offline" && session.windows["general"]?.items.last?.message.html == "<p>old</p>")
            session.stop()
        }

        // 4) Lost answer after server actually applied the edit
        do {
            let client = EditFakeSite.client { request in
                if request.httpMethod == "PUT" { return (0, nil, URLError(.networkConnectionLost)) }
                return (200, EditFakeSite.messageJSON(id: "m1", channelID: "general", owner: "u0", html: "<p>landed</p>", plain: "landed", isEdited: true), nil)
            }
            let session = syntheticSession(client: client)
            var w = ChannelWindow(); _ = w.beginLoad(); w.finishLoad([original], hasOlder: false)
            session.setForChecks(window: w, in: "general")
            session.beginEdit(original)
            session.drafts["general"]?.text = "landed"
            session.saveEdit(in: "general")
            await editPause(200)
            check("lost answer confirms landed edit without reopening", session.edits["general"] == nil && session.windows["general"]?.items.last?.message.html == "<p>landed</p>" && session.windows["general"]?.items.last?.message.isEdited == true)
            session.stop()
        }
    }

    private static func checkEditLateAnswerAndRemoteEvents() async {
        let client = EditFakeSite.client { _ in (500, nil, nil) }
        EditFakeSite.hold("PUT")
        let session = syntheticSession(client: client)
        let original = Message(id: "m1", channelID: "general", authorID: "u0", html: "<p>one</p>", plainText: "one", createdAt: "2026-12-31 10:00:00.000000")
        var w = ChannelWindow(); _ = w.beginLoad(); w.finishLoad([original], hasOlder: false)
        session.setForChecks(window: w, in: "general")

        // Late PUT answer must not overwrite newer live edit.
        session.beginEdit(original)
        session.drafts["general"]?.text = "stale"
        session.saveEdit(in: "general")
        await wait("PUT is held") { EditFakeSite.waitingCount("PUT") == 1 }
        session.handle(.messageEdited(MessageEdit(channelID: "general", messageID: "m1", html: "<p>newer</p>", plainText: "newer", isEdited: true, isThread: false, reactions: [])))
        EditFakeSite.release("PUT", (200, EditFakeSite.messageJSON(id: "m1", channelID: "general", owner: "u0", html: "<p>stale</p>", plain: "stale", isEdited: true), nil))
        await editPause(150)
        check("late edit answer does not overwrite newer live edit", session.windows["general"]?.items.last?.message.html == "<p>newer</p>")

        // Remote edit while editing keeps typed text and flags changedRemotely.
        let m2 = session.windows["general"]!.items.last!.message
        session.beginEdit(m2)
        session.drafts["general"]?.text = "my unsaved draft"
        session.handle(.messageEdited(MessageEdit(channelID: "general", messageID: "m1", html: "<p>elsewhere</p>", plainText: "elsewhere", isEdited: true, isThread: false, reactions: [])))
        check("remote edit while editing flags conflict and keeps text", session.edits["general"]?.changedRemotely == true && session.drafts["general"]?.text == "my unsaved draft")

        // Remote delete while editing leaves edit and keeps text in composer.
        session.handle(.messageDeleted(channelID: "general", messageID: "m1"))
        check("remote delete while editing leaves edit and keeps text", session.edits["general"] == nil && session.drafts["general"]?.text == "my unsaved draft")

        // Remote delete of open thread root closes thread panel.
        let root = Message(id: "t1", channelID: "general", authorID: "u1", html: "<p>root</p>", plainText: "root", createdAt: "2026-12-31 10:05:00.000000", isThread: true)
        session.applyToWindow(.messageCreated(root), in: "general")
        session.openThread(root)
        check("thread is open before delete", session.thread?.id == "t1")
        session.handle(.messageDeleted(channelID: "general", messageID: "t1"))
        check("deleting thread root closes thread panel", session.thread == nil)
        session.stop()
    }

    private static func checkDeleteOptimisticAndRollback() async {
        let client = EditFakeSite.client { _ in (403, Data(#"{"exc_type":"PermissionError"}"#.utf8), nil) }
        EditFakeSite.hold("POST")
        let session = syntheticSession(client: client)
        let msg = Message(id: "m1", channelID: "general", authorID: "u0", html: "<p>bye</p>", plainText: "bye", createdAt: "2026-12-31 10:00:00.000000")
        var w = ChannelWindow(); _ = w.beginLoad(); w.finishLoad([msg], hasOlder: false)
        session.setForChecks(window: w, in: "general")

        session.deleteMessage(msg)
        check("delete removes row immediately", session.windows["general"]?.items.isEmpty == true)
        await wait("POST is held") { EditFakeSite.waitingCount("POST") == 1 }
        EditFakeSite.release("POST", (403, Data(#"{"exc_type":"PermissionError"}"#.utf8), nil))
        await wait("delete failure restores row") { session.windows["general"]?.items.first?.message.id == "m1" }
        check("failed delete restores row and shows notice", session.notice?.contains("Couldn't delete") == true)
        session.stop()
    }

    private static func checkDeletedQuoteDoesNotHang() async {
        let client = EditFakeSite.client { _ in
            (200, Data(#"{"message":{"messages":[],"has_old_messages":false}}"#.utf8), nil)
        }
        let session = syntheticSession(client: client)
        let quote = Message.Quote(messageID: "gone", authorID: "u1", preview: "Original text stays readable")
        let reply = Message(id: "r1", channelID: "general", authorID: "u0", html: "<p>reply</p>", plainText: "reply", createdAt: "2026-12-31 10:01:00.000000", quote: quote)
        var w = ChannelWindow(); _ = w.beginLoad(); w.finishLoad([reply], hasOlder: false)
        session.setForChecks(window: w, in: "general")
        session.select("general", focus: false)

        session.openQuote(quote, in: "general")
        await wait("missing quote finishes with notice") { session.notice != nil }
        check("clicking quote of deleted message does not hang", session.notice?.contains("deleted") == true && session.windows["general"]?.items.first?.message.quote?.preview == "Original text stays readable")
        session.stop()
    }

    private static func checkEditHeightAndScrollPosition() async {
        let model = TranscriptModel()
        model.currentUserID = "u0"
        model.users = ["u0": User(id: "u0", fullName: "Alice")]
        let base = (1...40).map { message($0, by: $0 == 10 ? "u0" : "u1", "Short line \($0)") }
        let items = base.map { TranscriptItem(message: $0, id: $0.id) }
        func makeView(_ items: [TranscriptItem]) -> TranscriptView {
            TranscriptView(
                channelID: "general", items: items, users: model.users, channelNames: [:],
                currentUserID: "u0", timeZone: .gmt, hasOlder: false, isLoadingOlder: false,
                firstUnreadID: nil, threads: [:], onlineIDs: [], canCreateThread: false,
                canModifyMessages: true, editingMessageID: nil, openThreadID: nil, reveal: nil,
                actions: TranscriptActions(
                    loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in },
                    reply: { _ in }, react: { _, _ in }, openThread: { _ in }, openChannel: { _ in },
                    openInBrowser: { _ in }, loadData: { _ in Data() }, createThread: { _ in }, threadAppeared: { _ in }
                )
            )
        }
        let controller = TranscriptController(model: model)
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 520, height: 360), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = controller.scrollView
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 520, height: 360)
        controller.scrollView.layoutSubtreeIfNeeded()
        controller.update(makeView(items))
        await editPause(150)

        guard let rowIndex = controller.rows.firstIndex(where: { $0.item?.message.id == "m10" }),
              let anchorRow = controller.rows.firstIndex(where: { $0.item?.message.id == "m15" })
        else { return check("rows found for height check", false) }
        let shortHeight = controller.table.rect(ofRow: rowIndex).height
        // Scroll so m15 is near the top (well above the bottom so position is .rows, not .bottom).
        let targetY = controller.table.rect(ofRow: anchorRow).minY - 40
        controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        controller.scrollView.reflectScrolledClipView(controller.scrollView.contentView)
        await editPause(100)
        let visibleBefore = controller.table.rect(ofRow: anchorRow).minY - controller.scrollView.contentView.bounds.minY

        var grown = items
        let thirtyLines = (1...30).map { "Line \($0) of the edited message" }.joined(separator: "\n")
        grown[9].message.html = MessageHTML.escape(thirtyLines)
        grown[9].message.plainText = thirtyLines
        grown[9].message.isEdited = true
        controller.update(makeView(grown))
        await editPause(150)
        let tallHeight = controller.table.rect(ofRow: rowIndex).height
        let visibleAfterGrow = controller.table.rect(ofRow: anchorRow).minY - controller.scrollView.contentView.bounds.minY
        check("row grows accurately from 1 line to 30 lines", tallHeight > shortHeight + 300)
        check("reader place kept after edit grows row", abs(visibleAfterGrow - visibleBefore) < 2)

        // Back to 1 line.
        controller.update(makeView(items))
        await editPause(150)
        let restoredHeight = controller.table.rect(ofRow: rowIndex).height
        let visibleAfterShrink = controller.table.rect(ofRow: anchorRow).minY - controller.scrollView.contentView.bounds.minY
        check("row shrinks back to original height", abs(restoredHeight - shortHeight) < 2)
        check("reader place kept after edit shrinks row", abs(visibleAfterShrink - visibleBefore) < 2)
    }

    // MARK: Live check (two real sessions: Alice & Bob)

    static func checkEditLive(_ aliceCreds: Credentials, _ bobCreds: Credentials) async {
        guard let alice = try? await Session.open(aliceCreds, notifier: Notifier()),
              let bob = try? await Session.open(bobCreds, notifier: Notifier()),
              let room = alice.channels.values.first(where: { $0.name == "random" && !$0.isDirectMessage && $0.isMember && bob.channels[$0.id]?.isMember == true })?.id
        else { return check("alice and bob open for live edit", false) }

        var createdAlice: [String] = []
        var createdBob: [String] = []
        defer {
            alice.stop()
            bob.stop()
        }
        alice.start()
        bob.start()
        alice.select(room, focus: false)
        bob.select(room, focus: false)
        await alice.waitForLoad(room)
        await bob.waitForLoad(room)
        // Give Socket.IO room subscriptions a moment to settle.
        try? await Task.sleep(for: .seconds(2))

        // 1) Alice sends, Bob sees live; Alice edits, Bob sees new text + (edited) live.
        if let sent = try? await alice.client.send(html: "<p>selftest edit initial</p>", to: room) {
            createdAlice.append(sent.id)
            await wait("alice receives initial message") { alice.windows[room]?.items.contains { $0.message.id == sent.id } == true }
            await wait("bob receives initial message") { bob.windows[room]?.items.contains { $0.message.id == sent.id } == true }
            alice.beginEdit(sent)
            alice.drafts[room]?.text = "selftest edit updated"
            alice.saveEdit(in: room)
            await wait("bob sees edited message live") {
                bob.windows[room]?.items.first { $0.message.id == sent.id }.map { $0.message.plainText == "selftest edit updated" && $0.message.isEdited } == true
            }
            check("bob sees edit and (edited) live without reload", bob.windows[room]?.items.first { $0.message.id == sent.id }?.message.isEdited == true)

            // 2) Bob quotes it, Alice deletes it; Bob sees it vanish live and quote stays readable.
            if let reply = try? await bob.client.send(html: "<p>selftest quote reply</p>", to: room, replyingTo: sent.id) {
                createdBob.append(reply.id)
                await wait("bob receives reply with quote") { bob.windows[room]?.items.contains { $0.message.id == reply.id } == true }
                alice.deleteMessage(sent)
                createdAlice.removeAll { $0 == sent.id }
                await wait("bob sees deleted message vanish live") { bob.windows[room]?.items.contains { $0.message.id == sent.id } == false }
                check("quote preview stays readable after quoted message deleted", bob.windows[room]?.items.first { $0.message.id == reply.id }?.message.quote?.preview.isEmpty == false)
                await delete([reply.id], as: bob)
                createdBob.removeAll { $0 == reply.id }
            } else {
                check("bob sent quote reply", false)
            }
        } else {
            check("alice sent initial message", false)
        }

        // 3) Unread count drops when Alice deletes an unread message for Bob.
        bob.closeConversation()
        bob.isWindowActive = false
        let unreadBefore = (try? await bob.client.unreadCounts()[room]) ?? 0
        if let msg = try? await alice.client.send(html: "<p>selftest unread delete</p>", to: room) {
            createdAlice.append(msg.id)
            var afterSend = (try? await bob.client.unreadCounts()[room]) ?? 0
            let deadline = ContinuousClock.now + .seconds(10)
            while afterSend < unreadBefore + 1, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(200))
                afterSend = (try? await bob.client.unreadCounts()[room]) ?? 0
            }
            check("bob unread increments", afterSend >= unreadBefore + 1)
            try? await alice.client.deleteMessages([msg.id])
            createdAlice.removeAll { $0 == msg.id }
            let afterDelete = (try? await bob.client.unreadCounts()[room]) ?? 0
            check("bob unread count returns right after alice deletes", afterDelete == unreadBefore && afterDelete < afterSend)
        } else {
            check("alice sent unread delete message", false)
        }

        // 4) Cleanup any leftovers.
        if !createdAlice.isEmpty { await delete(createdAlice, as: alice) }
        if !createdBob.isEmpty { await delete(createdBob, as: bob) }
    }
}
#endif
