import RavenKit
import SwiftUI

extension FormatCommand {
    var title: String {
        switch self {
        case .bold: "Bold"
        case .italic: "Italic"
        case .underline: "Underline"
        case .strikethrough: "Strikethrough"
        case .highlight: "Highlight"
        case .spoiler: "Spoiler"
        case .code: "Code"
        case .bulletList: "Bulleted List"
        case .numberedList: "Numbered List"
        case .quote: "Quote"
        }
    }

    var symbol: String {
        switch self {
        case .bold: "bold"
        case .italic: "italic"
        case .underline: "underline"
        case .strikethrough: "strikethrough"
        case .highlight: "highlighter"
        case .spoiler: "eye.slash"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .bulletList: "list.bullet"
        case .numberedList: "list.number"
        case .quote: "text.quote"
        }
    }

    var shortcut: KeyboardShortcut? {
        switch self {
        case .bold: .init("b")
        case .italic: .init("i")
        case .underline: .init("u")
        case .strikethrough: .init("x", modifiers: [.command, .shift])
        case .highlight: .init("h", modifiers: [.command, .shift])
        case .spoiler: nil
        case .code: .init("e")
        case .bulletList: .init("8", modifiers: [.command, .shift])
        case .numberedList: .init("7", modifiers: [.command, .shift])
        case .quote: .init("b", modifiers: [.command, .shift])
        }
    }

    var help: String {
        guard let shortcut else { return title }
        return "\(title) (\(shortcut.modifiers.contains(.shift) ? "⇧" : "")⌘\(shortcut.key.character.uppercased()))"
    }
}

/// The link popover that is open. One per login.
@Observable final class FormatState {
    var linkChannelID: String?
    var link = FormatCommands.Link(range: NSRange(), name: "", address: "", isNamed: false)
}

extension Session {
    /// The input of a conversation, wherever its window is.
    private func composerInput(_ id: String) -> (InputTextView, ChatTextView.Coordinator)? {
        guard let view = NSApp.windows.lazy.compactMap({ $0.contentView?.input(for: id) }).first,
              let input = view.delegate as? ChatTextView.Coordinator else { return nil }
        return (view, input)
    }

    func format(_ command: FormatCommand, in id: String) {
        guard let (view, input) = composerInput(id) else { return }
        view.window?.makeFirstResponder(view)
        input.format(command, in: view)
    }

    func editLink(in id: String) {
        guard let (view, input) = composerInput(id), !view.hasMarkedText() else { return }
        formatting.link = FormatCommands.link(text: view.string, selection: view.selectedRange(), mentions: input.mentions)
        formatting.linkChannelID = id
    }

    /// `remove` leaves only the name.
    func saveLink(_ link: FormatCommands.Link, remove: Bool = false) {
        guard let id = formatting.linkChannelID else { return }
        formatting.linkChannelID = nil
        guard let (view, input) = composerInput(id) else { return }
        view.window?.makeFirstResponder(view)
        let change = remove
            ? FormatCommands.removeLink(formatting.link)
            : FormatCommands.setLink(
                name: link.name, address: link.address, replacing: link.range, text: view.string, mentions: input.mentions)
        // The text may have changed under the popover, as when a draft came from elsewhere.
        if let change, NSMaxRange(link.range) <= (view.string as NSString).length { input.apply(change, in: view) }
    }
}

/// The row of format buttons over the composer's text.
struct FormatBar: View {
    let session: Session
    let channelID: String
    let active: Set<FormatCommand>

    var body: some View {
        // Two rows where the pane is narrow, as beside a thread.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 1) {
                marks
                Divider().frame(height: 14).padding(.horizontal, 4)
                blocks
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 1) { marks }
                HStack(spacing: 1) { blocks }
            }
        }
        .toggleStyle(.button)
        .buttonStyle(.accessoryBar)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, -5)
    }

    private var marks: some View {
        ForEach([FormatCommand.bold, .italic, .underline, .strikethrough, .highlight, .spoiler, .code], id: \.self, content: button)
    }

    @ViewBuilder private var blocks: some View {
        ForEach([FormatCommand.bulletList, .numberedList, .quote], id: \.self, content: button)
        Button { session.editLink(in: channelID) } label: { icon("link") }
            .help("Link… (⇧⌘U)")
            .accessibilityLabel("Link")
    }

    private func button(_ command: FormatCommand) -> some View {
        Toggle(isOn: Binding(get: { active.contains(command) }, set: { _ in session.format(command, in: channelID) })) {
            icon(command.symbol)
        }
        .help(command.help)
        .accessibilityLabel(command.title)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).frame(width: 16, height: 18)
    }
}

/// Name and address of a link.
struct LinkForm: View {
    let session: Session
    @ViewState private var link: FormatCommands.Link

    init(session: Session) {
        self.session = session
        _link = ViewState(initialValue: session.formatting.link)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 8) {
                GridRow {
                    Text("Name").gridColumnAlignment(.trailing)
                    TextField("Name", text: $link.name, prompt: Text("Optional")).labelsHidden()
                }
                GridRow {
                    Text("Address")
                    TextField("Address", text: $link.address, prompt: Text("https://…")).labelsHidden()
                }
            }
            HStack {
                if link.isNamed {
                    Button("Remove Link", role: .destructive) { session.saveLink(link, remove: true) }
                }
                Spacer()
                Button("Cancel", role: .cancel) { session.formatting.linkChannelID = nil }
                Button("Save") { session.saveLink(link) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(link.address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(14)
        .frame(width: 300)
    }
}
