import RavenKit
import SwiftUI

/// The body of a message, from its untrusted HTML.
struct MessageContent: View {
    let id: String
    let html: String
    let isEdited: Bool
    let model: TranscriptModel
    let openInBrowser: () -> Void

    /// Parsed and cut to a size that is safe to lay out.
    final class Parsed {
        let blocks: [MessageHTML.Block]
        let isCut: Bool

        init(_ html: String) {
            // About ten pages of text. The parser takes a cut tag as it takes any broken HTML.
            let limit = 60_000
            let isLong = html.utf8.count > limit
            let blocks = MessageHTML.parse(isLong ? String(decoding: html.utf8.prefix(limit), as: UTF8.self) : html)
            var budget = 400
            self.blocks = Self.cut(blocks, budget: &budget)
            isCut = isLong || budget <= 0
        }

        /// Keeps blocks while there are lines left. A row a hundred screens high would stall drawing.
        private static func cut(_ blocks: [MessageHTML.Block], budget: inout Int) -> [MessageHTML.Block] {
            var kept: [MessageHTML.Block] = []
            for block in blocks {
                guard budget > 0 else { break }
                switch block {
                case .paragraph(let inlines), .heading(_, let inlines):
                    budget -= inlines.reduce(1) { $0 + $1.text.utf8.count { $0 == 0x0A } }
                    kept.append(budget > 0 ? block : .paragraph([.init("…")]))
                case .quote(let inner): kept.append(.quote(cut(inner, budget: &budget)))
                case .list(let ordered, let start, let items):
                    var keptItems: [[MessageHTML.Block]] = []
                    for item in items where budget > 0 {
                        budget -= item.isEmpty ? 1 : 0
                        keptItems.append(cut(item, budget: &budget))
                    }
                    kept.append(.list(ordered: ordered, start: start, items: keptItems))
                case .table(let header, let rows):
                    let columns = 12, height = 50
                    if rows.count > height || rows.contains(where: { $0.count > columns }) || header.count > columns { budget = 0 }
                    kept.append(.table(
                        header: Array(header.prefix(columns)), rows: rows.prefix(height).map { Array($0.prefix(columns)) }))
                    budget -= min(rows.count, height)
                case .image: budget -= 10; kept.append(block)
                case .code, .divider: budget -= 2; kept.append(block)
                }
            }
            return kept
        }
    }

    static let cache: NSCache<NSString, Parsed> = {
        let cache = NSCache<NSString, Parsed>()
        cache.countLimit = 2000
        return cache
    }()

    static func parsed(_ html: String) -> Parsed {
        if let parsed = cache.object(forKey: html as NSString) { return parsed }
        let parsed = Parsed(html)
        cache.setObject(parsed, forKey: html as NSString)
        return parsed
    }

    var body: some View {
        let parsed = Self.parsed(html)
        let pieces = Piece.pieces(parsed.blocks)
        let endsInText = if case .text = pieces.last { true } else { false }
        VStack(alignment: .leading, spacing: 4) {
            if Self.isJumbo(parsed.blocks), case .paragraph(let inlines) = parsed.blocks[0] {
                Text(inlines[0].text).font(.system(size: 34)).textSelection(.enabled)
                if isEdited { editedMark }
            } else {
                PieceList(pieces: pieces, style: style, editedMark: isEdited && endsInText)
                if isEdited, !endsInText { editedMark }
            }
            if parsed.isCut {
                HStack(spacing: 6) {
                    Text("This message is too long to show here.").foregroundStyle(.secondary)
                    Button("Open in Browser", action: openInBrowser).controlSize(.small).hasOwnClick()
                }
                .font(.callout)
            }
        }
        .font(.system(size: InlineStyle.size))
        // Links are text with an underline, not the accent color.
        .tint(.primary)
        .environment(\.openURL, OpenURLAction { url in open(url) })
    }

    private var editedMark: some View { Text("(edited)").font(.caption).foregroundStyle(.secondary) }

    private var style: InlineStyle { InlineStyle(messageID: id, model: model) }

    private func open(_ url: URL) -> OpenURLAction.Result {
        model.linkOpenedAt = ProcessInfo.processInfo.systemUptime
        switch url.scheme {
        case InlineStyle.channelScheme:
            if let id = url.absoluteString.dropFirst(InlineStyle.channelScheme.count + 1).removingPercentEncoding {
                model.actions?.openChannel(id)
            }
            return .handled
        case InlineStyle.spoilerScheme:
            model.opened.insert(style.spoilerKey)
            return .handled
        default: return .systemAction
        }
    }

    /// One to four emoji and nothing else, as in Raven.
    private static func isJumbo(_ blocks: [MessageHTML.Block]) -> Bool {
        guard blocks.count == 1, case .paragraph(let inlines) = blocks[0], inlines.count == 1,
              inlines[0].text.utf8.count <= 160, !inlines[0].isSpoiler, !inlines[0].isCode, inlines[0].target == nil
        else { return false }
        let characters = inlines[0].text.filter { !$0.isWhitespace }
        return (1...4).contains(characters.count) && characters.allSatisfy(\.isEmoji)
    }
}

extension Character {
    var isEmoji: Bool {
        guard let first = unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation || (first.properties.isEmoji && unicodeScalars.count > 1)
    }
}

/// Blocks as they are drawn: neighbouring lines of text become one `Text`, so a selection can span them.
private enum Piece {
    case text([MessageHTML.Block], isRightToLeft: Bool)
    case block(MessageHTML.Block)

    static func pieces(_ blocks: [MessageHTML.Block]) -> [Piece] {
        var pieces: [Piece] = []
        var lines: [MessageHTML.Block] = []
        var direction: Bool?
        func flush() {
            if !lines.isEmpty { pieces.append(.text(lines, isRightToLeft: direction ?? false)) }
            lines = []
            direction = nil
        }
        for block in blocks {
            switch block {
            case .paragraph(let inlines), .heading(_, let inlines):
                let own = isRightToLeft(inlines)
                if let own, let direction, own != direction { flush() }
                direction = direction ?? own
                lines.append(block)
            default:
                flush()
                pieces.append(.block(block))
            }
        }
        flush()
        return pieces
    }

    /// From the first letter that has a direction. Nil when there is none.
    static func isRightToLeft(_ inlines: [MessageHTML.Inline]) -> Bool? {
        for inline in inlines {
            if case .user = inline.target { continue }
            for scalar in inline.text.unicodeScalars where scalar.properties.isAlphabetic {
                return switch scalar.value {
                case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
                default: false
                }
            }
        }
        return nil
    }

    static func isRightToLeft(_ blocks: [MessageHTML.Block]) -> Bool {
        for block in blocks {
            switch block {
            case .paragraph(let inlines), .heading(_, let inlines):
                if let direction = isRightToLeft(inlines) { return direction }
            default: return false
            }
        }
        return false
    }
}

private struct PieceList: View {
    let pieces: [Piece]
    let style: InlineStyle
    var editedMark = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(pieces.indices, id: \.self) { index in
                switch pieces[index] {
                case .text(let lines, let isRightToLeft):
                    Text(style.string(lines, editedMark: editedMark && index == pieces.count - 1))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .reading(rightToLeft: isRightToLeft)
                case .block(let block): BlockView(block: block, style: style)
                }
            }
        }
    }
}

private extension View {
    /// The text's own direction, whatever the interface uses.
    func reading(rightToLeft: Bool) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
    }
}

private struct BlockView: View {
    let block: MessageHTML.Block
    let style: InlineStyle

    var body: some View {
        switch block {
        case .paragraph, .heading: EmptyView()
        case .code(let language, let code):
            CodeBlock(language: language, code: code, key: "code \(style.messageID) \(code.hashValue)", model: style.model)
        case .quote(let inner):
            PieceList(pieces: Piece.pieces(inner), style: style)
                .foregroundStyle(.secondary)
                .padding(.leading, 14)
                .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 2) }
                .reading(rightToLeft: Piece.isRightToLeft(inner))
        case .list(let isOrdered, let start, let items):
            // Wide enough for the last number, so all of them line up.
            let digits = isOrdered ? String(start + items.count - 1).count : 1
            VStack(alignment: .leading, spacing: 3) {
                ForEach(items.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(isOrdered ? "\(start + index)." : "•").monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: CGFloat(digits) * 8 + 8, alignment: .trailing)
                        PieceList(pieces: Piece.pieces(items[index]), style: style)
                    }
                }
            }
            .reading(rightToLeft: Piece.isRightToLeft(items.first ?? []))
        case .image(let path, let alt, let isGIF, let size):
            // The identity is the path's, so a reused row keeps nothing of the last picture.
            InlineImage(path: path, alt: alt, isGIF: isGIF, size: size.map { CGSize(width: $0.width, height: $0.height) }, model: style.model)
                .id(path)
        case .table(let header, let rows): TableBlock(header: header, rows: rows, style: style)
        case .divider: Divider().padding(.vertical, 4)
        }
    }
}

// MARK: - Inline text

/// Turns inline runs into an `AttributedString`.
private struct InlineStyle {
    // The parser lets only http, https and mailto through, so a message can't contain these.
    static let channelScheme = "x-raven-channel"
    static let spoilerScheme = "x-raven-spoiler"
    static let size: CGFloat = 14

    let messageID: String
    let model: TranscriptModel

    var spoilerKey: String { "spoiler \(messageID)" }

    func string(_ lines: [MessageHTML.Block], editedMark: Bool = false) -> AttributedString {
        var output = AttributedString()
        for (index, line) in lines.enumerated() {
            if index > 0 { output += AttributedString("\n") }
            switch line {
            case .paragraph(let inlines): output += string(inlines)
            case .heading(let level, let inlines):
                let size: CGFloat = level == 1 ? 17 : level == 2 ? 16 : 15
                output += string(inlines, font: .system(size: size, weight: .semibold))
            default: break
            }
        }
        if editedMark {
            var mark = AttributedString(" (edited)")
            mark.font = .caption
            mark.foregroundColor = .secondary
            output += mark
        }
        return output
    }

    func string(_ inlines: [MessageHTML.Inline], font: Font = .system(size: InlineStyle.size)) -> AttributedString {
        inlines.reduce(into: AttributedString()) { $0 += run($1, font: font) }
    }

    private func run(_ inline: MessageHTML.Inline, font: Font) -> AttributedString {
        if inline.isSpoiler, !model.opened.contains(spoilerKey) {
            // Different characters, not hidden ones: colour emoji would show through.
            var cover = AttributedString(String(inline.text.map { $0.isWhitespace ? $0 : "▒" }))
            // A bar: the bare characters look like letters the font does not have.
            cover.foregroundColor = .clear
            cover.backgroundColor = Theme.border
            cover.link = URL(string: Self.spoilerScheme + ":show")
            return cover
        }
        var run = AttributedString(inline.text)
        var font = inline.isCode ? Font.system(size: 13, design: .monospaced) : font
        if inline.isBold { font = font.weight(.semibold) }
        if inline.isItalic { font = font.italic() }
        if inline.isCode {
            run.backgroundColor = Theme.fill
            run.foregroundColor = .secondary
        }
        if inline.isStruck { run.strikethroughStyle = .single }
        if inline.isUnderlined { run.underlineStyle = .single }
        if inline.isHighlighted { run.backgroundColor = Theme.highlight }
        switch inline.target {
        case nil: break
        case .link(let url):
            run.link = url
            run.foregroundColor = .primary
            run.underlineStyle = Text.LineStyle(color: .secondary.opacity(0.7))
        case .user(let id):
            run.characters = AttributedString(model.name(of: id).map { "@" + $0 } ?? inline.text).characters
            font = font.weight(.medium)
            if id == model.currentUserID {
                run.foregroundColor = Theme.mentionInk
                run.backgroundColor = Theme.mentionFill
            }
        case .channel(let id):
            run.characters = AttributedString(model.channelNames[id].map { "#" + $0 } ?? inline.text).characters
            run.foregroundColor = .primary
            font = font.weight(.medium)
            if !inline.isHighlighted { run.backgroundColor = Theme.fill }
            run.link = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
                .flatMap { URL(string: "\(Self.channelScheme):\($0)") }
        }
        run.font = font
        return run
    }
}

// MARK: - Blocks

private struct CodeBlock: View {
    let language: String?
    let code: String
    let key: String
    let model: TranscriptModel

    @ViewState private var didCopy = false
    @ViewState private var wasClicked = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let foldedLines = 16, unfoldedLimit = 24, maximumLines = 1000, maximumColumns = 1000

    var body: some View {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        let canFold = lines.count > Self.unfoldedLimit
        let isOpen = model.opened.contains(key)
        let shown = lines.prefix(canFold && !isOpen ? Self.foldedLines : Self.maximumLines)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ScrollView(.horizontal) {
                    Text(shown.map { $0.count > Self.maximumColumns ? $0.prefix(Self.maximumColumns) + "…" : $0 }.joined(separator: "\n"))
                        .font(.system(size: 12, design: .monospaced))
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .fixedSize()
                        .padding(12)
                        .padding(.trailing, 30)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                if canFold {
                    Divider()
                    Button(isOpen ? "Show less" : "Show all \(lines.count) lines") {
                        if isOpen { model.opened.remove(key) } else { model.opened.insert(key) }
                    }
                    .controlSize(.small)
                    .hasOwnClick()
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.codeFill, in: shape)
        .overlay { shape.strokeBorder(Theme.border).allowsHitTesting(false) }
        .overlay(alignment: .topTrailing) { copyButton.hasOwnClick() }
        .padding(.vertical, 2)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.map { "Code, \($0)" } ?? "Code")
    }

    private var copyButton: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            wasClicked = Motion.isClick(NSApp.currentEvent?.type)
            didCopy = true
        } label: {
            Image(systemName: didCopy ? "checkmark" : "square.on.square")
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .animation(wasClicked ? .swift(0.2) : nil, value: didCopy)
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .padding(6)
        .help("Copy code")
        .accessibilityLabel(didCopy ? "Copied" : "Copy code")
        .task(id: didCopy) {
            guard didCopy else { return }
            try? await Task.sleep(for: .seconds(1.5))
            didCopy = false
        }
    }
}

private struct TableBlock: View {
    let header: [[MessageHTML.Inline]]
    let rows: [[[MessageHTML.Inline]]]
    let style: InlineStyle

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                if !header.isEmpty {
                    line(header, font: .system(size: InlineStyle.size, weight: .semibold), background: Theme.codeFill)
                }
                ForEach(rows.indices, id: \.self) { index in
                    if index > 0 || !header.isEmpty { Divider().gridCellUnsizedAxes(.horizontal) }
                    line(rows[index], font: .system(size: InlineStyle.size))
                }
            }
            .fixedSize()
            .clipShape(.rect(cornerRadius: 8, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.border) }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func line(_ cells: [[MessageHTML.Inline]], font: Font, background: Color = .clear) -> some View {
        GridRow {
            ForEach(cells.indices, id: \.self) { index in
                CappedWidth(limit: 280) { Text(style.string(cells[index], font: font)).textSelection(.enabled) }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(background)
            }
        }
    }
}

/// As wide as the content, up to a limit where text wraps. A flexible frame can't do that in a horizontal scroll view.
struct CappedWidth: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let width = min(content.sizeThatFits(.unspecified).width, limit)
        return content.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// An image inside the HTML. Loads only from the site and from the GIF services Raven uses:
/// any other address would tell a stranger who reads the message, and when.
private struct InlineImage: View {
    let path: String
    let alt: String?
    let isGIF: Bool
    let size: CGSize?
    let model: TranscriptModel

    /// Read from the file, for a GIF whose message does not say.
    @ViewState private var loadedSize: CGSize?

    var body: some View {
        if MessageContent.isKnownGIFHost(path) {
            gif
        } else if path.hasPrefix("/") {
            if isGIF || MessageContent.isGIFFile(path) {
                gif
            } else {
                RemoteImage(path: path, label: alt ?? "image", declaredSize: nil, model: model).hasOwnClick()
            }
        } else if let url = URL(string: path) {
            Link(destination: url) {
                HStack(spacing: 5) {
                    Image(systemName: "photo")
                    Text(alt ?? "Image on \(url.host() ?? "the web")")
                }
            }
        }
    }

    /// The box is known before the file is, so the row keeps its height.
    private var gif: some View {
        let box = RemoteImage.box(for: size ?? AnimationStore.size(of: path) ?? loadedSize)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return AnimatedImage(path: path, label: alt ?? "GIF", maxPixels: RemoteImage.pixels) { path in
            let data = try await model.load(path)
            if size == nil { loadedSize = AnimationStore.noteSize(of: data, for: path) }
            return data
        }
        .aspectRatio(box.width / box.height, contentMode: .fit)
        .frame(maxWidth: box.width, maxHeight: box.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.border).allowsHitTesting(false) }
        .hasOwnClick()
    }
}

extension MessageContent {
    /// The GIF services Raven uses: Klipy now, Tenor in old messages.
    static func isKnownGIFHost(_ path: String) -> Bool {
        guard let url = URL(string: path), url.scheme?.lowercased() == "https", let host = url.host()?.lowercased()
        else { return false }
        return ["media.tenor.com", "static.klipy.com", "static1.klipy.com", "static2.klipy.com"].contains(host)
    }

    static func isGIFFile(_ path: String) -> Bool {
        path.prefix { $0 != "?" && $0 != "#" }.lowercased().hasSuffix(".gif")
    }
}
