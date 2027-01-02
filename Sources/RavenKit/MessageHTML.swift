import Foundation

/// Raven message HTML turned into plain values the UI can draw. Pure, never loads anything.
///
/// The input is untrusted: the server stores it as sent. Every path here is a single pass over the
/// bytes, and nesting has a fixed limit, so no input can crash it or make it slow.
public enum MessageHTML {
    public static func parse(_ html: String) -> [Block] {
        var builder = Builder()
        var tokenizer = Tokenizer(html)
        tokenizer.run(into: &builder)
        return builder.finish()
    }

    /// Plain composer text and mentions recovered from message HTML when editing here cannot lose formatting.
    public struct EditableDraft: Sendable, Equatable {
        public var text: String
        public var mentions: [Mention]

        public init(text: String, mentions: [Mention] = []) {
            self.text = text
            self.mentions = mentions
        }
    }

    public enum EditInspection: Sendable, Equatable {
        case editable(EditableDraft)
        /// Valid text with formatting or structures our composer cannot preserve (headings, nested lists, tables).
        case webOnly
        /// Empty text, whitespace only, or contains inline media (image, GIF, custom emoji).
        case unavailable
    }

    /// Converts HTML to composer text + mentions, runs it back through `compose(_:mentions:)`, parses both and compares.
    /// Equal means safe to edit inline; anything lossy falls back to `webOnly`, and empty/media HTML is `unavailable`.
    public static func editableDraft(from html: String) -> EditableDraft? {
        if case .editable(let draft) = inspectForEdit(html) { return draft }
        return nil
    }

    public static func inspectForEdit(_ html: String) -> EditInspection {
        var builder = Builder()
        var tokenizer = Tokenizer(html)
        tokenizer.run(into: &builder)
        let blocks = builder.finish()
        guard !blocks.isEmpty else { return .unavailable }
        if builder.hasInlineImage { return .unavailable }
        if builder.hasUnsupportedMarkup { return .webOnly }
        guard let draft = EditorRoundTrip.draft(from: blocks) else { return .webOnly }
        if draft.text.allSatisfy(\.isWhitespace) { return .unavailable }
        // Saving trims the edges as sending does, so the comparison has to as well.
        let (text, mentions) = Mention.trimming(draft.text, mentions: draft.mentions)
        let composed = compose(text, mentions: mentions)
        let reparsed = parse(composed)
        guard EditorRoundTrip.equal(blocks, reparsed) else { return .webOnly }
        return .editable(draft)
    }

    /// Plain composer text to message HTML: escapes it, keeps line breaks, links bare URLs.
    /// Also the markers of `Formatting`. Shapes match what Raven's own editor sends.
    public static func escape(_ text: String) -> String { Composer.html(from: text) }

    /// Plain composer text plus picked `@user` / `#channel` mentions to message HTML.
    /// With no mentions, matches `escape(_:)` exactly. Mentions inside code fences or inline code stay plain text.
    public static func compose(_ text: String, mentions: [Mention]) -> String {
        let valid = Mention.sanitized(mentions, in: text)
        guard !valid.isEmpty else { return escape(text) }
        return Composer.html(from: text, mentions: valid)
    }

    /// Text for the clipboard. Lines of the message are lines here too.
    public static func plainText(_ blocks: [Block]) -> String {
        blocks.map { block in
            switch block {
            case .paragraph(let inlines), .heading(_, let inlines): inlines.map(\.text).joined()
            case .code(_, let code): code
            case .quote(let inner): prefixed(plainText(inner), first: "> ", rest: "> ")
            case .list(let ordered, let start, let items):
                items.enumerated().map { index, item in
                    let marker = ordered ? "\(start + index). " : "- "
                    return prefixed(plainText(item), first: marker, rest: String(repeating: " ", count: marker.count))
                }.joined(separator: "\n")
            case .image(let path, let alt, _, _): alt ?? path
            case .table(let header, let rows):
                ((header.isEmpty ? [] : [header]) + rows)
                    .map { $0.map { $0.map(\.text).joined() }.joined(separator: "\t") }.joined(separator: "\n")
            case .divider: "---"
            }
        }.joined(separator: "\n")
    }

    private static func prefixed(_ text: String, first: String, rest: String) -> String {
        first + text.replacing("\n", with: "\n" + rest)
    }

    public enum Block: Sendable, Hashable {
        /// Empty for a blank line the author typed. Paragraphs stack without a gap, as in Raven.
        case paragraph([Inline])
        case heading(level: Int, [Inline])
        case code(language: String?, String)
        case quote([Block])
        case list(ordered: Bool, start: Int, items: [[Block]])
        /// `isGIF` is Raven's own mark on a GIF, and `size` is what the `width` and `height` attributes say.
        case image(path: String, alt: String?, isGIF: Bool = false, size: ImageSize? = nil)
        case table(header: [[Inline]], rows: [[[Inline]]])
        case divider
    }

    public struct ImageSize: Sendable, Hashable {
        public var width, height: Double

        public init(width: Double, height: Double) {
            self.width = width
            self.height = height
        }
    }

    public struct Inline: Sendable, Hashable {
        public enum Target: Sendable, Hashable {
            /// Only http, https and mailto. Other schemes stay plain text.
            case link(URL)
            case user(id: String)
            case channel(id: String)
        }
        public var text: String
        public var isBold = false
        public var isItalic = false
        public var isStruck = false
        public var isUnderlined = false
        public var isCode = false
        /// `||text||` in Raven: hidden until the reader clicks it.
        public var isSpoiler = false
        /// `<mark>`.
        public var isHighlighted = false
        public var target: Target?
        /// The address of a link as its `href` has it, where `URL` writes it another way, such as "ü" as "%C3%BC".
        public var writtenLink: String?

        public init(_ text: String) { self.text = text }

        fileprivate func hasSameStyle(as other: Inline) -> Bool {
            isBold == other.isBold && isItalic == other.isItalic && isStruck == other.isStruck
                && isUnderlined == other.isUnderlined && isCode == other.isCode
                && isSpoiler == other.isSpoiler && isHighlighted == other.isHighlighted && target == other.target
                && writtenLink == other.writtenLink
        }
    }

    /// The one place that decides which links are live.
    public static func safeLink(_ href: String) -> URL? {
        let cleaned = cleanedLink(href)
        guard cleaned.utf8.count <= 8192, let url = URL(string: cleaned), let scheme = url.scheme?.lowercased()
        else { return nil }
        switch scheme {
        case "http", "https": return url.host()?.isEmpty == false ? url : nil
        case "mailto": return url
        default: return nil
        }
    }

    /// Browsers ignore control characters inside a URL, so drop them before looking at the scheme.
    private static func cleanedLink(_ href: String) -> String {
        String(String.UnicodeScalarView(href.unicodeScalars.filter { $0.value > 0x1F && $0.value != 0x7F }))
            .trimmingCharacters(in: .whitespaces)
    }

    /// Nil where `url` says it as `href` does.
    fileprivate static func written(_ href: String, as url: URL) -> String? {
        let cleaned = cleanedLink(href)
        return cleaned == url.absoluteString ? nil : cleaned
    }

    /// Site paths and http(s) addresses. `data:`, `file:` and the rest are not images we load.
    static func safeImagePath(_ source: String) -> String? {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if source.hasPrefix("/"), !source.hasPrefix("//") { return source }
        guard let url = safeLink(source), url.scheme?.lowercased() != "mailto" else { return nil }
        return source
    }
}

// MARK: - Tokenizer

private struct Tag {
    var name: String
    var isClosing = false
    var isSelfClosing = false
    var attributes: [(name: String, value: String)] = []

    subscript(_ name: String) -> String? { attributes.first { $0.name == name }?.value }
}

private struct Tokenizer {
    let bytes: [UInt8]
    var index = 0

    /// Elements whose whole content is dropped, up to the matching close tag.
    static let dropped: Set<String> = [
        "script", "style", "iframe", "object", "svg", "math", "template", "title", "noembed", "noframes", "textarea",
    ]

    init(_ html: String) { bytes = Array(html.utf8) }

    mutating func run(into builder: inout MessageHTML.Builder) {
        while index < bytes.count {
            let textStart = index
            while index < bytes.count, bytes[index] != UInt8(ascii: "<") { index += 1 }
            if index > textStart { builder.text(Entities.decode(bytes[textStart..<index])) }
            guard index < bytes.count else { return }
            markup(into: &builder)
        }
    }

    private mutating func markup(into builder: inout MessageHTML.Builder) {
        let start = index
        let next = byte(at: start + 1)
        if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") {
            builder.noteUnsupportedMarkup()
            if bytes[start...].starts(with: Array("<!--".utf8)) {
                index = end(of: Array("-->".utf8), from: start + 4)
            } else {
                index = end(of: [UInt8(ascii: ">")], from: start + 2)
            }
            return
        }
        let isClosing = next == UInt8(ascii: "/")
        guard let first = byte(at: start + (isClosing ? 2 : 1)), first.isLetter else {
            builder.text([UInt8(ascii: "<")])
            index = start + 1
            return
        }
        guard let tag = tag(from: start + (isClosing ? 2 : 1), isClosing: isClosing) else {
            // No tag can end after this point, so the rest is what someone typed, not markup.
            builder.text(Entities.decode(bytes[start...]))
            index = bytes.count
            return
        }
        if Self.dropped.contains(tag.name) {
            let isEmpty = tag.isSelfClosing && ["svg", "math"].contains(tag.name)
            if !tag.isClosing { builder.noteUnsupportedMarkup() }
            if !tag.isClosing, !isEmpty { skipContent(of: tag.name) }
        } else if tag.isClosing {
            builder.close(tag.name)
        } else {
            builder.open(tag)
        }
    }

    /// Reads one tag and moves past its `>`. Returns nil when it never ends.
    private mutating func tag(from start: Int, isClosing: Bool) -> Tag? {
        var cursor = start
        while let byte = byte(at: cursor), !byte.endsTagName { cursor += 1 }
        var tag = Tag(name: lowercased(start..<cursor), isClosing: isClosing)
        while let byte = byte(at: cursor) {
            if byte == UInt8(ascii: ">") {
                index = cursor + 1
                return tag
            }
            if byte == UInt8(ascii: "/") {
                tag.isSelfClosing = self.byte(at: cursor + 1) == UInt8(ascii: ">")
                cursor += 1
                continue
            }
            if byte.isSpace {
                cursor += 1
                continue
            }
            let nameStart = cursor
            cursor += 1
            while let byte = self.byte(at: cursor), !byte.endsTagName, byte != UInt8(ascii: "=") { cursor += 1 }
            let name = nameStart..<cursor
            var afterName = cursor
            while let byte = self.byte(at: afterName), byte.isSpace { afterName += 1 }
            var value = cursor..<cursor
            if self.byte(at: afterName) == UInt8(ascii: "=") {
                cursor = afterName + 1
                while let byte = self.byte(at: cursor), byte.isSpace { cursor += 1 }
                if let quote = self.byte(at: cursor), quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                    let valueStart = cursor + 1
                    guard let valueEnd = bytes[valueStart...].firstIndex(of: quote) else { return nil }
                    value = valueStart..<valueEnd
                    cursor = valueEnd + 1
                } else {
                    let valueStart = cursor
                    while let byte = self.byte(at: cursor), !byte.isSpace, byte != UInt8(ascii: ">") { cursor += 1 }
                    value = valueStart..<cursor
                }
            } else {
                cursor = afterName
            }
            // No real tag has more; the limit keeps lookups cheap.
            if !isClosing, tag.attributes.count < 32 {
                let text = String(decoding: Entities.decode(bytes[value], inAttribute: true), as: UTF8.self)
                tag.attributes.append((lowercased(name), text))
            }
        }
        return nil
    }

    private mutating func skipContent(of name: String) {
        let close = Array("</\(name)".utf8)
        while index < bytes.count {
            guard let start = bytes[index...].firstIndex(of: UInt8(ascii: "<")) else { break }
            index = start + 1
            guard start + close.count <= bytes.count,
                  zip(bytes[start...], close).allSatisfy({ $0.lowercase == $1 }),
                  byte(at: start + close.count)?.endsTagName ?? true
            else { continue }
            index = end(of: [UInt8(ascii: ">")], from: start + close.count)
            return
        }
        index = bytes.count
    }

    private func end(of marker: [UInt8], from start: Int) -> Int {
        var cursor = start
        while cursor + marker.count <= bytes.count {
            if bytes[cursor...].starts(with: marker) { return cursor + marker.count }
            cursor += 1
        }
        return bytes.count
    }

    private func byte(at index: Int) -> UInt8? { index < bytes.count ? bytes[index] : nil }

    private func lowercased(_ range: Range<Int>) -> String {
        String(decoding: bytes[range].prefix(64).map(\.lowercase), as: UTF8.self)
    }
}

private extension UInt8 {
    var isSpace: Bool { self == 0x20 || (self >= 0x09 && self <= 0x0D && self != 0x0B) }
    var isDigit: Bool { self >= 0x30 && self <= 0x39 }
    var isLetter: Bool { (0x41...0x5A).contains(self) || (0x61...0x7A).contains(self) }
    var endsTagName: Bool { isSpace || self == UInt8(ascii: ">") || self == UInt8(ascii: "/") }
    var lowercase: UInt8 { (0x41...0x5A).contains(self) ? self + 0x20 : self }
}

// MARK: - Entities

private enum Entities {
    static func decode(_ source: ArraySlice<UInt8>, inAttribute: Bool = false) -> [UInt8] {
        guard source.contains(UInt8(ascii: "&")) else { return Array(source) }
        var output: [UInt8] = []
        output.reserveCapacity(source.count)
        var index = source.startIndex
        while index < source.endIndex {
            guard source[index] == UInt8(ascii: "&") else {
                output.append(source[index])
                index += 1
                continue
            }
            if let (text, end) = reference(in: source, at: index + 1, inAttribute: inAttribute) {
                output.append(contentsOf: text.utf8)
                index = end
            } else {
                output.append(UInt8(ascii: "&"))
                index += 1
            }
        }
        return output
    }

    /// Reads what follows `&`. Looks at a short, fixed number of bytes for names.
    private static func reference(
        in source: ArraySlice<UInt8>, at start: Int, inAttribute: Bool
    ) -> (String, end: Int)? {
        func byte(_ index: Int) -> UInt8? { index < source.endIndex ? source[index] : nil }
        if byte(start) == UInt8(ascii: "#") {
            let isHex = byte(start + 1).map { $0.lowercase == UInt8(ascii: "x") } ?? false
            let digits = start + (isHex ? 2 : 1)
            var cursor = digits
            var value: UInt32 = 0
            while let digit = byte(cursor).flatMap({ Character(UnicodeScalar($0)).hexDigitValue }), isHex || digit < 10 {
                value = min(value * (isHex ? 16 : 10) + UInt32(digit), 0x11_0000)
                cursor += 1
            }
            guard cursor > digits else { return nil }
            return (scalar(value), byte(cursor) == UInt8(ascii: ";") ? cursor + 1 : cursor)
        }
        var cursor = start
        while cursor < start + 32, let next = byte(cursor), next.isLetter || next.isDigit { cursor += 1 }
        let name = String(decoding: source[start..<cursor], as: UTF8.self)
        guard let text = named[name] else { return nil }
        if byte(cursor) == UInt8(ascii: ";") { return (text, cursor + 1) }
        // Old pages leave out the semicolon on these. In a URL, `&lt=1` is a parameter.
        guard ["amp", "lt", "gt", "quot", "nbsp"].contains(name),
              !(inAttribute && byte(cursor) == UInt8(ascii: "=")) else { return nil }
        return (text, cursor)
    }

    private static func scalar(_ value: UInt32) -> String {
        switch value {
        case 0x80...0x9F:  // Windows-1252, as browsers read it.
            String(bytes: [UInt8(value)], encoding: .windowsCP1252) ?? "\u{FFFD}"
        case 0x09, 0x0A, 0x0D: String(UnicodeScalar(UInt8(value)))
        case 1..<0x20, 0x7F: ""
        case 0: "\u{FFFD}"
        default: UnicodeScalar(value).map { String($0) } ?? "\u{FFFD}"
        }
    }

    private static let named: [String: String] = {
        var table = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "AMP": "&", "LT": "<", "GT": ">",
            "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’", "sbquo": "‚", "ldquo": "“", "rdquo": "”",
            "bdquo": "„", "hellip": "…", "bull": "•", "dagger": "†", "Dagger": "‡", "permil": "‰", "prime": "′",
            "Prime": "″", "lsaquo": "‹", "rsaquo": "›", "euro": "€", "trade": "™", "larr": "←", "uarr": "↑",
            "rarr": "→", "darr": "↓", "harr": "↔", "rArr": "⇒", "lArr": "⇐", "hArr": "⇔", "minus": "−",
            "le": "≤", "ge": "≥", "ne": "≠", "asymp": "≈", "equiv": "≡", "infin": "∞", "sum": "∑", "prod": "∏",
            "radic": "√", "part": "∂", "int": "∫", "check": "✓", "cross": "✗", "star": "☆", "starf": "★",
            "hearts": "♥", "spades": "♠", "clubs": "♣", "diams": "♦", "ensp": "\u{2002}", "emsp": "\u{2003}",
            "thinsp": "\u{2009}", "zwj": "\u{200D}", "zwnj": "\u{200C}", "lrm": "\u{200E}", "rlm": "\u{200F}",
            "NewLine": "\n", "Tab": "\t", "lpar": "(", "rpar": ")", "lbrack": "[", "rbrack": "]", "lbrace": "{",
            "rbrace": "}", "ast": "*", "num": "#", "dollar": "$", "percnt": "%", "commat": "@", "colon": ":",
            "semi": ";", "comma": ",", "period": ".", "sol": "/", "bsol": "\\", "excl": "!", "quest": "?",
            "equals": "=", "plus": "+", "lowbar": "_", "grave": "`", "vert": "|", "OElig": "Œ", "oelig": "œ",
            "Scaron": "Š", "scaron": "š", "Yuml": "Ÿ", "fnof": "ƒ", "circ": "ˆ", "tilde": "˜", "pi": "π",
            "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "Delta": "Δ", "lambda": "λ", "mu": "μ",
            "sigma": "σ", "Sigma": "Σ", "omega": "ω", "Omega": "Ω",
        ]
        // Latin-1, in code point order from U+00A0.
        let latin = """
            nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 \
            acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde \
            Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute \
            Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde \
            auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute \
            ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml
            """
        for (offset, name) in latin.split(separator: " ").enumerated() {
            table[String(name)] = String(UnicodeScalar(UInt8(0xA0 + offset)))
        }
        return table
    }()
}

// MARK: - Builder

extension MessageHTML {
    /// Turns tags and text into blocks. Block containers live on a stack of limited depth. Inline styles are
    /// counters, not stack entries, so `<b><i>x</b>y</i>` comes out as browsers show it.
    fileprivate struct Builder {
        private enum Container { case root, quote, list, item, table, row, cell }

        private struct Frame {
            var kind: Container
            var blocks: [Block] = []
            // list
            var isOrdered = false
            var start = 1
            var items: [[Block]] = []
            // table, row, cell
            var header: [[Inline]] = []
            var rows: [[[Inline]]] = []
            var cells: [[Inline]] = []
            var isHeader = true
            var content: [Inline] = []
        }

        private enum Span { case plain, mention, spoiler }

        /// Quotes, lists and tables inside each other. Deeper ones still show their text.
        private static let maximumDepth = 8

        private var stack = [Frame(kind: .root)]
        private var depth = 0
        /// Containers that were not opened, so that their close tags do not close something else.
        private var ignoredQuotes = 0, ignoredLists = 0, ignoredTables = 0

        private var line: [Inline] = []
        private var lineEndsInSpace = true
        private var headingLevel: Int?
        private var isInParagraph = false

        private var bold = 0, italic = 0, struck = 0, underlined = 0, code = 0, spoiler = 0, highlighted = 0
        private var link: URL?
        private var writtenLink: String?
        private var spans: [Span] = []
        private var mention: (inline: Inline, label: String)?

        /// Browsers drop a newline right after `<pre>`, but not one after `<pre><code>`.
        private var preformatted: (language: String?, text: [UInt8], dropsFirstNewline: Bool)?
        var hasInlineImage = false
        var hasUnsupportedMarkup = false

        mutating func noteUnsupportedMarkup() {
            if preformatted == nil { hasUnsupportedMarkup = true }
        }

        // MARK: Text

        mutating func text(_ bytes: [UInt8]) {
            if preformatted != nil {
                preformatted?.text.append(contentsOf: bytes)
                return
            }
            var collapsed: [UInt8] = []
            collapsed.reserveCapacity(bytes.count)
            for byte in bytes where byte != 0 {
                if byte.isSpace {
                    if !lineEndsInSpace { collapsed.append(0x20) }
                    lineEndsInSpace = true
                } else {
                    collapsed.append(byte)
                    lineEndsInSpace = false
                }
            }
            if !collapsed.isEmpty { append(String(decoding: collapsed, as: UTF8.self)) }
        }

        private mutating func append(_ text: String) {
            if mention != nil {
                mention?.inline.text += text
                return
            }
            var inline = Inline(text)
            inline.isBold = bold > 0
            inline.isItalic = italic > 0
            inline.isStruck = struck > 0
            inline.isUnderlined = underlined > 0
            inline.isCode = code > 0
            inline.isSpoiler = spoiler > 0
            inline.isHighlighted = highlighted > 0
            inline.target = link.map { .link($0) }
            inline.writtenLink = writtenLink
            // Compared in place: a copy of the last run would make every append copy its text.
            if !line.isEmpty, line[line.count - 1].hasSameStyle(as: inline) {
                line[line.count - 1].text += text
            } else {
                line.append(inline)
            }
        }

        // MARK: Tags

        /// Tags whose meaning survives a trip through the composer. Anything else, such as
        /// `<sup>`, would be dropped without a trace in the parsed blocks.
        private static let editableTags: Set<String> = [
            "p", "div", "br", "a", "span", "code", "pre", "img",
            "strong", "em", "u", "s", "mark", "ul", "ol", "li", "blockquote",
        ]

        private static func isEditable(_ tag: Tag) -> Bool {
            guard editableTags.contains(tag.name), tag["style"] == nil else { return false }
            switch tag.name {
            case "a": return tag["href"].flatMap(MessageHTML.safeLink) != nil
            case "span":
                if tag["data-type"] == nil { return tag["data-spoiler"] != nil }
                return ["userMention", "channelMention"].contains(tag["data-type"]) && tag["data-id"]?.isEmpty == false
            // A task list, a highlight of another color or a list of letters would become a plain one.
            case "strong", "em", "u", "s", "mark", "ul", "ol", "li", "blockquote":
                return ["data-type", "data-color", "data-checked", "type", "value"].allSatisfy { tag[$0] == nil }
            default: return true
            }
        }

        mutating func open(_ tag: Tag) {
            if !Self.isEditable(tag) { noteUnsupportedMarkup() }
            if preformatted != nil {
                if preformatted?.text.isEmpty == true { preformatted?.dropsFirstNewline = false }
                switch tag.name {
                case "code":
                    if preformatted?.language == nil { preformatted?.language = Self.language(tag["class"]) }
                case "br": preformatted?.text.append(0x0A)
                default: break
                }
                return
            }
            switch tag.name {
            case "strong", "b": bold += 1
            case "em", "i", "cite", "dfn", "var": italic += 1
            case "s", "del", "strike": struck += 1
            case "u", "ins": underlined += 1
            case "mark": highlighted += 1
            case "code", "kbd", "samp", "tt": code += 1
            case "a":
                link = tag["href"].flatMap(MessageHTML.safeLink)
                writtenLink = link.flatMap { url in tag["href"].flatMap { MessageHTML.written($0, as: url) } }
            case "span": openSpan(tag)
            case "br":
                trimTrailingSpace()
                append("\n")
                lineEndsInSpace = true
            case "img": image(tag)
            case "pre":
                endBlock()
                isInParagraph = false
                preformatted = (Self.language(tag["class"]), [], true)
            case "hr":
                endBlock()
                if !isInCell { add(.divider) }
            case "h1", "h2", "h3", "h4", "h5", "h6":
                endBlock()
                headingLevel = tag.name.utf8.last.map { Int($0) - 0x30 }
            case "blockquote":
                endBlock()
                if canNest { push(Frame(kind: .quote), nests: true) } else { ignoredQuotes += 1 }
            case "ul", "ol", "menu":
                endBlock()
                guard canNest else { return ignoredLists += 1 }
                var frame = Frame(kind: .list)
                frame.isOrdered = tag.name == "ol"
                frame.start = min(max(tag["start"].flatMap { Int($0) } ?? 1, 0), 999_999)
                push(frame, nests: true)
            case "li":
                endBlock()
                guard !isInCell, let list = nearest(.list) else { return }
                pop(to: list + 1)
                push(Frame(kind: .item))
            case "table":
                endBlock()
                if canNest { push(Frame(kind: .table), nests: true) } else { ignoredTables += 1 }
            case "tr":
                endBlock()
                guard ignoredTables == 0, let table = nearest(.table) else { return }
                pop(to: table + 1)
                push(Frame(kind: .row))
            case "td", "th":
                endBlock()
                guard ignoredTables == 0, let table = nearest(.table) else { return }
                if let row = nearest(.row), row > table { pop(to: row + 1) } else {
                    pop(to: table + 1)
                    push(Frame(kind: .row))
                }
                if tag.name == "td" { stack[stack.count - 1].isHeader = false }
                push(Frame(kind: .cell))
            case "summary":
                endBlock()
                bold += 1
            case let name where Self.plainBlocks.contains(name):
                endBlock()
                isInParagraph = name == "p"
            default: break
            }
        }

        mutating func close(_ name: String) {
            if preformatted != nil {
                if name == "pre" { endPreformatted() }
                return
            }
            switch name {
            case "strong", "b": bold = max(0, bold - 1)
            case "em", "i", "cite", "dfn", "var": italic = max(0, italic - 1)
            case "s", "del", "strike": struck = max(0, struck - 1)
            case "u", "ins": underlined = max(0, underlined - 1)
            case "mark": highlighted = max(0, highlighted - 1)
            case "code", "kbd", "samp", "tt": code = max(0, code - 1)
            case "a": (link, writtenLink) = (nil, nil)
            case "span":
                switch spans.popLast() {
                case .mention: endMention()
                case .spoiler: spoiler -= 1
                case .plain, nil: break
                }
            case "blockquote":
                endBlock()
                if ignoredQuotes > 0 { ignoredQuotes -= 1 } else { closeNearest(.quote) }
            case "ul", "ol", "menu":
                endBlock()
                if ignoredLists > 0 { ignoredLists -= 1 } else { closeNearest(.list) }
            case "li":
                endBlock()
                if ignoredLists == 0 { closeNearest(.item, within: .list) }
            case "table":
                endBlock()
                if ignoredTables > 0 { ignoredTables -= 1 } else { closeNearest(.table) }
            case "tr", "td", "th":
                endBlock()
                if ignoredTables == 0 { closeNearest(name == "tr" ? .row : .cell, within: .table) }
            case "summary":
                endBlock()
                bold = max(0, bold - 1)
            case "p":
                let wasOpen = isInParagraph
                if !endBlock(), wasOpen, !isInCell { add(.paragraph([])) }
            case "h1", "h2", "h3", "h4", "h5", "h6": endBlock()
            case let name where Self.plainBlocks.contains(name): endBlock()
            default: break
            }
        }

        mutating func finish() -> [Block] {
            if preformatted != nil { endPreformatted() }
            endBlock()
            pop(to: 1)
            var blocks = stack[0].blocks
            while blocks.last == .paragraph([]) { blocks.removeLast() }
            return blocks
        }

        private static let plainBlocks: Set<String> = [
            "p", "div", "section", "article", "header", "footer", "main", "aside", "nav", "figure", "figcaption",
            "details", "address", "center", "form", "fieldset", "dl", "dt", "dd", "thead", "tbody", "tfoot", "caption",
        ]

        // MARK: Inline helpers

        private mutating func openSpan(_ tag: Tag) {
            let id = tag["data-id"] ?? ""
            let target: Inline.Target? = switch tag["data-type"] {
            case "userMention" where !id.isEmpty: .user(id: id)
            case "channelMention" where !id.isEmpty: .channel(id: id)
            default: nil
            }
            if let target, mention == nil {
                // The link is dropped here, so saving would drop it too.
                if link != nil { noteUnsupportedMarkup() }
                var inline = Inline("")
                inline.isBold = bold > 0
                inline.isItalic = italic > 0
                inline.isStruck = struck > 0
                inline.isUnderlined = underlined > 0
                inline.isSpoiler = spoiler > 0
                inline.isHighlighted = highlighted > 0
                inline.target = target
                let sigil = if case .user = target { "@" } else { "#" }
                mention = (inline, sigil + (tag["data-label"] ?? id))
                spans.append(.mention)
            } else if tag["data-spoiler"] != nil {
                spoiler += 1
                spans.append(.spoiler)
            } else {
                spans.append(.plain)
            }
        }

        private mutating func endMention() {
            guard var inline = mention?.inline, let label = mention?.label else { return }
            mention = nil
            if inline.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { inline.text = label }
            line.append(inline)
            lineEndsInSpace = false
        }

        private mutating func image(_ tag: Tag) {
            hasInlineImage = true
            let alt = tag["alt"].flatMap { $0.isEmpty ? nil : $0 }
            if tag["data-type"] == "customEmoji" || isInCell {
                append(alt ?? "🖼")
                lineEndsInSpace = false
            } else if let path = tag["src"].flatMap(MessageHTML.safeImagePath) {
                endBlock()
                isInParagraph = false
                add(.image(path: path, alt: alt, isGIF: tag["data-type"] == "gif", size: Self.size(tag)))
            } else if let alt {
                append(alt)
                lineEndsInSpace = false
            }
        }

        /// Both or neither. The attributes are untrusted.
        private static func size(_ tag: Tag) -> ImageSize? {
            guard let width = tag["width"].flatMap(Double.init), let height = tag["height"].flatMap(Double.init),
                  (1...20_000).contains(width), (1...20_000).contains(height)
            else { return nil }
            return ImageSize(width: width, height: height)
        }

        /// `language-python` on `<code>`, or on `<pre>` in some bots' HTML.
        private static func language(_ classes: String?) -> String? {
            classes?.split(whereSeparator: \.isWhitespace).first { $0.hasPrefix("language-") }
                .map { String($0.dropFirst("language-".count).prefix(32)) }.flatMap { $0.isEmpty ? nil : $0 }
        }

        // MARK: Blocks

        /// Ends the current line of text. Returns whether it added anything.
        @discardableResult
        private mutating func endBlock() -> Bool {
            endMention()
            let level = headingLevel
            headingLevel = nil
            isInParagraph = false
            lineEndsInSpace = true
            guard !line.isEmpty else { return false }
            trimTrailingSpace()
            // A line break at the very end only holds the line open.
            if line.last?.text.hasSuffix("\n") == true { dropLastCharacter() }
            let inlines = line.map { inline in
                var inline = inline
                inline.text = Self.restoringSpaces(inline.text)
                return inline
            }
            line = []
            if isInCell {
                guard !inlines.isEmpty else { return false }
                let top = stack.count - 1
                if !stack[top].content.isEmpty { stack[top].content.append(Inline("\n")) }
                stack[top].content.append(contentsOf: inlines)
            } else if let level, !inlines.isEmpty {
                add(.heading(level: level, inlines))
            } else {
                add(.paragraph(inlines))
            }
            return true
        }

        private mutating func endPreformatted() {
            guard case (let language, var text, let dropsFirstNewline)? = preformatted else { return }
            preformatted = nil
            text.removeAll { $0 == 0 || $0 == 0x0D }
            if dropsFirstNewline, text.first == 0x0A { text.removeFirst() }
            if text.last == 0x0A { text.removeLast() }
            let code = String(decoding: text, as: UTF8.self)
            if isInCell {
                var inline = Inline(code)
                inline.isCode = true
                line = [inline]
                endBlock()
            } else {
                add(.code(language: language, code))
            }
        }

        private mutating func trimTrailingSpace() {
            if mention == nil, line.last?.text.hasSuffix(" ") == true { dropLastCharacter() }
        }

        private mutating func dropLastCharacter() {
            line[line.count - 1].text.unicodeScalars.removeLast()
            if line[line.count - 1].text.isEmpty { line.removeLast() }
        }

        /// Editors write extra spaces as no-break spaces. Next to a space or an edge that is all they mean,
        /// so they become spaces again and copied text is what was typed.
        private static func restoringSpaces(_ text: String) -> String {
            guard text.utf8.contains(0xC2), text.unicodeScalars.contains("\u{A0}") else { return text }
            let scalars = Array(text.unicodeScalars)
            func isBlank(_ index: Int) -> Bool {
                guard scalars.indices.contains(index) else { return true }
                return scalars[index] == " " || scalars[index] == "\n" || scalars[index] == "\u{A0}"
            }
            var output = String.UnicodeScalarView()
            for (index, scalar) in scalars.enumerated() {
                output.append(scalar == "\u{A0}" && (isBlank(index - 1) || isBlank(index + 1)) ? " " : scalar)
            }
            return String(output)
        }

        // MARK: Containers

        private var isInCell: Bool { stack[stack.count - 1].kind == .cell }
        private var canNest: Bool { depth < Self.maximumDepth && !isInCell }

        private func nearest(_ kind: Container) -> Int? { stack.lastIndex { $0.kind == kind } }

        private mutating func push(_ frame: Frame, nests: Bool = false) {
            if nests { depth += 1 }
            stack.append(frame)
        }

        /// Close tags inside a table cell never reach past the table.
        private mutating func closeNearest(_ kind: Container, within parent: Container? = nil) {
            guard let index = nearest(kind) else { return }
            if kind != .table, let table = nearest(.table), table > index { return }
            if let parent, let limit = nearest(parent), limit > index { return }
            pop(to: index)
        }

        private mutating func pop(to count: Int) {
            while stack.count > count {
                let frame = stack.removeLast()
                let top = stack.count - 1
                switch frame.kind {
                case .root: break
                case .quote:
                    depth -= 1
                    if !frame.blocks.isEmpty { add(.quote(frame.blocks)) }
                case .list:
                    depth -= 1
                    if !frame.items.isEmpty {
                        add(.list(ordered: frame.isOrdered, start: frame.start, items: frame.items))
                    }
                case .item: stack[top].items.append(frame.blocks)
                case .table:
                    depth -= 1
                    ignoredQuotes = 0
                    ignoredLists = 0
                    if !frame.header.isEmpty || !frame.rows.isEmpty { add(.table(header: frame.header, rows: frame.rows)) }
                case .row:
                    guard !frame.cells.isEmpty else { break }
                    if frame.isHeader, stack[top].header.isEmpty, stack[top].rows.isEmpty {
                        stack[top].header = frame.cells
                    } else {
                        stack[top].rows.append(frame.cells)
                    }
                case .cell: stack[top].cells.append(frame.content)
                }
            }
        }

        private mutating func add(_ block: Block) {
            // Stray text between table cells goes before the table, as in browsers.
            let target = stack.lastIndex { ![.table, .row, .cell].contains($0.kind) } ?? 0
            if stack[target].kind == .list { stack[target].items.append([block]) } else { stack[target].blocks.append(block) }
        }
    }
}

// MARK: - Composer

private enum Composer {
    static func html(from text: String, mentions: [Mention] = []) -> String {
        var output = ""
        var mentionCursor = 0
        /// The list or quote that the lines go into, and its number so far.
        var open: Formatting.Prefix.Kind = .plain
        func close() {
            switch open {
            case .plain: break
            case .bullet: output += "</ul>"
            case .number: output += "</ol>"
            case .quote: output += "</blockquote>"
            }
            open = .plain
        }
        for section in Formatting.sections(of: text) {
            switch section {
            case .code(let language, let body, _, _):
                close()
                output += codeBlock(language, body)
            case .line(let line, let prefix):
                let start = line.start + prefix.length
                let lineMentions = Formatting.take(
                    mentions, cursor: &mentionCursor, from: start, to: line.start + line.text.utf16.count)
                let content = "<p>" + inline(line.text.dropFirst(prefix.length), mentions: lineMentions) + "</p>"
                // A numbered line goes on with a list only with the next number, or the typed one would be lost.
                let goesOn = switch (open, prefix.kind) {
                case (.bullet, .bullet), (.quote, .quote): true
                case (.number(let last), .number(let next)): next == last + 1
                default: false
                }
                if !goesOn {
                    close()
                    switch prefix.kind {
                    case .plain: break
                    case .bullet: output += "<ul>"
                    case .number(let first): output += first == 1 ? "<ol>" : "<ol start=\"\(first)\">"
                    case .quote: output += "<blockquote>"
                    }
                }
                open = prefix.kind
                switch prefix.kind {
                case .bullet, .number: output += "<li>" + content + "</li>"
                case .plain, .quote: output += content
                }
            }
        }
        close()
        return text.isEmpty ? "" : output
    }

    private static func codeBlock(_ language: String, _ code: String) -> String {
        let attribute = language.isEmpty ? "" : " class=\"language-\(language)\""
        // Readers drop one newline at the end, so a real one needs a second.
        return "<pre><code\(attribute)>\(escaped(code[...]))\(code.hasSuffix("\n") ? "\n" : "")</code></pre>"
    }

    private static func inline(_ line: Substring, mentions: [Mention] = []) -> String {
        let mentions = expandingTabs(in: line, mentions: mentions)
        let chars = Array(keepingSpaces(line))
        let events = Formatting.scan(chars, mentions: Formatting.positions(of: mentions, in: chars))
        var output = ""
        var plainStart = 0
        var index = 0
        /// The close tags of what is open, innermost last.
        var open: [String] = []
        func text(_ from: Int, _ to: Int) -> String { escaped(String(chars[from..<to])[...]) }
        func flush() { if index > plainStart { output += text(plainStart, index) } }
        while index < chars.count {
            guard let event = events[index] else {
                index += 1
                continue
            }
            flush()
            switch event {
            case .open(let style, let length):
                let (start, end) = tags(style)
                output += start
                open.append(end)
                index += length
            case .close(let length):
                output += open.popLast() ?? ""
                index += length
            case .code(let end):
                output += "<code>" + text(index + 1, end - 1) + "</code>"
                index = end
            case .url(let end):
                let url = text(index, end)
                output += anchor(url) + url + "</a>"
                index = end
            case .mention(let mention, let end):
                let type = mention.kind == .user ? "userMention" : "channelMention"
                let id = escaped(mention.id[...])
                let label = escaped(mention.label[...])
                output += "<span class=\"mention\" data-type=\"\(type)\" data-id=\"\(id)\" data-label=\"\(label)\">\(mention.sigil)\(label)</span>"
                index = end
            }
            plainStart = index
        }
        flush()
        return output
    }

    private static func anchor(_ escapedURL: String) -> String {
        "<a target=\"_blank\" rel=\"noopener noreferrer nofollow\" href=\"\(escapedURL)\">"
    }

    private static func tags(_ style: Formatting.Style) -> (String, String) {
        switch style {
        case .bold: ("<strong>", "</strong>")
        case .italic: ("<em>", "</em>")
        case .underline: ("<u>", "</u>")
        case .strikethrough: ("<s>", "</s>")
        case .highlight: ("<mark>", "</mark>")
        case .spoiler: ("<span data-spoiler=\"true\" class=\"spoiler\">", "</span>")
        case .link(let url): (anchor(escaped(url[...])), "</a>")
        // Not pairs of the scanner.
        case .code, .codeBlock, .bullet, .number, .quote: ("", "")
        }
    }

    /// `keepingSpaces` turns each tab into 4 spaces; shift mention ranges to stay aligned.
    private static func expandingTabs(in line: Substring, mentions: [Mention]) -> [Mention] {
        guard !mentions.isEmpty, line.utf16.contains(0x09) else { return mentions }
        var adjusted = mentions
        var offset = 0
        for unit in line.utf16 {
            if unit == 0x09 {
                adjusted = Mention.adjusting(adjusted, editRange: NSRange(location: offset, length: 1), replacementLength: 4)
                offset += 4
            } else {
                offset += 1
            }
        }
        return adjusted
    }

    /// HTML collapses runs of spaces, so every second one, and those at the edges, become no-break spaces.
    private static func keepingSpaces(_ line: Substring) -> String {
        let expanded = String(line.replacing("\t", with: "    "))
        guard expanded.contains("  ") || expanded.hasPrefix(" ") || expanded.hasSuffix(" ") else { return expanded }
        var output = ""
        var wouldCollapse = true
        for character in expanded {
            if character == " " {
                output.append(wouldCollapse ? "\u{A0}" : " ")
                wouldCollapse.toggle()
            } else {
                output.append(character)
                wouldCollapse = false
            }
        }
        if output.last == " " {
            output.removeLast()
            output.append("\u{A0}")
        }
        return output
    }

    private static func escaped(_ text: Substring) -> String {
        var output = ""
        output.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\"": output += "&quot;"
            case "'": output += "&#39;"
            case "\0": break
            default: output.unicodeScalars.append(scalar)
            }
        }
        return output
    }
}

// MARK: - Editor round-trip

private enum EditorRoundTrip {
    /// Composer text with markers that should say the same as `blocks`. The caller compares to make sure.
    static func draft(from blocks: [MessageHTML.Block]) -> MessageHTML.EditableDraft? {
        var writer = Writer()
        for (index, block) in blocks.enumerated() {
            if index > 0 { writer.add("\n") }
            switch block {
            case .paragraph(let inlines):
                guard writer.add(inlines, prefix: "") else { return nil }
            case .code(let language, let code):
                writer.add("```\(language ?? "")\n\(code)\n```")
            case .quote(let inner):
                for (line, block) in inner.enumerated() {
                    if line > 0 { writer.add("\n") }
                    guard case .paragraph(let inlines) = block, writer.add(inlines, prefix: "> ") else { return nil }
                }
            case .list(let isOrdered, let start, let items):
                for (line, item) in items.enumerated() {
                    if line > 0 { writer.add("\n") }
                    // One line each: a list has no lists or second paragraphs in it here.
                    guard item.count == 1, case .paragraph(let inlines) = item[0],
                          !inlines.contains(where: { $0.text.contains("\n") }),
                          writer.add(inlines, prefix: isOrdered ? "\(start + line). " : "- ")
                    else { return nil }
                }
            default:
                return nil
            }
        }
        return MessageHTML.EditableDraft(text: writer.text, mentions: writer.mentions)
    }

    /// The order breaks ties: of two that reach as far, the first goes outside.
    private enum Mark: Equatable {
        case link(String)
        case spoiler, highlight, underline, strike, bold, italic

        var markers: (String, String) {
            switch self {
            case .link(let address): ("[", "](\(address))")
            case .spoiler: ("||", "||")
            case .highlight: ("==", "==")
            case .underline: ("++", "++")
            case .strike: ("~~", "~~")
            case .bold: ("**", "**")
            case .italic: ("*", "*")
            }
        }
    }

    private static func marks(of inline: MessageHTML.Inline) -> [Mark] {
        var marks: [Mark] = []
        // An address that stands for itself needs no markers: sending links it again.
        if case .link(let url) = inline.target {
            let start = inline.text.prefix(8).lowercased()
            let address = inline.writtenLink ?? url.absoluteString
            let isBare = (start.hasPrefix("http://") || start.hasPrefix("https://")) && inline.text == address
            if !isBare { marks.append(.link(address)) }
        }
        if inline.isSpoiler { marks.append(.spoiler) }
        if inline.isHighlighted { marks.append(.highlight) }
        if inline.isUnderlined { marks.append(.underline) }
        if inline.isStruck { marks.append(.strike) }
        if inline.isBold { marks.append(.bold) }
        if inline.isItalic { marks.append(.italic) }
        return marks
    }

    private struct Writer {
        private(set) var text = ""
        private(set) var mentions: [Mention] = []
        private var length = 0

        mutating func add(_ piece: String) {
            text += piece
            length += piece.utf16.count
        }

        /// One paragraph, whose `<br>`s make lines of their own. False when it cannot be written.
        mutating func add(_ inlines: [MessageHTML.Inline], prefix: String) -> Bool {
            var lines: [[MessageHTML.Inline]] = [[]]
            for inline in inlines {
                guard inline.text.contains("\n") else {
                    lines[lines.count - 1].append(inline)
                    continue
                }
                for (index, part) in inline.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    if index > 0 { lines.append([]) }
                    guard !part.isEmpty else { continue }
                    var copy = inline
                    copy.text = String(part)
                    lines[lines.count - 1].append(copy)
                }
            }
            for (index, line) in lines.enumerated() {
                if index > 0 { add("\n") }
                add(prefix)
                guard addLine(line) else { return false }
            }
            return true
        }

        private mutating func addLine(_ inlines: [MessageHTML.Inline]) -> Bool {
            let marks = inlines.map(EditorRoundTrip.marks)
            var open: [Mark] = []
            func close(to count: Int) {
                while open.count > count { add(open.removeLast().markers.1) }
            }
            /// How many pieces in a row, from this one, have the mark. Longer goes outside.
            func reach(_ mark: Mark, from index: Int) -> Int {
                var end = index
                // ponytail: looks ahead at most 64 pieces, so that a hostile line stays linear.
                while end < marks.count, end < index + 64, marks[end].contains(mark) { end += 1 }
                return end - index
            }
            for (index, inline) in inlines.enumerated() {
                close(to: open.firstIndex { !marks[index].contains($0) } ?? open.count)
                let new = marks[index].filter { !open.contains($0) }.enumerated()
                    .map { (mark: $0.element, order: $0.offset, reach: reach($0.element, from: index)) }
                    .sorted { $0.reach != $1.reach ? $0.reach > $1.reach : $0.order < $1.order }
                for entry in new {
                    add(entry.mark.markers.0)
                    open.append(entry.mark)
                }
                guard addContent(inline) else { return false }
            }
            close(to: 0)
            return true
        }

        private mutating func addContent(_ inline: MessageHTML.Inline) -> Bool {
            if inline.isCode {
                guard inline.target == nil, !inline.text.isEmpty, !inline.text.contains("`") else { return false }
                add("`\(inline.text)`")
                return true
            }
            let mention: (kind: Mention.Kind, id: String, sigil: String)? = switch inline.target {
            case .user(let id): (.user, id, "@")
            case .channel(let id): (.channel, id, "#")
            case .link, nil: nil
            }
            if let mention {
                guard inline.text.hasPrefix(mention.sigil), inline.text.count > 1 else { return false }
                mentions.append(Mention(
                    kind: mention.kind, id: mention.id, label: String(inline.text.dropFirst()),
                    range: NSRange(location: length, length: inline.text.utf16.count)))
            }
            add(inline.text)
            return true
        }
    }

    static func equal(_ lhs: [MessageHTML.Block], _ rhs: [MessageHTML.Block]) -> Bool {
        normalize(lhs) == normalize(rhs)
    }

    /// Splits `<br>` newlines inside `.paragraph` blocks into separate `.paragraph` blocks so Shift+Enter
    /// line breaks match composer newlines while preserving empty blank lines and code blocks verbatim.
    private static func normalize(_ blocks: [MessageHTML.Block], isRoot: Bool = true) -> [MessageHTML.Block] {
        var result: [MessageHTML.Block] = []
        result.reserveCapacity(blocks.count)
        for block in blocks {
            if case .quote(let inner) = block {
                result.append(.quote(normalize(inner, isRoot: false)))
                continue
            }
            guard case .paragraph(let inlines) = block else {
                result.append(block)
                continue
            }
            var current: [MessageHTML.Inline] = []
            for inline in inlines {
                let parts = inline.text.split(separator: "\n", omittingEmptySubsequences: false)
                for (partIndex, part) in parts.enumerated() {
                    if partIndex > 0 {
                        result.append(.paragraph(current))
                        current = []
                    }
                    if !part.isEmpty {
                        var copy = inline
                        copy.text = String(part)
                        if let last = current.last, last.hasSameStyle(as: copy) {
                            current[current.count - 1].text += copy.text
                        } else {
                            current.append(copy)
                        }
                    }
                }
            }
            result.append(.paragraph(current))
        }
        while isRoot, result.last == .paragraph([]) { result.removeLast() }
        return result
    }
}
