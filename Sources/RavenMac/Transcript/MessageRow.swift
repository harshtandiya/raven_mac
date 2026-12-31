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
                SystemMessage(text: item.message.plainText)
            } else {
                MessageRow(rowID: row.id, item: item, date: date, isFirst: isFirst, model: model)
            }
        }
    }
}

private struct DaySeparator: View {
    let date: Date

    var body: some View {
        HStack(spacing: 10) {
            line
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).fixedSize()
            line
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var line: some View { Rectangle().fill(.separator).frame(height: 1) }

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
        HStack(spacing: 8) {
            Rectangle().fill(.red.opacity(0.6)).frame(height: 1)
            Text("New").font(.caption.weight(.semibold)).foregroundStyle(.red)
        }
        .padding(.horizontal, 16).padding(.top, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("New messages")
        .accessibilityAddTraits(.isHeader)
    }
}

private struct SystemMessage: View {
    let text: String

    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 58).padding(.vertical, 5)
    }
}

private struct MessageRow: View {
    let rowID: String
    let item: TranscriptItem
    let date: Date
    let isFirst: Bool
    let model: TranscriptModel

    private var message: Message { item.message }

    var body: some View {
        let author = model.users[message.authorID]
        let name = author?.fullName ?? message.authorID
        HStack(alignment: .top, spacing: 10) {
            ZStack(alignment: .topLeading) {
                // Holds the column open: a frame around nothing takes no space.
                Color.clear.frame(height: 0)
                if isFirst {
                    AvatarView(user: author, name: name, size: 32) { path in
                        guard let load = model.actions?.loadData else { throw CancellationError() }
                        return try await load(path)
                    }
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
        .padding(.horizontal, 16)
        .padding(.top, isFirst ? 9 : 2).padding(.bottom, 3)
        .frame(minHeight: 24, alignment: .top)
        .background { HoverHighlight(rowID: rowID, model: model) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel(name))
        .accessibilityAction(named: "Reply") { if item.state == .sent { model.actions?.reply(message) } }
        .accessibilityActions { if message.hasText { Button("Copy Text") { message.copyText() } } }
    }

    private func header(_ name: String, isBot: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(name).font(.body.weight(.semibold)).lineLimit(1)
            if isBot {
                Text("Bot").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 3))
            }
            Text(date, format: .dateTime.hour().minute())
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .help(date.formatted(date: .complete, time: .standard))
        }
    }

    @ViewBuilder private var content: some View {
        if message.isForwarded {
            Label("Forwarded", systemImage: "arrowshape.turn.up.right").font(.caption).foregroundStyle(.secondary)
        }
        if let quote = message.quote {
            ReplyQuote(quote: quote, name: model.users[quote.authorID]?.fullName)
        }
        switch message.kind {
        case .text, .system: text
        case .image:
            if let path = message.thumbnailPath ?? message.filePath {
                RemoteImage(
                    path: path, fullPath: message.filePath, label: message.safeFileName,
                    declaredSize: message.imageSize, model: model)
            }
            text
        case .file:
            FileCard(message: message, model: model)
            text
        case .poll: notice("Poll", "chart.bar")
        case .voice: notice("Voice message", "waveform")
        case .location: notice("Location", "mappin.and.ellipse")
        case .contact: notice("Contact", "person.crop.circle")
        case .unknown: notice("This message can't be shown here", "questionmark.bubble")
        }
        if !message.reactions.isEmpty { ReactionChips(message: message, model: model) }
        if message.isThread {
            Button { model.actions?.openThread(message) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "bubble.left.and.bubble.right").imageScale(.small)
                    Text("View thread")
                }
                .font(.callout.weight(.medium))
            }
            .buttonStyle(.link)
        }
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
            Button("Open in browser") { model.actions?.openInBrowser(message) }.buttonStyle(.link).fixedSize()
        }
    }

    private func failure(_ reason: String) -> some View {
        HStack(spacing: 8) {
            Label(reason.isEmpty ? "Not sent" : "Not sent. \(reason)", systemImage: "exclamationmark.circle.fill")
                .foregroundStyle(.red).lineLimit(2)
            Button("Retry") { model.actions?.retry(item) }.buttonStyle(.link)
            Button("Discard") { model.actions?.discard(item) }.buttonStyle(.link)
        }
        .font(.callout)
    }

    private func accessibilityLabel(_ name: String) -> String {
        let state = switch item.state {
        case .sent: ""
        case .sending: ", sending"
        case .failed: ", not sent"
        }
        return "\(name), \(date.formatted(date: .omitted, time: .shortened))\(state). \(message.plainText.prefix(300))"
    }
}

// MARK: - Hover
// Separate views, so moving the pointer redraws only these and not the message.

private struct HoverHighlight: View {
    let rowID: String
    let model: TranscriptModel

    var body: some View { Color.primary.opacity(model.hoveredID == rowID ? 0.04 : 0) }
}

private struct GutterTime: View {
    let rowID: String
    let date: Date
    let model: TranscriptModel

    var body: some View {
        if model.hoveredID == rowID {
            Text(date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                .font(.caption2).monospacedDigit().foregroundStyle(.tertiary).fixedSize()
                .padding(.top, 2)
                .accessibilityHidden(true)
        }
    }
}

/// One for the whole transcript. It lies over the table, so it can stand out of its row.
struct HoverToolbar: View {
    let message: Message?
    let model: TranscriptModel

    private static let quickReactions = ["👍", "❤️", "😂", "🎉", "👀"]
    private static let moreReactions = [
        "✅", "🙏", "🙌", "👏", "🔥", "💯", "🚀", "😄", "😊", "😍", "🤔", "😅", "😢", "😮", "👎", "💪", "➕", "⭐️",
    ]

    var body: some View {
        if let message {
            HStack(spacing: 0) {
                ForEach(Self.quickReactions, id: \.self) { emoji in
                    button("React with \(emoji)", action: { model.actions?.react(message, emoji) }) { Text(emoji) }
                }
                Divider().frame(height: 14)
                button("Reply", action: { model.actions?.reply(message) }) { Image(systemName: "arrowshape.turn.up.left") }
                more(message)
            }
            .buttonStyle(.accessoryBar)
            .controlSize(.small)
            .padding(1)
            // The default continuous curve leaves a stray tick at each end of the outline.
            .background(.background, in: Capsule(style: .circular))
            .overlay { Capsule(style: .circular).strokeBorder(.separator).allowsHitTesting(false) }
            .fixedSize()
        }
    }

    private func more(_ message: Message) -> some View {
        Menu {
            // A submenu, not a palette: a menu always draws text items.
            Menu("Add Reaction", systemImage: "face.smiling") {
                ForEach(Self.moreReactions, id: \.self) { emoji in
                    Button(emoji) { model.actions?.react(message, emoji) }
                }
            }
            Button("Copy Text", systemImage: "doc.on.doc") { message.copyText() }.disabled(!message.hasText)
            Button("Open in Browser", systemImage: "safari") { model.actions?.openInBrowser(message) }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .help("More")
        .accessibilityLabel("More")
    }

    private func button(_ title: String, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action, label: label)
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
}

// MARK: - Parts

private struct ReplyQuote: View {
    let quote: Message.Quote
    let name: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name ?? quote.authorID).font(.caption.weight(.semibold))
            Text(quote.preview.isEmpty ? "Attachment" : quote.preview).font(.callout).lineLimit(2)
        }
        .foregroundStyle(.secondary)
        .padding(.leading, 11)
        .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3) }
        .accessibilityElement(children: .combine)
        .padding(.vertical, 1)
        .accessibilityLabel("Replying to \(name ?? quote.authorID): \(quote.preview)")
    }
}

private struct FileCard: View {
    let message: Message
    let model: TranscriptModel

    var body: some View {
        let name = message.safeFileName
        GroupBox {
            HStack(spacing: 10) {
                Image(systemName: "doc").font(.title3).foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(name)
                    Text(kind(of: name)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if let path = message.filePath, let load = model.actions?.loadData {
                    SaveButton(path: path, name: name, loadData: load).controlSize(.small)
                }
            }
            .padding(4)
        }
        .frame(maxWidth: 360)
    }

    private func kind(of name: String) -> String {
        let type = (name as NSString).pathExtension
        return type.isEmpty || type.count > 8 ? "File" : "\(type.uppercased()) file"
    }
}

private struct ReactionChips: View {
    let message: Message
    let model: TranscriptModel

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(message.reactions) { reaction in
                let isMine = reaction.userIDs.contains(model.currentUserID)
                Toggle(isOn: Binding(get: { isMine }, set: { _ in model.actions?.react(message, reaction.value) })) {
                    HStack(spacing: 4) {
                        if reaction.isCustom {
                            CustomEmoji(path: reaction.value, name: reaction.key, model: model)
                        } else {
                            Text(reaction.value)
                        }
                        Text("\(reaction.userIDs.count)").monospacedDigit()
                    }
                }
                .toggleStyle(.button)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .help(names(reaction))
                .accessibilityLabel("\(reaction.key), \(reaction.userIDs.count)")
                .accessibilityHint(isMine ? "Removes your reaction" : "Adds your reaction")
            }
        }
    }

    private func names(_ reaction: Reaction) -> String {
        let names = reaction.userIDs.prefix(20).map { $0 == model.currentUserID ? "You" : model.name(of: $0) ?? $0 }
        let more = reaction.userIDs.count - names.count
        return names.formatted(.list(type: .and)) + (more > 0 ? " +\(more)" : "")
    }
}

private struct CustomEmoji: View {
    let path: String
    let name: String
    let model: TranscriptModel

    @ViewState private var loaded: CGImage?

    var body: some View {
        Group {
            if let image = loaded ?? ImageStore.cached(path, maxPixels: 48) {
                Image(decorative: image, scale: 1).resizable().scaledToFit().frame(width: 14, height: 14)
            } else {
                Text(":\(name):").font(.caption).lineLimit(1)
            }
        }
        .task {
            guard loaded == nil, path.hasPrefix("/"), let load = model.actions?.loadData else { return }
            loaded = await ImageStore.image(path, maxPixels: 48, load: load)
        }
    }
}

private struct FlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, origin) in zip(subviews, arrange(subviews, width: bounds.width).origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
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
