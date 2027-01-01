#if DEBUG
import AppKit
import RavenKit
import SwiftUI

extension SelfTest {
    // MARK: Scene builders

    static func mentionPopupView(
        kind: Mention.Kind = .user,
        query: String = "",
        selectedIndex: Int = 0,
        users customUsers: [User]? = nil,
        channels customChannels: [Channel]? = nil,
        onlineIDs: Set<String> = ["u1", "u3"]
    ) -> AnyView {
        let session = syntheticSession()
        let userList = customUsers ?? Array(session.users.values)
        let channelList = customChannels ?? Array(session.channels.values)
        let index = MentionIndex(users: userList, currentUserID: session.me.id, channels: channelList)
        let candidates: [MentionCandidate]
        switch kind {
        case .user:
            let matches = index.searchUsers(query, limit: 20)
            let foldedNames = matches.map { $0.fullName.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
            let counts = Dictionary(foldedNames.map { ($0, 1) }, uniquingKeysWith: +)
            candidates = zip(matches, foldedNames).map { .user($0, showID: (counts[$1] ?? 0) > 1) }
        case .channel:
            candidates = index.searchChannels(query, limit: 20).map { .channel($0, workspaceName: session.workspaceDisplayName(for: $0.workspace)) }
        }
        let state = MentionPopupState(
            kind: kind, triggerRange: NSRange(location: 0, length: 1 + query.utf16.count),
            query: query, items: candidates, selectedIndex: selectedIndex
        )
        return AnyView(
            MentionPopupView(state: state, onlineIDs: onlineIDs, loadData: { _ in SelfTest.logo() })
                .padding(16)
        )
    }

    static func mentionComposerScene(warning: Bool = false) -> AnyView {
        let session = syntheticSession()
        let text = "Hey @Bob Builder and @Alice Tester check #design please"
        let bobRange = (text as NSString).range(of: "@Bob Builder")
        let aliceRange = (text as NSString).range(of: "@Alice Tester")
        let designRange = (text as NSString).range(of: "#design")
        session.drafts["general"] = Session.Draft(text: text, mentions: [
            Mention(kind: .user, id: "u1", label: "Bob Builder", range: bobRange),
            Mention(kind: .user, id: "u0", label: "Alice Tester", range: aliceRange),
            Mention(kind: .channel, id: "design", label: "design", range: designRange),
        ])
        if warning {
            session.memberIDs["general"] = ["u0"]
        } else {
            session.memberIDs["general"] = ["u0", "u1", "u2"]
        }
        return AnyView(ComposerView(session: session, channelID: "general"))
    }

    // MARK: App self-tests

    static func checkMentions() async {
        await checkMentionPickerKeysAndClick()
        await checkMentionEditingUndoAndBackspace()
        await checkMentionMarkedText()
        await checkMentionWarningAndSendRetry()
        await checkMentionThousandUserTiming()
        await checkMentionOrdinaryTypingUndo()
        await checkMentionPopupReusesHostingAndScrolls()
        await checkMentionQueryResetsSelectionAndIgnoresRestingHover()
        await checkMentionPanelShadow()
        await checkMentionNoTemporaryFont()
        await checkMentionUndoClearedAfterReplace()
    }

    private static func makeTestComposer(
        users: [User]? = nil,
        channels: [Channel]? = nil,
        currentUserID: String = "u0"
    ) -> (NSWindow, InputTextView, MentionPopupPresenter, ChatTextView.Coordinator, Box) {
        let box = Box()
        let baseSession = syntheticSession()
        let userList = users ?? [
            User(id: "u0", fullName: "Alice Tester"),
            User(id: "u1", fullName: "Bob Builder"),
            User(id: "u2", fullName: "Bob Builder"),
            User(id: "u3", fullName: "प्रिया शर्मा"),
            User(id: "u4", fullName: "Carol Danvers"),
        ]
        let channelList = channels ?? Array(baseSession.channels.values)
        let index = MentionIndex(users: userList, currentUserID: currentUserID, channels: channelList)
        let popup = MentionPopupPresenter()
        // Never order a real panel onto any screen in checks.
        popup.present = { state, _ in box.lastPopup = state }

        let view = ChatTextView(
            text: Binding { box.text } set: { box.text = $0 },
            mentions: Binding { box.mentions } set: { box.mentions = $0 },
            placeholder: "Message",
            channelID: "general",
            currentUserID: currentUserID,
            mentionIndex: index,
            workspaceName: { $0 },
            popup: popup,
            onCommand: { selector in
                if selector == #selector(NSResponder.insertNewline(_:)) || selector == #selector(NSResponder.cancelOperation(_:)) {
                    box.commands.append(selector)
                    return true
                }
                return false
            }
        )
        let window = offscreenWindow(view, width: 400, height: 120)
        window.makeFirstResponder(inputs(in: window.contentView!).first)
        let input = inputs(in: window.contentView!).first!
        let coordinator = input.delegate as! ChatTextView.Coordinator
        return (window, input, popup, coordinator, box)
    }

    private final class Box {
        var text = ""
        var mentions: [Mention] = []
        var commands: [Selector] = []
        var lastPopup: MentionPopupState?
    }

    private static func pressKey(_ input: NSTextView, selector: Selector, shift: Bool = false) {
        let flags: NSEvent.ModifierFlags = shift ? [.shift] : []
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: input.window?.windowNumber ?? 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 0
        )!
        NSApp.postEvent(event, atStart: true)
        _ = NSApp.nextEvent(matching: .keyDown, until: nil, inMode: .default, dequeue: true)
        input.doCommand(by: selector)
    }

    private static func checkMentionPickerKeysAndClick() async {
        let (window, input, popup, coordinator, box) = makeTestComposer()
        defer { window.contentView = nil }

        // Typing @ opens list; arrows move; Return picks.
        input.insertText("@b", replacementRange: NSRange(location: NSNotFound, length: 0))
        check("mentions: @b opens narrowed people list", popup.isOpen && popup.state?.items.count == 2)
        check("mentions: duplicate names expose distinct IDs",
              popup.state?.items.compactMap { if case .user(_, let showID) = $0 { showID } else { nil } } == [true, true])
        check("mentions: VoiceOver announces selected name and mention list",
              popup.lastAnnouncement?.contains("Bob Builder") == true && popup.lastAnnouncement?.contains("mention list") == true)

        pressKey(input, selector: #selector(NSResponder.moveDown(_:)))
        check("mentions: Down moves selection to second duplicate", popup.state?.selectedIndex == 1 && popup.state?.selectedCandidate?.entityID == "u2")
        check("mentions: VoiceOver updates on arrow move", popup.lastAnnouncement?.contains("u2") == true)

        pressKey(input, selector: #selector(NSResponder.insertNewline(_:)))
        check("mentions: Return picks right duplicate id with trailing space",
              !popup.isOpen && box.text == "@Bob Builder " && box.mentions.count == 1 && box.mentions[0].id == "u2" && box.commands.isEmpty)

        // Tab picks.
        input.insertText("#des", replacementRange: NSRange(location: NSNotFound, length: 0))
        check("mentions: #des opens channel list", popup.isOpen && popup.state?.kind == .channel && popup.state?.items.first?.label == "design")
        pressKey(input, selector: #selector(NSResponder.insertTab(_:)))
        check("mentions: Tab picks channel mention",
              !popup.isOpen && box.mentions.count == 2 && box.mentions[1].kind == .channel && box.mentions[1].id == "design")

        // Click picks.
        input.insertText("@car", replacementRange: NSRange(location: NSNotFound, length: 0))
        check("mentions: @car opens Carol", popup.isOpen && popup.state?.items.first?.entityID == "u4")
        popup.pick(index: 0)
        check("mentions: click picks Carol", !popup.isOpen && box.mentions.count == 3 && box.mentions[2].id == "u4")

        // Esc closes only the list, never propagates to ComposerView.
        let beforeCommands = box.commands.count
        input.insertText("@bo", replacementRange: NSRange(location: NSNotFound, length: 0))
        check("mentions: @bo reopens list", popup.isOpen)
        pressKey(input, selector: #selector(NSResponder.cancelOperation(_:)))
        check("mentions: Esc closes only the list", !popup.isOpen && box.commands.count == beforeCommands)
        // Next Esc DOES propagate because list is closed.
        pressKey(input, selector: #selector(NSResponder.cancelOperation(_:)))
        check("mentions: Esc propagates once list is closed", box.commands.count == beforeCommands + 1)

        // No match: Return sends directly.
        input.insertText("xyz", replacementRange: NSRange(location: NSNotFound, length: 0))
        check("mentions: @boxyz shows no-match list", popup.isOpen && popup.state?.items.isEmpty == true)
        let sendsBefore = box.commands.count
        pressKey(input, selector: #selector(NSResponder.insertNewline(_:)))
        check("mentions: Return with no match sends", !popup.isOpen && box.commands.count == sendsBefore + 1)

        // Email does not open the list.
        input.string = ""
        coordinator.mentions = []
        box.text = ""
        box.mentions = []
        input.insertText("a@b.com", replacementRange: NSRange(location: NSNotFound, length: 0))
        check("mentions: email never opens list", !popup.isOpen)

        // Losing focus closes list.
        input.insertText(" @bo", replacementRange: NSRange(location: NSNotFound, length: 0))
        check("mentions: list open before blur", popup.isOpen)
        window.makeFirstResponder(nil)
        check("mentions: losing focus closes list", !popup.isOpen)
    }

    private static func checkMentionEditingUndoAndBackspace() async {
        let (window, input, popup, _, box) = makeTestComposer()
        defer { window.contentView = nil }

        input.insertText("@bo", replacementRange: NSRange(location: NSNotFound, length: 0))
        pressKey(input, selector: #selector(NSResponder.insertNewline(_:)))
        check("mentions: picked with styling attribute",
              box.mentions.count == 1 && (input.mentionPills.first?.range == box.mentions[0].range))

        // Delete trailing space, then one Backspace removes the whole mention.
        pressKey(input, selector: #selector(NSResponder.deleteBackward(_:)))
        check("mentions: deleting trailing space keeps mention", box.text == "@Bob Builder" && box.mentions.count == 1)
        pressKey(input, selector: #selector(NSResponder.deleteBackward(_:)))
        check("mentions: one Backspace behind mention removes whole mention", box.text.isEmpty && box.mentions.isEmpty)

        // Undo restores the whole mention; redo removes it again.
        input.undoManager?.undo()
        check("mentions: undo restores mention text and metadata", box.text == "@Bob Builder" && box.mentions.count == 1 && box.mentions[0].id == "u1")
        input.undoManager?.redo()
        check("mentions: redo removes mention again", box.text.isEmpty && box.mentions.isEmpty)
        input.undoManager?.undo()

        // Edit inside turns mention back into plain text.
        input.setSelectedRange(NSRange(location: 4, length: 0))
        input.insertText("x", replacementRange: NSRange(location: 4, length: 0))
        check("mentions: editing inside drops mention to plain text", box.mentions.isEmpty && box.text == "@Bobx Builder")
        input.undoManager?.undo()
        check("mentions: undo of interior edit restores mention", box.mentions.count == 1 && box.mentions[0].id == "u1")

        // Edit before shifts mention right; emoji shifts by 2 UTF-16 units.
        input.setSelectedRange(NSRange(location: 0, length: 0))
        input.insertText("😀 ", replacementRange: NSRange(location: 0, length: 0))
        check("mentions: emoji before mention shifts UTF-16 range",
              box.mentions.count == 1 && box.mentions[0].range == NSRange(location: 3, length: 12)
              && (box.text as NSString).substring(with: box.mentions[0].range) == "@Bob Builder")

        // Mention of me uses Theme.mentionInk.
        input.setSelectedRange(NSRange(location: (box.text as NSString).length, length: 0))
        input.insertText(" @al", replacementRange: NSRange(location: NSNotFound, length: 0))
        if popup.isOpen { popup.pick(index: 0) }
        let myMention = box.mentions.last
        let fg = myMention.flatMap { input.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: $0.range.location, effectiveRange: nil) as? NSColor }
        check("mentions: my own mention gets mention color", myMention?.id == "u0" && fg != nil && fg != .labelColor)
    }

    private static func checkMentionMarkedText() async {
        let (window, input, popup, _, box) = makeTestComposer()
        defer { window.contentView = nil }

        input.insertText("@b", replacementRange: NSRange(location: NSNotFound, length: 0))
        check("mentions: list open before marked text", popup.isOpen)

        input.setMarkedText("क", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        check("mentions: marked text hides popup", input.hasMarkedText() && !popup.isOpen)

        let commandsBefore = box.commands.count
        pressKey(input, selector: #selector(NSResponder.moveDown(_:)))
        pressKey(input, selector: #selector(NSResponder.insertNewline(_:)))
        check("mentions: Return and arrows reach input method while composing", box.commands.count == commandsBefore && box.mentions.isEmpty)
    }

    private static func checkMentionWarningAndSendRetry() async {
        let session = syntheticSession(client: FakeSite.client())
        FakeSite.hold("get_channel_members")
        session.seed([reply(1, in: "general")], in: "general")
        session.drafts["general"] = Session.Draft(
            text: "hi @Bob Builder",
            mentions: [Mention(kind: .user, id: "u1", label: "Bob Builder", range: NSRange(location: 3, length: 12))]
        )
        // Before members load, banner stays silent.
        check("mentions: no non-member warning while unknown", session.nonMemberWarning(in: "general") == nil)
        session.ensureMembersLoadedForMentions(in: "general")
        await wait("mentions: member lookup fires once mention is in draft") { FakeSite.count("get_channel_members") == 1 }
        check("mentions: still silent while request is in flight", session.nonMemberWarning(in: "general") == nil)

        // Release answer without u1 -> non-member banner appears.
        FakeSite.release("get_channel_members", #"{"u0": {}}"#)
        await wait("mentions: non-member line appears for non-member") {
            session.nonMemberWarning(in: "general") == "Bob Builder isn't in this channel."
        }

        // Sending is NOT blocked by the non-member warning.
        check("mentions: non-member warning does not block sending", session.canSend(in: "general"))

        // Fail send (500), then retry: composed HTML keeps mention span!
        FakeSite.answer("send_message", nil)
        session.send(in: "general")
        await wait("mentions: send fails cleanly") {
            if case .failed = session.outbox["general"]?.first?.item.state { true } else { false }
        }
        guard let failedItem = session.outbox["general"]?.first else { return check("mentions: failed item in outbox", false) }
        check("mentions: failed message keeps mention HTML",
              failedItem.item.message.html.contains(#"data-type="userMention""#) && failedItem.item.message.html.contains(#"data-id="u1""#))

        // Channel switch keeps draft with mentions.
        session.drafts["design"] = Session.Draft(
            text: "@Carol Danvers",
            mentions: [Mention(kind: .user, id: "u2", label: "Carol Danvers", range: NSRange(location: 0, length: 14))]
        )
        session.select("general")
        session.select("design")
        check("mentions: switching channel and back keeps mentions",
              session.drafts["design"]?.mentions.count == 1 && session.drafts["design"]?.mentions[0].id == "u2")

        // Retry succeeds.
        FakeSite.answer("send_message", #"{"name": "srv-1", "owner": "u0", "text": "\#(failedItem.item.message.html.replacing("\"", with: "\\\""))", "content": "hi @Bob Builder", "creation": "2027-01-01 00:00:00", "message_type": "Text"}"#)
        FakeSite.answer("get_messages", #"{"messages": [], "has_old_messages": false, "has_new_messages": false}"#)
        session.retry(failedItem.item)
        await wait("mentions: retry sends composed mention message") { session.outbox["general"]?.isEmpty != false }

        // Member is NOT warned; DM never warns.
        session.memberIDs["general"] = ["u0", "u1"]
        session.drafts["general"] = Session.Draft(
            text: "hi @Bob Builder",
            mentions: [Mention(kind: .user, id: "u1", label: "Bob Builder", range: NSRange(location: 3, length: 12))]
        )
        check("mentions: no warning for member", session.nonMemberWarning(in: "general") == nil)
        session.drafts["dm1"] = Session.Draft(
            text: "hi @Carol Danvers",
            mentions: [Mention(kind: .user, id: "u2", label: "Carol Danvers", range: NSRange(location: 3, length: 14))]
        )
        check("mentions: no warning in DM", session.nonMemberWarning(in: "dm1") == nil)

        // Thread compares against parent channel's members.
        let root = reply(1, in: "general")
        session.seed([root], in: "general")
        session.memberIDs["general"] = ["u0"]
        session.showThread(Session.OpenThread(id: "t-mention", root: root, parentID: "general"))
        session.drafts["t-mention"] = Session.Draft(
            text: "hi @Bob Builder",
            mentions: [Mention(kind: .user, id: "u1", label: "Bob Builder", range: NSRange(location: 3, length: 12))]
        )
        check("mentions: thread compares with parent channel members",
              session.nonMemberWarning(in: "t-mention") == "Bob Builder isn't in this channel and won't be added to this thread.")

        session.stop()
    }

    private static func checkMentionThousandUserTiming() async {
        let firstNames = ["Alice", "Bob", "Carol", "Dave", "Erin", "Frank", "Grace", "Priya", "Zoë", "محمد"]
        let lastNames = ["Builder", "Tester", "Danvers", "Smith", "शर्मा", "Quinn", "Patel", "Chen", "López", "Kim"]
        let users = (0..<1_000).map { i in
            User(id: "u\(i)@example.com", fullName: "\(firstNames[i % firstNames.count]) \(lastNames[(i / 10) % lastNames.count]) \(i)")
        }
        let index = MentionIndex(users: users, currentUserID: "u0@example.com", channels: [])
        _ = index.searchUsers("pr")
        let clock = ContinuousClock()
        var worstMs = 0.0
        for query in ["a", "bo", "pri", "zoe", "sm", "bob b", "sh", "99", "lopez", "car"] {
            let elapsed = clock.measure { _ = index.searchUsers(query) }
            let ms = Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000
            if ms > worstMs { worstMs = ms }
        }
        print(String(format: "      mentions: 1,000 people worst filter %.3f ms", worstMs))
        check(String(format: "mentions: 1,000 people filter under 50 ms debug (%.3f ms)", worstMs), worstMs < 50.0)
    }

    // MARK: Review regression checks

    private static func spinRunLoop() async {
        try? await Task.sleep(for: .milliseconds(5))
    }

    private static func countUndos(on view: NSTextView, until predicate: () -> Bool) -> Int {
        var count = 0
        while !predicate(), view.undoManager?.canUndo == true, count < 50 {
            view.undoManager?.undo()
            count += 1
        }
        return count
    }

    private static func checkMentionOrdinaryTypingUndo() async {
        let plain = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        plain.isRichText = false
        plain.allowsUndo = true
        plain.undoManager?.groupsByEvent = true
        let plainWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        plainWindow.isReleasedWhenClosed = false
        plainWindow.contentView = plain
        plainWindow.makeFirstResponder(plain)

        let (window, input, _, _, box) = makeTestComposer()
        input.undoManager?.groupsByEvent = true
        defer {
            plainWindow.contentView = nil
            window.contentView = nil
        }

        // Plain typing with NO mentions must undo in the same number of ⌘Z steps as a plain NSTextView.
        // Simulate real event loop: `groupsByEvent = true`, a run loop turn between typed characters.
        for char in "hello world" {
            plain.insertText(String(char), replacementRange: plain.selectedRange())
            input.insertText(String(char), replacementRange: input.selectedRange())
            await spinRunLoop()
        }
        let plainSteps = countUndos(on: plain) { plain.string.isEmpty }
        let chatSteps = countUndos(on: input) { input.string.isEmpty }
        check("mentions undo: plain typing matches NSTextView step count (\(chatSteps) vs \(plainSteps))",
              chatSteps == plainSteps && box.mentions.isEmpty)

        // With a mention: type before and after, verify every undo changes text and keeps ranges aligned.
        input.undoManager?.removeAllActions()
        input.string = ""
        box.text = ""
        box.mentions = []

        input.insertText("@bo", replacementRange: NSRange(location: NSNotFound, length: 0))
        pressKey(input, selector: #selector(NSResponder.insertNewline(_:)))
        await spinRunLoop()
        input.breakUndoCoalescing()

        for char in " ok!" {
            input.insertText(String(char), replacementRange: input.selectedRange())
            await spinRunLoop()
        }
        input.setSelectedRange(NSRange(location: 0, length: 0))
        input.breakUndoCoalescing()
        for char in "Hi " {
            input.insertText(String(char), replacementRange: input.selectedRange())
            await spinRunLoop()
        }

        var everyUndoChangedText = true
        var allRangesAligned = true
        var steps = 0
        while input.undoManager?.canUndo == true, steps < 30 {
            let before = input.string
            input.undoManager?.undo()
            if input.string == before { everyUndoChangedText = false }
            let ns = input.string as NSString
            for m in box.mentions {
                if m.range.location < 0 || NSMaxRange(m.range) > ns.length || ns.substring(with: m.range) != m.displayText {
                    allRangesAligned = false
                }
            }
            steps += 1
        }
        check("mentions undo: every ⌘Z changes text and keeps mentions aligned",
              everyUndoChangedText && allRangesAligned && steps > 0)
    }

    private static func checkMentionUndoClearedAfterReplace() async {
        let box = Box()
        let index = MentionIndex(
            users: [User(id: "u0", fullName: "Alice"), User(id: "u1", fullName: "Bob Builder")],
            currentUserID: "u0", channels: []
        )
        let popup = MentionPopupPresenter()
        popup.present = { state, _ in box.lastPopup = state }

        final class Holder: ObservableObject {
            @Published var text = ""
            @Published var mentions: [Mention] = []
        }
        let holder = Holder()
        struct Host: View {
            @ObservedObject var holder: Holder
            let index: MentionIndex
            let popup: MentionPopupPresenter
            var body: some View {
                ChatTextView(
                    text: $holder.text, mentions: $holder.mentions, placeholder: "Message",
                    channelID: "general", currentUserID: "u0", mentionIndex: index, popup: popup,
                    onCommand: { _ in false }
                )
            }
        }
        let window = offscreenWindow(Host(holder: holder, index: index, popup: popup), width: 400, height: 120)
        defer { window.contentView = nil }
        guard let input = inputs(in: window.contentView!).first else {
            return check("mentions undo clear: has input", false)
        }
        window.makeFirstResponder(input)
        input.insertText("@bo", replacementRange: NSRange(location: NSNotFound, length: 0))
        pressKey(input, selector: #selector(NSResponder.insertNewline(_:)))
        check("mentions undo clear: mention picked before send", holder.mentions.count == 1)

        // Simulate send clearing the draft from outside.
        holder.text = ""
        holder.mentions = []
        try? await Task.sleep(for: .milliseconds(100))
        // Wait: AppKit's stale NSUndoReplaceCharacters crashes if removeAllActions wasn't called.
        // Guard against catching an ObjC exception in Swift? We only invoke undo once the bug is fixed or
        // verify here that our coordinator still has stale actions registered.
        let beforeUndoMentions = holder.mentions.count
        if input.undoManager?.canUndo == true {
            input.undoManager?.undo()
            try? await Task.sleep(for: .milliseconds(50))
        }
        check("mentions undo clear: ⌘Z after replaced draft keeps mentions empty (before=\(beforeUndoMentions))",
              holder.text.isEmpty && holder.mentions.isEmpty)
    }

    private static func checkMentionPopupReusesHostingAndScrolls() async {
        let people = (0..<20).map { User(id: "u\($0)", fullName: String(format: "Person %02d", $0)) }
        let index = MentionIndex(users: people, currentUserID: "u19", channels: [])
        let candidates = index.searchUsers("", limit: 20).map { MentionCandidate.user($0, showID: false) }
        let popup = MentionPopupPresenter()
        let state0 = MentionPopupState(kind: .user, triggerRange: NSRange(location: 0, length: 1), query: "", items: candidates, selectedIndex: 0)
        let firstView = popup.updateHostingForChecks(state0)

        let window = OffscreenWindow(
            contentRect: NSRect(x: -30000, y: -30000, width: 320, height: 320),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = firstView
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }

        var current = state0
        var reused = true
        for step in 1...12 {
            current.selectedIndex = step
            let view = popup.updateHostingForChecks(current)
            if view !== firstView { reused = false }
            try? await Task.sleep(for: .milliseconds(30))
        }
        check("mentions popup: reuses single hosting view across updates", reused)

        try? await Task.sleep(for: .milliseconds(150))
        let scroll = views(NSScrollView.self, in: firstView).first
        let visibleMaxY = scroll?.documentVisibleRect.maxY ?? 0
        let row12Bottom = CGFloat(13) * MentionPopupView.rowHeight
        check("mentions popup: ↓ 12 times scrolls row 12 into view (visibleMaxY=\(Int(visibleMaxY)) vs \(Int(row12Bottom)))",
              scroll != nil && visibleMaxY >= row12Bottom - 2)

        // Wrap from first to last.
        current.selectedIndex = 0
        _ = popup.updateHostingForChecks(current)
        try? await Task.sleep(for: .milliseconds(80))
        current.selectedIndex = 19
        _ = popup.updateHostingForChecks(current)
        try? await Task.sleep(for: .milliseconds(150))
        let wrapMaxY = scroll?.documentVisibleRect.maxY ?? 0
        let lastRowBottom = CGFloat(20) * MentionPopupView.rowHeight
        check("mentions popup: wrap from first to last scrolls last row into view (wrapMaxY=\(Int(wrapMaxY)) vs \(Int(lastRowBottom)))",
              scroll != nil && wrapMaxY >= lastRowBottom - 2)
    }

    private static func checkMentionQueryResetsSelectionAndIgnoresRestingHover() async {
        let people = [
            User(id: "u0", fullName: "Alice"),
            User(id: "u1", fullName: "Bob Alpha"),
            User(id: "u2", fullName: "Bob Beta"),
            User(id: "u3", fullName: "Bob Gamma"),
            User(id: "u4", fullName: "Carol"),
        ]
        let popup = MentionPopupPresenter()
        var pointer = NSPoint(x: 100, y: 100)
        popup.pointerLocation = { pointer }
        popup.present = { _, _ in }

        let all = people.map { MentionCandidate.user($0, showID: false) }
        popup.update(state: MentionPopupState(kind: .user, triggerRange: NSRange(location: 0, length: 1), query: "", items: all, selectedIndex: 0), anchor: nil)
        popup.moveSelection(2)
        check("mentions query: arrow moved to index 2", popup.state?.selectedIndex == 2)

        // Narrow query (still >= 3 items so index 2 would be in range if not reset): MUST reset to 0.
        let narrowed = [people[1], people[2], people[3]].map { MentionCandidate.user($0, showID: false) }
        popup.update(state: MentionPopupState(kind: .user, triggerRange: NSRange(location: 0, length: 2), query: "b", items: narrowed, selectedIndex: 0), anchor: nil)
        check("mentions query: narrowing resets selection to first row", popup.state?.selectedIndex == 0)

        // Hover while pointer has NOT moved must NOT change selection.
        popup.hover(index: 1)
        check("mentions hover: resting pointer does not steal selection", popup.state?.selectedIndex == 0)

        // Hover once pointer actually moves MUST change selection.
        pointer = NSPoint(x: 108, y: 104)
        popup.hover(index: 1)
        check("mentions hover: moving pointer updates selection", popup.state?.selectedIndex == 1)
    }

    private static func checkMentionPanelShadow() async {
        let popup = MentionPopupPresenter()
        check("mentions shadow: panel uses system window shadow", popup.panelHasShadowForChecks)
    }

    private static func checkMentionNoTemporaryFont() async {
        let (window, input, _, _, box) = makeTestComposer()
        defer { window.contentView = nil }
        input.insertText("@bo", replacementRange: NSRange(location: NSNotFound, length: 0))
        pressKey(input, selector: #selector(NSResponder.insertNewline(_:)))
        let tempFont = input.layoutManager?.temporaryAttribute(.font, atCharacterIndex: 0, effectiveRange: nil)
        check("mentions font: no layout-affecting temporary .font attribute",
              box.mentions.count == 1 && tempFont == nil)
    }

    // MARK: Live server check

    static func checkMentionsLive(_ aliceLogin: Credentials, _ bobLogin: Credentials) async {
        let bobNotifier = Notifier()
        guard let alice = try? await Session.open(aliceLogin, notifier: Notifier()),
              let bob = try? await Session.open(bobLogin, notifier: bobNotifier),
              let room = alice.channels.values.first(where: { $0.name == "general" && $0.kind == .public && !$0.isDirectMessage && $0.isMember && bob.channels[$0.id]?.isMember == true })?.id,
              let dm = alice.channels.values.first(where: { $0.isDirectMessage && $0.peerID == bob.me.id })?.id
        else { return check("mentions live: sessions share general and DM", false) }

        alice.start()
        bob.start()
        alice.isWindowActive = true
        bob.isWindowActive = false
        alice.select(room)
        await wait("mentions live: room loads") { alice.windows[room]?.isLoaded == true }
        // Let socket subscriptions settle.
        try? await Task.sleep(for: .seconds(2))

        // Compare Alice's composed mention HTML with the server's known-good seeded message HTML.
        let bobName = bob.me.fullName
        let tag = "selftest-mention-\(UUID().uuidString.prefix(8))"
        let roomText = "@\(bobName) \(tag)"
        let roomMention = Mention(kind: .user, id: bob.me.id, label: bobName, range: NSRange(location: 0, length: ("@\(bobName)" as NSString).length))
        alice.drafts[room] = Session.Draft(text: roomText, mentions: [roomMention])
        alice.send(in: room)
        await wait("mentions live: channel message confirmed") { alice.outbox[room]?.isEmpty != false }
        guard let sentRoom = alice.windows[room]?.items.last(where: { $0.message.plainText.contains(tag) })?.message else {
            alice.stop(); bob.stop()
            return check("mentions live: sent room message found", false)
        }
        let expectedHTML = #"<p><span class="mention" data-id="\#(bob.me.id)" data-label="\#(bobName)" data-type="userMention">@\#(bobName)</span> \#(tag)</p>"#
        check("mentions live: stored channel HTML matches web app", sentRoom.html == expectedHTML)
        await wait("mentions live: Bob gets channel mention count and one notification") {
            bob.mentions[room]?.contains(sentRoom.id) == true && bobNotifier.postedIDs.contains(sentRoom.id)
        }
        check("mentions live: exactly one notification for channel mention", bobNotifier.postedIDs.count { $0 == sentRoom.id } == 1)

        // DM mention: Bob gets one notification (via DM unread/activity, no double notification).
        alice.select(dm)
        await wait("mentions live: DM loads") { alice.windows[dm]?.isLoaded == true }
        try? await Task.sleep(for: .seconds(1))
        let dmPostedBefore = bobNotifier.postedIDs.count
        let dmTag = "selftest-dm-\(UUID().uuidString.prefix(8))"
        alice.drafts[dm] = Session.Draft(
            text: "@\(bobName) \(dmTag)",
            mentions: [Mention(kind: .user, id: bob.me.id, label: bobName, range: NSRange(location: 0, length: ("@\(bobName)" as NSString).length))]
        )
        alice.send(in: dm)
        await wait("mentions live: DM mention confirmed") { alice.outbox[dm]?.isEmpty != false }
        await wait("mentions live: Bob gets one DM notification") { bobNotifier.postedIDs.count == dmPostedBefore + 1 }
        try? await Task.sleep(for: .milliseconds(800))
        check("mentions live: DM mention does not double-notify", bobNotifier.postedIDs.count == dmPostedBefore + 1)

        // Thread mention.
        let threadID = (try? await alice.client.messages(in: room, limit: 30).messages.last(where: { $0.isThread })?.id)
        var sentThread: Message?
        if let threadID {
            alice.showThread(Session.OpenThread(id: threadID, parentID: room))
            await wait("mentions live: thread loads") { alice.windows[threadID]?.isLoaded == true }
            try? await Task.sleep(for: .seconds(1))
            let thTag = "selftest-th-\(UUID().uuidString.prefix(8))"
            alice.drafts[threadID] = Session.Draft(
                text: "@\(bobName) \(thTag)",
                mentions: [Mention(kind: .user, id: bob.me.id, label: bobName, range: NSRange(location: 0, length: ("@\(bobName)" as NSString).length))]
            )
            alice.send(in: threadID)
            await wait("mentions live: thread mention confirmed") { alice.outbox[threadID]?.isEmpty != false }
            sentThread = alice.windows[threadID]?.items.last(where: { $0.message.plainText.contains(thTag) })?.message
            if let sentThread {
                await wait("mentions live: Bob gets thread mention count and one notification") {
                    bob.mentions[threadID]?.contains(sentThread.id) == true && bobNotifier.postedIDs.contains(sentThread.id)
                }
                check("mentions live: exactly one notification for thread mention", bobNotifier.postedIDs.count { $0 == sentThread.id } == 1)
            } else {
                check("mentions live: sent thread message found", false)
            }
        } else {
            check("mentions live: room has a thread", false)
        }

        // Cleanup all created test messages.
        await deleteTestMessages(of: alice, in: room)
        await deleteTestMessages(of: alice, in: dm)
        if let threadID { await deleteTestMessages(of: alice, in: threadID) }
        alice.stop()
        bob.stop()
    }
}
#endif
