import AppKit
import RavenKit
import SwiftUI

/// The content of one table row.
struct RowView: View {
    let row: TranscriptRow
    let model: TranscriptModel

    var body: some View {
        switch row.content {
        case .day(let date): DaySeparator(date: date)
        case .unread: UnreadDivider()
        case .message(let item, let date, let isFirst):
            if item.message.kind == .system {
                SystemMessage(rowID: row.id, text: item.message.plainText, date: date, model: model)
            } else {
                MessageRow(rowID: row.id, item: item, date: date, isFirst: isFirst, model: model)
            }
        }
    }
}

/// The room around a message, as in the web app. The fill of hover and reveal stops at the inner edge.
private enum RowMetrics {
    static let side: CGFloat = 12, inset: CGFloat = 14, vertical: CGFloat = 8
}

private struct DaySeparator: View {
    let date: Date

    var body: some View {
        HStack(spacing: 0) {
            line
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize()
                .padding(.horizontal, 9).frame(height: 20)
                .background(Theme.fill, in: .capsule)
            line
        }
        .padding(.horizontal, RowMetrics.side + 6).padding(.vertical, RowMetrics.vertical)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var line: some View { Rectangle().fill(Theme.border).frame(height: 1) }

    private var title: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if calendar.isDate(date, equalTo: .now, toGranularity: .year) {
            return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
        }
        return date.formatted(.dateTime.day().month(.wide).year())
    }
}

private struct UnreadDivider: View {
    var body: some View {
        HStack(spacing: 0) {
            line
            Text("New").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ownInk)
                .padding(.horizontal, 9).frame(height: 20)
                .background(Theme.ownFill, in: .capsule)
            line
        }
        .padding(.horizontal, RowMetrics.side + 6).padding(.vertical, RowMetrics.vertical)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("New messages")
        .accessibilityAddTraits(.isHeader)
    }

    private var line: some View { Rectangle().fill(Theme.unreadDot.opacity(0.35)).frame(height: 1) }
}

private struct SystemMessage: View {
    let rowID: String
    let text: String
    let date: Date
    let model: TranscriptModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(Clock.shared.time(date)).monospacedDigit().fixedSize()
            Text(text)
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, RowMetrics.inset).padding(.vertical, RowMetrics.vertical)
        .background { RowBackground(rowID: rowID, model: model) }
        .padding(.horizontal, RowMetrics.side)
        .accessibilityElement(children: .combine)
    }
}

struct MessageRow: View {
    let rowID: String
    let item: TranscriptItem
    let date: Date
    let isFirst: Bool
    let model: TranscriptModel

    private var message: Message { item.message }

    var body: some View {
        let author = model.users[message.authorID]
        let name = author?.fullName ?? message.authorID
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .topLeading) {
                // Holds the column open: a frame around nothing takes no space.
                Color.clear.frame(height: 0)
                if isFirst {
                    AuthorAvatar(author: author, name: name, authorID: message.authorID, model: model)
                        .padding(.top, 2)
                } else {
                    GutterTime(rowID: rowID, date: date, model: model)
                }
            }
            .frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                if isFirst { header(name, isBot: author?.isBot == true) }
                content.opacity(item.state == .sent ? 1 : 0.5)
                if case .failed(let reason) = item.state { failure(reason) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .topLeading) {
            // From under the avatar to the middle of the thread line, which is the last thing in the row.
            if message.isThread {
                ThreadConnector().stroke(Theme.border, lineWidth: 1.5)
                    .frame(width: 23)
                    .padding(.top, 39).padding(.bottom, ThreadLine.height / 2).padding(.leading, 16)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, RowMetrics.inset).padding(.vertical, RowMetrics.vertical)
        .background { RowBackground(rowID: rowID, messageID: message.id, model: model) }
        .padding(.horizontal, RowMetrics.side)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel(name))
        .accessibilityAction(named: "Reply") { if item.state == .sent { model.actions?.reply(message) } }
        .accessibilityActions {
            if item.allowsThread(model.canCreateThread) {
                Button("Reply in Thread") { model.actions?.replyInThread(message) }
            }
            if message.hasText { Button("Copy Text") { message.copyText() } }
            if message.firstPreviewableLink(siteURL: model.siteURL) != nil {
                Button("Copy Link") { message.copyLink(siteURL: model.siteURL) }
            }
            if item.state == .sent {
                ForEach(model.commands(for: message), id: \.self) { command in
                    Button(command.title) { model.run(command, on: message) }
                }
            }
            if item.state == .sent, message.authorID == model.currentUserID,
               message.firstPreviewableLink(siteURL: model.siteURL) != nil,
               let toggle = model.actions?.setLinkPreviewHidden,
               message.hideLinkPreview || model.preview(for: message) != nil {
                Button(message.hideLinkPreview ? "Show Preview" : "Remove Preview") {
                    toggle(!message.hideLinkPreview, message)
                }
            }
            if item.state == .sent, message.authorID == model.currentUserID, model.canModifyMessages {
                switch message.editInspection {
                case .editable:
                    Button("Edit") { model.actions?.edit(message) }
                case .webOnly:
                    Button("Edit on the Web…") { model.actions?.openInBrowser(message) }
                case .unavailable:
                    EmptyView()
                }
                Button("Delete…") { model.actions?.delete(message) }
            }
        }
    }

    private func header(_ name: String, isBot: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            if isBot {
                Text("Bot").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Theme.fill, in: .rect(cornerRadius: 4))
            }
            Text(Clock.shared.time(date))
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                .help(date.formatted(Date.FormatStyle(date: .complete, time: .standard, locale: Clock.shared.locale)))
        }
    }

    @ViewBuilder private var content: some View {
        if message.isForwarded {
            Label("Forwarded", systemImage: "arrowshape.turn.up.right").font(.caption).foregroundStyle(.secondary)
        }
        if let quote = message.quote {
            ReplyQuote(
                quote: quote, name: model.users[quote.authorID]?.fullName,
                part: TranscriptModel.part(message.id, "quote"), model: model
            ) {
                model.actions?.openQuote(quote, message.channelID)
            }
        }
        switch message.kind {
        case .text, .system: text
        case .image:
            if let path = message.thumbnailPath ?? message.filePath {
                RemoteImage(
                    path: path, label: message.safeFileName,
                    declaredSize: message.imageSize, model: model,
                    target: item.state == .sent ? AttachmentTarget(message, in: model) : nil,
                    fileSize: message.fileSize, gifPath: message.playableGIFPath)
            }
            text
        case .file:
            FileCard(message: message, isSent: item.state == .sent, model: model)
            text
        case .poll: MessagePollRow(message: message, model: model).hasOwnClick()
        case .voice:
            if let voice = message.voice, message.sitePath != nil { VoiceCard(message: message, note: voice, source: CardSource(message, model)) }
            else { FileCard(message: message, isSent: item.state == .sent, model: model) }
            text
        case .location:
            if let location = message.location { LocationCard(message: message, location: location, source: CardSource(message, model)) }
            else { notice("Location", "mappin.and.ellipse") }
        case .contact:
            if let contact = message.contact { ContactCard(message: message, contact: contact, source: CardSource(message, model)) }
            else { notice("Contact", "person.crop.circle") }
        case .unknown: notice("This message can't be shown here", "questionmark.bubble")
        }
        if let preview = model.preview(for: message) {
            LinkPreviewCard(
                messageLink: preview.raw, preview: preview.data, siteURL: model.siteURL,
                loadImage: model.actions?.loadPreviewImage,
                part: TranscriptModel.part(message.id, "link"), model: model)
                .padding(.top, 2)
        }
        if !message.reactions.isEmpty { ReactionChips(message: message, model: model) }
        if message.isThread { ThreadLine(message: message, model: model) }
    }

    @ViewBuilder private var text: some View {
        if !message.html.isEmpty {
            MessageContent(id: message.id, html: message.html, isEdited: message.isEdited, model: model) {
                model.actions?.openInBrowser(message)
            }
        }
    }

    private func notice(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(message.plainText.isEmpty || message.plainText == title ? title : "\(title): \(message.plainText)").lineLimit(2)
            Button("Open in browser") { model.actions?.openInBrowser(message) }.controlSize(.small).fixedSize().hasOwnClick()
        }
        .font(.system(size: 14))
    }

    private func failure(_ reason: String) -> some View {
        HStack(spacing: 8) {
            Label(reason.isEmpty ? "Not sent" : "Not sent. \(reason)", systemImage: "exclamationmark.circle.fill")
                .foregroundStyle(.red).lineLimit(2)
            Button("Retry") { model.actions?.retry(item) }.controlSize(.small)
            Button("Discard") { model.actions?.discard(item) }.controlSize(.small)
        }
        .font(.callout)
    }

    private func accessibilityLabel(_ name: String) -> String {
        let state = switch item.state {
        case .sent: ""
        case .sending: ", sending"
        case .failed: ", not sent"
        }
        let body = message.kind == .poll ? Poll.preview(from: message.plainText) : String(message.plainText.prefix(300))
        return "\(name), \(Clock.shared.time(date))\(state). \(body)"
    }
}

/// Renders a poll card from the transcript model.
private struct MessagePollRow: View {
    let message: Message
    let model: TranscriptModel

    var body: some View {
        PollCard(
            message: message,
            state: model.polls[message.id],
            notice: model.pollNotices[message.id],
            isBusy: model.busyPollIDs.contains(message.id),
            canVote: model.canVoteOnPolls,
            users: model.users,
            timeZone: model.timeZone,
            load: model.load,
            onVote: { model.actions?.votePoll(message, $0) },
            onRetry: { model.actions?.retryPoll(message) },
            onDismissNotice: { model.actions?.dismissPollNotice(message) }
        )
    }
}

/// Reads presence on its own, so one person coming online redraws only avatars and not message bodies.
struct AuthorAvatar: View {
    let author: User?
    let name: String
    let authorID: String
    let model: TranscriptModel

    var body: some View {
        AvatarView(
            user: author, name: name, size: 32, isOnline: model.onlineIDs.contains(authorID),
            load: model.load)
    }
}

// MARK: - Hover
// Separate views, so moving the pointer redraws only these and not the message.

/// The quiet answer of a part that can be clicked: `mark` draws it over or behind the part, in its bounds.
/// The table says which parts are under the pointer. SwiftUI's `onHover` does not notice that a list scrolled
/// under a pointer that rests. The color changes at once.
struct PartHover<Mark: View>: View {
    let part: String
    /// Nil outside a transcript.
    let model: TranscriptModel?
    @ViewBuilder let mark: (Bool) -> Mark

    var body: some View {
        mark(model?.hoveredParts.contains(part) == true)
            .background { PartAnchor(part: part) }
            .allowsHitTesting(false)
    }
}

private struct PartAnchor: NSViewRepresentable {
    let part: String

    func makeNSView(context: Context) -> PartAnchorView { PartAnchorView() }
    func updateNSView(_ view: PartAnchorView, context: Context) { view.part = part }
}

extension View {
    /// It has a click of its own, so a double click on it is not one for the row's thread.
    func hasOwnClick() -> some View { background { PartAnchor(part: "") } }
}

/// Says where a part is.
final class PartAnchorView: NSView {
    var part = ""

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct RowBackground: View {
    let rowID: String
    var messageID: String? = nil
    let model: TranscriptModel

    var body: some View {
        let isFlashed = model.flashedID == rowID
        let isEditing = messageID != nil && model.editingMessageID == messageID
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ZStack(alignment: .leading) {
            shape.fill(Theme.hover.opacity(model.hoveredID == rowID ? 0.45 : 0))
            // Comes at once and leaves slowly. Only the color changes, so it suits Reduce Motion.
            shape.fill(Theme.reveal).opacity(isFlashed ? 1 : 0)
                .animation(isFlashed ? nil : .easeOut(duration: 0.7), value: isFlashed)
            if isEditing {
                shape.fill(Theme.hover)
                Capsule().fill(Theme.button).frame(width: 3).padding(.vertical, 8).padding(.leading, 3)
            }
        }
    }
}

private struct GutterTime: View {
    let rowID: String
    let date: Date
    let model: TranscriptModel

    var body: some View {
        if model.hoveredID == rowID {
            Text(date.formatted(Date.FormatStyle(locale: Clock.shared.locale).hour(.defaultDigits(amPM: .omitted)).minute()))
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(.tertiary).fixedSize()
                .frame(width: 32)
                .padding(.top, 3)
                .accessibilityHidden(true)
        }
    }
}

/// One for the whole transcript. It lies over the table, so it can stand out of its row.
struct HoverToolbar: View {
    let message: Message?
    let canCreateThread: Bool
    var canModify: Bool = false
    let model: TranscriptModel

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(LocalSettings.reactionsKey, store: LocalSettings.store) private var quickReactions = LocalSettings.defaultReactions
    /// Where "Add Reaction" is in the toolbar: the picker opens there.
    @ViewState private var addFrame = CGRect.zero

    var body: some View {
        if let message {
            let isOwnEditable = canModify && message.authorID == model.currentUserID
            let canEditInline: Bool = {
                guard isOwnEditable, case .editable = message.editInspection else { return false }
                return true
            }()
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            HStack(spacing: 1) {
                ForEach(LocalSettings.reactions(quickReactions), id: \.self) { emoji in
                    ToolbarButton(title: "React with \(emoji)", action: { model.react(message, emoji) }) { Text(emoji) }
                }
                ToolbarButton(title: "Add Reaction", action: { model.pickReaction(message, addFrame) }) { Image(systemName: colorScheme.outlineFace) }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("toolbar")) } action: { addFrame = $0 }
                ToolbarButton(title: "Reply", action: { model.actions?.reply(message) }) { Image(systemName: "arrowshape.turn.up.left") }
                if canCreateThread {
                    ToolbarButton(title: "Reply in Thread", action: { model.actions?.replyInThread(message) }) { Image(systemName: "text.bubble") }
                }
                if canEditInline {
                    ToolbarButton(title: "Edit", action: { model.actions?.edit(message) }) { Image(systemName: "pencil") }
                }
                more(message, isOwnModifiable: isOwnEditable)
            }
            .buttonStyle(.accessoryBar)
            .controlSize(.small)
            .padding(2)
            .background(Theme.card, in: shape)
            .overlay { shape.strokeBorder(Theme.border).allowsHitTesting(false) }
            .fixedSize()
            .coordinateSpace(.named("toolbar"))
        }
    }

    private func more(_ message: Message, isOwnModifiable: Bool) -> some View {
        Menu { moreItems(message, isOwnModifiable: isOwnModifiable) } label: {
            Image(systemName: "ellipsis").frame(width: 18, height: 20)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .help("More")
        .accessibilityLabel("More")
    }

    /// The order of the right-click menu. A section with nothing in it leaves no line.
    @ViewBuilder func moreItems(_ message: Message, isOwnModifiable: Bool) -> some View {
        let commands = model.commands(for: message)
        if canCreateThread {
            Section {
                Button("Reply in Thread", systemImage: "text.bubble") { model.actions?.replyInThread(message) }
            }
        }
        if message.kind == .poll, let actions = model.actions, actions.canRetractVote(message) || actions.canClosePoll(message) {
            Section {
                if actions.canRetractVote(message) {
                    Button("Retract Vote", systemImage: "arrow.uturn.backward") { actions.retractVote(message) }
                }
                if actions.canClosePoll(message) {
                    Button("Close Poll…", systemImage: "xmark.circle") { actions.closePoll(message) }
                }
            }
        }
        Section {
            Button("Copy Text", systemImage: "doc.on.doc") { message.copyText() }.disabled(!message.hasText)
            if message.firstPreviewableLink(siteURL: model.siteURL) != nil {
                Button("Copy Link", systemImage: "link") { message.copyLink(siteURL: model.siteURL) }
            }
            buttons(commands.filter { $0 == .copyLink }, message)
        }
        if commands.contains(where: { $0 != .copyLink }) {
            Section { buttons(commands.filter { $0 != .copyLink }, message) }
        }
        Section {
            if message.authorID == model.currentUserID, message.firstPreviewableLink(siteURL: model.siteURL) != nil,
               let toggle = model.actions?.setLinkPreviewHidden,
               message.hideLinkPreview || model.preview(for: message) != nil {
                let hide = !message.hideLinkPreview
                Button(hide ? "Remove Preview" : "Show Preview", systemImage: hide ? "eye.slash" : "link") {
                    toggle(hide, message)
                }
            }
            Button("Open in Browser", systemImage: "safari") { model.actions?.openInBrowser(message) }
        }
        if isOwnModifiable {
            Section {
                switch message.editInspection {
                case .editable:
                    Button("Edit", systemImage: "pencil") { model.actions?.edit(message) }
                case .webOnly:
                    Button("Edit on the Web…", systemImage: "safari") { model.actions?.openInBrowser(message) }
                case .unavailable:
                    EmptyView()
                }
                Button("Delete…", systemImage: "trash", role: .destructive) { model.actions?.delete(message) }
            }
        }
    }

    private func buttons(_ commands: [MessageCommand], _ message: Message) -> some View {
        ForEach(commands, id: \.self) { command in
            if command == .remind {
                Menu("Remind Me", systemImage: command.symbol) {
                    ForEach(ReminderPreset.offered(), id: \.self) { preset in
                        Button(preset.title) { model.actions?.remind(message, preset) }
                    }
                    Divider()
                    Button("Choose Date and Time…") { model.run(command, on: message) }
                }
            } else {
                Button(command.title, systemImage: command.symbol) { model.run(command, on: message) }
            }
        }
    }
}

/// Presses like our other plain buttons, and keeps the hover fill of the accessory bar beside it.
private struct ToolbarButton<Content: View>: View {
    let title: String
    let action: () -> Void
    @ViewBuilder let label: Content

    @ViewState private var isHovered = false

    var body: some View {
        Button(action: action) {
            label
                .foregroundStyle(.secondary)
                // As high as the menu beside these. Narrow, so that all of them fit the narrowest column.
                .frame(width: 31, height: 24)
                .background(.quaternary.opacity(isHovered ? 1 : 0), in: .rect(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

extension Message {
    /// Without HTML, a file's plain text is only its name.
    var hasText: Bool { !html.isEmpty || (kind != .image && kind != .file && !plainText.isEmpty) }

    func copyText(to pasteboard: NSPasteboard = .general) {
        guard hasText else { return }
        pasteboard.clearContents()
        pasteboard.setString(html.isEmpty ? plainText : MessageHTML.plainText(MessageHTML.parse(html)), forType: .string)
    }

    func copyLink(siteURL: URL? = nil, to pasteboard: NSPasteboard = .general) {
        guard let raw = firstPreviewableLink(siteURL: siteURL), let safe = LinkPreview.safeOpenURL(messageLink: raw) else { return }
        pasteboard.clearContents()
        pasteboard.setString(safe.absoluteString, forType: .string)
    }
}

// MARK: - Parts

private struct ReplyQuote: View {
    let quote: Message.Quote
    let name: String?
    let part: String
    let model: TranscriptModel
    var onOpen: () -> Void = {}

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Replying to \(name ?? quote.authorID)").font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(quote.preview.isEmpty ? "Attachment" : quote.preview).font(.system(size: 14)).lineLimit(2)
            }
            .foregroundStyle(.secondary)
            .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { PartHover(part: part, model: model) { Theme.hover.opacity($0 ? 0.7 : 0) } }
            .background(Theme.canvas)
            .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 2) }
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Replying to \(name ?? quote.authorID): \(quote.preview)")
        .accessibilityHint("Jumps to the quoted message")
    }
}

/// Faces and reply count under the first message of a thread. One height, so nothing moves when they arrive.
private struct ThreadLine: View {
    static let height: CGFloat = 28

    let message: Message
    let model: TranscriptModel

    var body: some View {
        let summary = model.threads[message.id]
        let isOpen = model.openThreadID == message.id
        let background = isOpen ? Theme.fill : Theme.card
        let count = summary.map { $0.replyCount == 1 ? "1 reply" : "\($0.replyCount) replies" }
        Button { model.actions?.openThread(message) } label: {
            HStack(spacing: 8) {
                if let summary {
                    let faces = summary.memberIDs.map { (user: model.users[$0], name: model.name(of: $0) ?? $0) }
                    if !faces.isEmpty {
                        AvatarStack(users: faces, size: 24, limit: 4, ring: background, load: model.load)
                    }
                } else {
                    HStack(spacing: -8) {
                        ForEach(0..<2, id: \.self) { _ in
                            Circle().fill(isOpen ? Theme.border : Theme.fill).frame(width: 24, height: 24)
                                .background(background, in: Circle().inset(by: -2))
                        }
                    }
                    .accessibilityHidden(true)
                }
                Text(count ?? "View thread").monospacedDigit()
            }
            .font(.system(size: 13, weight: isOpen ? .semibold : .regular))
            .foregroundStyle(isOpen ? Color.primary : Color.secondary)
            .padding(.leading, 4).padding(.trailing, 8)
            .frame(height: Self.height)
            .background {
                let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                if isOpen {
                    shape.fill(Theme.fill)
                } else {
                    // Not the open line's fill: on the row's own hover it does not show. The rings of the faces
                    // are this card color already.
                    PartHover(part: TranscriptModel.part(message.id, "thread"), model: model) { isOn in
                        shape.fill(Theme.card).overlay { shape.strokeBorder(Theme.border) }.opacity(isOn ? 1 : 0)
                    }
                    // Just outside, or the rings, as high as the line, cut the outline.
                    .padding(-1)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        // Also when it is open, and has no hover.
        .hasOwnClick()
        .padding(.leading, -4)
        .accessibilityLabel(count.map { "\($0), view thread" } ?? "View thread")
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

/// Down from the avatar, round the corner, to the thread line.
private nonisolated struct ThreadConnector: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY),
            radius: 12)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return path
    }
}

private struct ReactionChips: View {
    let message: Message
    let model: TranscriptModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        FlowLayout(spacing: 5) {
            ForEach(message.reactions) { reaction in
                let isMine = reaction.userIDs.contains(model.currentUserID)
                // Set only for a chip that changed on a row already on screen, and not by a key.
                let isMoving = model.movingChips.contains(TranscriptModel.chip(message.id, reaction.key))
                Button { model.react(message, reaction.value) } label: {
                    HStack(spacing: 4) {
                        if reaction.isCustom {
                            CustomEmoji(path: reaction.value, name: reaction.key, model: model)
                        } else {
                            Text(reaction.value)
                        }
                        Text("\(reaction.userIDs.count)").monospacedDigit()
                            .contentTransition(reduceMotion ? .opacity : .numericText(value: Double(reaction.userIDs.count)))
                            .animation(isMoving ? .swift(0.16) : nil, value: reaction.userIDs.count)
                    }
                    .font(.system(size: 12, weight: isMine ? .medium : .regular))
                    .foregroundStyle(isMine ? Theme.ownInk : Color.secondary)
                    .padding(.horizontal, 9)
                    .frame(height: 25)
                    .background(isMine ? Theme.ownFill : Theme.fill, in: .capsule)
                    .overlay {
                        PartHover(part: TranscriptModel.part(message.id, "reaction \(reaction.key)"), model: model) { isOn in
                            // Circular: a continuous capsule's inner border leaves a tick at each end.
                            Capsule(style: .circular).strokeBorder(isMine ? Theme.ownInk.opacity(0.4) : Theme.border).opacity(isOn ? 1 : 0)
                        }
                    }
                    .contentShape(.capsule)
                }
                .buttonStyle(PressStyle())
                .modifier(Entrance(isNew: isMoving, scale: 0.9, duration: 0.16))
                // Who reacted: the pointer gets a card from the transcript, VoiceOver the same words.
                .background { ChipAnchor(messageID: message.id, reaction: reaction, model: model) }
                .accessibilityLabel(model.chipLabel(reaction))
                .accessibilityHint(isMine ? "Removes your reaction" : "Adds your reaction")
                .accessibilityAddTraits(isMine ? .isSelected : [])
            }
        }
        .padding(.top, 1)
    }
}

struct CustomEmoji: View {
    let path: String
    let name: String
    let model: TranscriptModel
    var size: CGFloat = 14

    @ViewState private var loaded: CGImage?

    private var pixels: Int { max(48, Int(size) * 3) }

    var body: some View {
        Group {
            if let image = loaded ?? ImageStore.cached(path, maxPixels: pixels) {
                Image(decorative: image, scale: 1).resizable().scaledToFit().frame(width: size, height: size)
                    .modifier(Entrance(isNew: loaded != nil, duration: 0.2))
            } else {
                Text(":\(name):").font(.caption).lineLimit(1)
            }
        }
        .task {
            guard loaded == nil, path.hasPrefix("/"), let load = model.actions?.loadData else { return }
            loaded = await ImageStore.image(path, maxPixels: pixels, load: load)
        }
    }
}

struct FlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, origin) in zip(subviews, arrange(subviews, width: bounds.width).origins) {
            subview.place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += height + spacing
                height = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            height = max(height, size.height)
            widest = max(widest, x - spacing)
        }
        return (origins, CGSize(width: widest, height: y + height))
    }
}
