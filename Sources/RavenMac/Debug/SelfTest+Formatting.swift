#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// Formatting in the composer: the commands on their own, then on a real input, and from the menu bar.
extension SelfTest {
    private final class Draft {
        var text = ""
        var mentions: [Mention] = []
        var link: String?
    }

    /// A composer's input alone, in a window of its own.
    private static func formatInput(_ draft: Draft, width: CGFloat = 400, channelID: String = "general") -> (NSWindow, InputTextView) {
        let view = ChatTextView(
            text: Binding { draft.text } set: { draft.text = $0 },
            mentions: Binding { draft.mentions } set: { draft.mentions = $0 },
            placeholder: "Message", channelID: channelID, onCommand: { _ in false })
        let window = offscreenWindow(VStack { view; Spacer(minLength: 0) }, width: width, height: 240)
        window.contentView?.layoutSubtreeIfNeeded()
        let input = window.contentView!.input(for: channelID)!
        window.makeFirstResponder(input)
        return (window, input)
    }

    private static func turn() async { try? await Task.sleep(for: .milliseconds(20)) }

    static func checkFormatting() async {
        checkFormatCommands()
        checkLinkCommands()
        await checkFormatInput()
        await checkFormatNewLines()
        checkFormatStyling()
        await checkFormatMenu()
    }

    private static func checkFormatCommands() {
        /// The selection is between "‹" and "›", or the caret at "|".
        func read(_ marked: String) -> (String, NSRange) {
            var text = marked as NSString
            let caret = text.range(of: "|", options: .literal)
            if caret.length == 1, !marked.contains("‹"), marked.filter({ $0 == "|" }).count == 1 {
                return (text.replacingCharacters(in: caret, with: ""), NSRange(location: caret.location, length: 0))
            }
            let start = text.range(of: "‹").location
            text = text.replacingOccurrences(of: "‹", with: "") as NSString
            let end = text.range(of: "›").location
            return (text.replacingOccurrences(of: "›", with: ""), NSRange(location: start, length: end - start))
        }
        func write(_ text: String, _ selection: NSRange) -> String {
            let result = NSMutableString(string: text)
            if selection.length == 0 {
                result.insert("|", at: selection.location)
            } else {
                result.insert("›", at: NSMaxRange(selection))
                result.insert("‹", at: selection.location)
            }
            return result as String
        }
        func toggle(_ command: FormatCommand, _ marked: String) -> String? {
            let (text, selection) = read(marked)
            guard let change = FormatCommands.toggle(command, text: text, selection: selection, mentions: []) else { return nil }
            return write(change.applied(to: text, mentions: []).text, change.selection)
        }
        func expect(_ command: FormatCommand, _ from: String, _ to: String?) {
            let result = toggle(command, from)
            check("format: \(command.title) \(from.debugDescription)", result == to)
            if result != to { print("      got \(result.debugDescription)") }
        }
        // On and off again, for every pair.
        for (command, marker) in [(FormatCommand.bold, "**"), (.italic, "*"), (.underline, "++"), (.strikethrough, "~~"),
                                  (.highlight, "=="), (.spoiler, "||"), (.code, "`")] {
            expect(command, "a ‹word› b", "a \(marker)‹word›\(marker) b")
            expect(command, "a \(marker)‹word›\(marker) b", "a ‹word› b")
        }
        expect(.bold, "‹ spaced › out", "‹ **spaced** › out")
        expect(.bold, "one **tw|o** three", "one tw|o three")
        expect(.bold, "say |", "say **|**")
        expect(.bold, "say **|**", "say |")
        expect(.italic, "**|**", "***|***")
        expect(.italic, "***|***", "**|**")
        expect(.italic, "‹**both**›", "*‹**both**›*")
        expect(.bold, "***‹x›***", "*‹x›*")
        expect(.bold, "‹first\nsecond›", "**‹first**\n**second›**")
        expect(.bold, "**‹first**\n**second›**", "‹first\nsecond›")
        expect(.bold, "‹- item\n- more›", "‹- **item**\n- **more›**")
        expect(.bold, "‹a **b** c›", "**‹a b c›**")
        expect(.bold, "in‹sid›e", nil)
        expect(.bold, "‹ ›", nil)
        expect(.bold, "```\n‹code›\n```", nil)

        expect(.bulletList, "a|", "- a|")
        expect(.bulletList, "- a|", "a|")
        expect(.bulletList, "|", "- |")
        expect(.numberedList, "‹a\nb\n\nc›", "1. ‹a\n2. b\n\n3. c›")
        expect(.numberedList, "2. x\ny|", "2. x\n3. y|")
        expect(.numberedList, "- ‹a\n- b›", "1. ‹a\n2. b›")
        expect(.quote, "1. a|", "> a|")
        expect(.quote, "‹> a\n> b›", "‹a\nb›")

        let text = "hi @Bob Builder ok"
        let mention = Mention(kind: .user, id: "u1", label: "Bob Builder", range: (text as NSString).range(of: "@Bob Builder"))
        // A selection that ends inside a mention takes all of it.
        let change = FormatCommands.toggle(.bold, text: text, selection: NSRange(location: 0, length: 6), mentions: [mention])
        let bold = change?.applied(to: text, mentions: [mention])
        check("format: a mention moves with bold and stays whole",
              bold?.text == "**hi @Bob Builder** ok" && bold?.mentions.first?.range == NSRange(location: 5, length: 12))
        check("format: the caret's formats are told",
              FormatCommands.active(text: "- **a** b", selection: NSRange(location: 5, length: 0), mentions: []) == [.bold, .bulletList])
    }

    private static func checkLinkCommands() {
        func applied(_ change: TextChange?, _ text: String) -> String? { change?.applied(to: text, mentions: []).text }
        let text = "see the docs now"
        let words = (text as NSString).range(of: "the docs")
        let link = FormatCommands.link(text: text, selection: words, mentions: [])
        check("format: a link starts from the selection", link.name == "the docs" && link.address.isEmpty && !link.isNamed)
        let made = applied(FormatCommands.setLink(name: link.name, address: "frappe.io", replacing: words, text: text, mentions: []), text)
        check("format: an address without a scheme gets https", made == "see [the docs](https://frappe.io) now")
        let under = FormatCommands.link(text: made!, selection: NSRange(location: 7, length: 0), mentions: [])
        check("format: the link under the caret is prefilled and can be removed",
              under.isNamed && under.name == "the docs" && under.address == "https://frappe.io"
              && applied(FormatCommands.removeLink(under), made!) == text)
        check("format: no link for what is not an address",
              FormatCommands.setLink(name: "x", address: "javascript:alert(1)//://", replacing: words, text: text, mentions: []) == nil)
        check("format: a pasted address makes selected words a link",
              applied(FormatCommands.pastedLink("https://a.example/x", text: text, selection: words, mentions: []), text)
                == "see [the docs](https://a.example/x) now")
        check("format: a paste stays plain with no selection, with other text, and on an address",
              FormatCommands.pastedLink("https://a.example", text: text, selection: NSRange(location: 0, length: 0), mentions: []) == nil
              && FormatCommands.pastedLink("two words", text: text, selection: words, mentions: []) == nil
              && FormatCommands.pastedLink("https://b.example", text: "https://a.example", selection: NSRange(location: 0, length: 17), mentions: []) == nil
              && FormatCommands.pastedLink("https://b.example", text: "[a](https://a.example)", selection: NSRange(location: 4, length: 17), mentions: []) == nil)
        let mention = Mention(kind: .user, id: "u1", label: "Bob", range: NSRange(location: 0, length: 4))
        check("format: a link never swallows a mention",
              FormatCommands.setLink(name: "x", address: "a.example", replacing: NSRange(location: 0, length: 4), text: "@Bob", mentions: [mention]) == nil)
    }

    private static func checkFormatInput() async {
        let draft = Draft()
        draft.text = "hi @Bob Builder ok"
        draft.mentions = [Mention(kind: .user, id: "u1", label: "Bob Builder", range: NSRange(location: 3, length: 12))]
        let (window, input) = formatInput(draft)
        defer { window.contentView = nil }
        let coordinator = input.delegate as! ChatTextView.Coordinator
        let plain = draft.text
        check("format: styling leaves nothing to undo", input.undoManager?.canUndo == false)

        for command in FormatCommand.allCases {
            input.setSelectedRange(NSRange(location: 0, length: (input.string as NSString).length))
            coordinator.format(command, in: input)
            let on = draft.text, moved = draft.mentions
            let isOn = on != plain && moved.count == 1 && (on as NSString).substring(with: moved[0].range) == "@Bob Builder"
            await turn()
            input.undoManager?.undo()
            let isUndone = draft.text == plain && input.string == plain && draft.mentions.first?.range.location == 3
            await turn()
            input.undoManager?.redo()
            let isRedone = draft.text == on && draft.mentions == moved
            await turn()
            input.setSelectedRange(NSRange(location: 0, length: (input.string as NSString).length))
            coordinator.format(command, in: input)
            check("format: \(command.title) on, undone, redone and off, with the mention in step",
                  isOn && isUndone && isRedone && draft.text == plain && draft.mentions.first?.range.location == 3)
            await turn()
            input.undoManager?.removeAllActions()
        }

        // A half-written word of an input method is left alone.
        input.setSelectedRange(NSRange(location: (input.string as NSString).length, length: 0))
        input.setMarkedText(" **का**", selectedRange: NSRange(location: 7, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        let marked = input.markedRange()
        let before = NSAttributedString(attributedString: input.textStorage!)
        coordinator.applyFormatStyling(in: input)
        coordinator.format(.bold, in: input)
        check("format: marked text is not styled and no command touches it",
              input.hasMarkedText() && input.markedRange() == marked && input.textStorage!.isEqual(to: before))
        input.unmarkText()

        input.string = "read this"
        coordinator.mentions = []
        draft.mentions = []
        input.setSelectedRange(NSRange(location: 5, length: 4))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("raven-check-\(ProcessInfo.processInfo.processIdentifier)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("https://a.example", forType: .string)
        input.paste(from: pasteboard)
        check("format: pasting an address on a selection makes a link", draft.text == "read [this](https://a.example)")
    }

    private static func checkFormatNewLines() async {
        func run(_ text: String, caret: Int? = nil) async -> (String, Int) {
            let draft = Draft()
            draft.text = text
            let (window, input) = formatInput(draft)
            defer { window.contentView = nil }
            input.setSelectedRange(NSRange(location: caret ?? (text as NSString).length, length: 0))
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            NSApp.postEvent(event, atStart: true)
            _ = NSApp.nextEvent(matching: .keyDown, until: nil, inMode: .default, dequeue: true)
            input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            return (input.string, input.selectedRange().location)
        }
        for (from, to) in [
            ("- a", "- a\n- "), ("2. a", "2. a\n3. "), ("> a", "> a\n> "), ("- a\n- ", "- a\n"), ("plain", "plain\n"), ("> ", ""),
        ] {
            let (text, caret) = await run(from)
            check("format: ⇧Return after \(from.debugDescription)", text == to && caret == (to as NSString).length)
        }
        let (renumbered, caret) = await run("1. a\n2. b\n3. c", caret: 4)
        check("format: ⇧Return in the middle of a numbered list renumbers what follows",
              renumbered == "1. a\n2. \n3. b\n4. c" && caret == 8)
    }

    private static func checkFormatStyling() {
        let draft = Draft()
        draft.text = "**bold** ==mark== x"
        let (window, input) = formatInput(draft)
        let storage = input.textStorage!
        func traits(_ index: Int) -> NSFontTraitMask {
            NSFontManager.shared.traits(of: storage.attribute(.font, at: index, effectiveRange: nil) as! NSFont)
        }
        func color(_ key: NSAttributedString.Key, _ index: Int) -> NSColor? {
            storage.attribute(key, at: index, effectiveRange: nil) as? NSColor
        }
        check("format: bold text is bold, its markers dim and the rest plain",
              traits(2).contains(.boldFontMask) && !traits(0).contains(.boldFontMask) && !traits(18).contains(.boldFontMask)
              && color(.foregroundColor, 0) == .tertiaryLabelColor && color(.foregroundColor, 2) == .labelColor
              && color(.backgroundColor, 11) != nil && color(.backgroundColor, 18) == nil)
        input.setSelectedRange(NSRange(location: 6, length: 0))
        let typing = input.typingAttributes[.font] as? NSFont
        check("format: typing after a styled word is plain again",
              typing.map { !NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true)
        window.contentView = nil

        // Words that fit one line plain and need two in bold.
        let width: CGFloat = 400
        func measure(_ text: String, _ font: NSFont) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        var words = "wide"
        while measure("**\(words) more**", .boldSystemFont(ofSize: ChatTextView.fontSize)) <= width { words += " more" }
        words += " more"
        let big = Draft()
        big.text = "**\(words)**"
        let (other, second) = formatInput(big, width: width)
        defer { other.contentView = nil }
        let layout = second.layoutManager!
        layout.ensureLayout(for: second.textContainer!)
        let used = layout.usedRect(for: second.textContainer!).height
        check("format: the composer is as high as its bold text",
              measure(big.text, .systemFont(ofSize: ChatTextView.fontSize)) < width
              && used > 25 && second.enclosingScrollView!.frame.height >= used.rounded(.down))
    }

    private static func checkFormatMenu() async {
        let model = AppModel()
        let menu = NSHostingMenu(rootView: FormatMenuItems(model: model))
        defer { LocalSettings.store.removeObject(forKey: LocalSettings.formatBarKey) }
        check("format: the Format menu", listed(menu) == [
            "Bold ⌘B", "Italic ⌘I", "Underline ⌘U", "Strikethrough ⇧⌘X", "Highlight ⇧⌘H", "Spoiler", "Code ⌘E",
            "Bulleted List ⇧⌘8", "Numbered List ⇧⌘7", "Quote ⇧⌘B", "Link… ⇧⌘U", "Show Formatting Bar",
        ])
        check("format: dimmed with no composer", items(menu).filter(\.isEnabled).map(\.title) == ["Show Formatting Bar"])

        let session = syntheticSession()
        model.showForChecks(session)
        session.go(to: "general")
        let draft = Draft()
        let (window, input) = formatInput(draft)
        defer { window.contentView = nil }
        await wait(until: { items(menu).allSatisfy(\.isEnabled) })
        check("format: all of it with a composer", items(menu).allSatisfy(\.isEnabled))
        // The keys of this Mac's layout, as someone presses them.
        let keys: [(String, CGKeyCode, CGEventFlags, String)] = [
            ("⌘B", 11, .maskCommand, "**word**"), ("⌘I", 34, .maskCommand, "*word*"), ("⌘U", 32, .maskCommand, "++word++"),
            ("⇧⌘X", 7, [.maskCommand, .maskShift], "~~word~~"), ("⇧⌘H", 4, [.maskCommand, .maskShift], "==word=="),
            ("⌘E", 14, .maskCommand, "`word`"), ("⇧⌘8", 28, [.maskCommand, .maskShift], "- word"),
            ("⇧⌘7", 26, [.maskCommand, .maskShift], "1. word"), ("⇧⌘B", 11, [.maskCommand, .maskShift], "> word"),
        ]
        for (name, code, flags, expected) in keys {
            input.string = "word"
            input.setSelectedRange(NSRange(location: 0, length: 4))
            let handled = menu.performKeyEquivalent(with: keystroke(code, flags))
            check("format: \(name)", handled && input.string == expected)
            if input.string != expected { print("      handled \(handled), text \(input.string.debugDescription)") }
        }

        // The link form, without a composer view to hang its popover on.
        input.string = "the docs"
        input.setSelectedRange(NSRange(location: 0, length: 8))
        session.editLink(in: "general")
        var link = session.formatting.link
        check("format: Link… asks for that composer", session.formatting.linkChannelID == "general" && link.name == "the docs")
        link.address = "frappe.io"
        session.saveLink(link)
        check("format: and Save writes the link", draft.text == "[the docs](https://frappe.io)" && session.formatting.linkChannelID == nil)
        input.setSelectedRange(NSRange(location: 3, length: 0))
        session.editLink(in: "general")
        session.saveLink(session.formatting.link, remove: true)
        check("format: Remove Link leaves the name", draft.text == "the docs")
    }

    // MARK: Live

    /// Alice sends each format: the site keeps what was sent, and an edit keeps it too.
    static func checkFormattingLive(_ aliceCreds: Credentials) async {
        guard let alice = try? await Session.open(aliceCreds, notifier: Notifier()),
              let room = alice.channels.values.first(where: { $0.name == "random" && !$0.isDirectMessage && $0.isMember })?.id
        else { return check("format live: alice opens", false) }
        alice.start()
        defer { alice.stop() }
        alice.select(room, focus: false)
        await alice.waitForLoad(room)

        let texts = [
            "**bold** selftest", "*italic* selftest", "++under++ selftest", "~~strike~~ selftest", "==mark== selftest",
            "||spoiler|| selftest", "***both*** selftest", "[named](https://example.com/a?b=1&c=2) selftest",
            "- one\n- **two** selftest", "1. one\n2. two selftest", "3. three selftest", "> quoted\n> *lines* selftest",
        ]
        var sent: [String] = []
        for text in texts {
            let html = MessageHTML.compose(text, mentions: [])
            guard let message = try? await alice.client.send(html: html, to: room) else {
                check("format live: sent \(text.debugDescription)", false)
                continue
            }
            sent.append(message.id)
            let stored = try? await alice.client.message(message.id, channelID: room)
            let isSame = stored.map { MessageHTML.parse($0.html) == MessageHTML.parse(html) } == true
            check("format live: the site keeps \(text.debugDescription)", isSame)
            if !isSame { print("      stored \(stored?.html ?? "nothing")") }
            guard let stored, let draft = stored.editableDraft else {
                check("format live: editable \(text.debugDescription)", false)
                continue
            }
            let edited = MessageHTML.compose(draft.text + " edited", mentions: draft.mentions)
            _ = try? await alice.client.edit(message.id, channelID: room, html: edited)
            let after = try? await alice.client.message(message.id, channelID: room)
            let isKept = after.map { MessageHTML.parse($0.html) == MessageHTML.parse(edited) && $0.editableDraft?.text == draft.text + " edited" } == true
            check("format live: an edit keeps \(text.debugDescription)", isKept)
            if !isKept { print("      stored \(after?.html ?? "nothing")") }
        }
        if !sent.isEmpty { try? await alice.client.deleteMessages(sent) }
    }

    // MARK: Pictures

    private static let formattedText = """
        **Release** is *on track*: ++Friday++, not ~~Monday~~
        ==Freeze== at noon, ||cake after|| and `bench migrate`
        - **Ping @Bob Builder** before the tag
        - read [the notes](https://frappe.io/notes)
        1. नमस्ते **दोस्तों**
        > ***Ship it*** 🚀
        """

    private static var formattedMentions: [Mention] {
        [Mention(kind: .user, id: "u1", label: "Bob Builder", range: (formattedText as NSString).range(of: "@Bob Builder"))]
    }

    static func formattedComposerScene(showsBar: Bool) -> AnyView {
        let session = syntheticSession()
        if showsBar {
            LocalSettings.store.set(true, forKey: LocalSettings.formatBarKey)
        } else {
            LocalSettings.store.removeObject(forKey: LocalSettings.formatBarKey)
        }
        session.drafts["general"] = Session.Draft(text: formattedText, mentions: formattedMentions)
        return AnyView(ComposerView(session: session, channelID: "general"))
    }

    static func linkFormScene() -> AnyView {
        let session = syntheticSession()
        session.formatting.link = FormatCommands.Link(range: NSRange(), name: "the notes", address: "https://frappe.io/notes", isNamed: true)
        return AnyView(LinkForm(session: session))
    }

    static func formattedMessageScene() -> AnyView {
        let model = TranscriptModel()
        model.currentUserID = "u0"
        model.users = ["u0": User(id: "u0", fullName: "Alice Tester"), "u1": User(id: "u1", fullName: "Bob Builder")]
        let message = Message(
            id: "m-format", channelID: "general", authorID: "u0",
            html: MessageHTML.compose(formattedText, mentions: formattedMentions), createdAt: "2026-12-31 10:02:00.000000")
        let row = TranscriptRow(id: "message m-format", content: .message(TranscriptItem(message: message, id: message.id), date: .now, isFirst: true))
        return AnyView(
            VStack(alignment: .leading) { RowView(row: row, model: model) }
                .padding(.vertical, 12)
                .background(Theme.card))
    }
}
#endif
