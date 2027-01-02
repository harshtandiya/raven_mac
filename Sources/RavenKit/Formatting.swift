import Foundation

/// The markers of composer text. The draft is one plain string, and this is the one scanner that says what in it is
/// formatted: sending writes HTML from it, and the composer styles its text from it.
///
///     **bold**  *italic*  ++underline++  ~~strike~~  ==highlight==  ||spoiler||  `code`  [name](https://…)
///     "- " bullet   "1. " numbered   "> " quote   ``` code block
///
/// A marker opens only where no letter or digit comes before it and no space after it, and closes the other way
/// round. A pair stays within one line. Everything else stays as typed. Linear in the length of the text.
public enum Formatting {
    public enum Style: Sendable, Hashable {
        case bold, italic, underline, strikethrough, highlight, spoiler, code, codeBlock
        /// A named link, or a bare address, which has no markers.
        case link(String)
        case bullet, number, quote

        /// What stands around the text. Nil for what is not a pair.
        public var marker: String? {
            switch self {
            case .bold: "**"
            case .italic: "*"
            case .underline: "++"
            case .strikethrough: "~~"
            case .highlight: "=="
            case .spoiler: "||"
            case .code: "`"
            case .codeBlock, .link, .bullet, .number, .quote: nil
            }
        }
    }

    /// UTF-16 ranges in the text.
    public struct Span: Sendable, Equatable {
        public var style: Style
        /// With the markers.
        public var range: NSRange
        public var markers: [NSRange]

        /// Between the markers. The whole range of a bare address, what follows the prefix of a line.
        public var content: NSRange {
            switch style {
            case .bullet, .number, .quote:
                let start = NSMaxRange(markers[0])
                return NSRange(location: start, length: NSMaxRange(range) - start)
            default:
                guard markers.count == 2 else { return range }
                let start = NSMaxRange(markers[0])
                return NSRange(location: start, length: markers[1].location - start)
            }
        }

        public init(style: Style, range: NSRange, markers: [NSRange]) {
            self.style = style
            self.range = range
            self.markers = markers
        }
    }

    /// Everything formatted in the text, in no particular order.
    public static func spans(in text: String, mentions: [Mention] = []) -> [Span] {
        let mentions = Mention.sanitized(mentions, in: text)
        var spans: [Span] = []
        var mentionCursor = 0
        for section in sections(of: text) {
            switch section {
            case .code(_, _, let first, let last):
                let end = last.start + last.text.utf16.count
                let isOneLine = first.start == last.start
                let opening = isOneLine ? 3 : first.text.utf16.count
                let closing = isOneLine ? 3 : last.text.utf16.count
                spans.append(Span(
                    style: .codeBlock, range: NSRange(location: first.start, length: end - first.start),
                    markers: [NSRange(location: first.start, length: opening), NSRange(location: end - closing, length: closing)]))
            case .line(let line, let prefix):
                let length = line.text.utf16.count
                let start = line.start + prefix.length
                let style: Style? = switch prefix.kind {
                case .plain: nil
                case .bullet: .bullet
                case .number: .number
                case .quote: .quote
                }
                if let style {
                    spans.append(Span(
                        style: style, range: NSRange(location: line.start, length: length),
                        markers: [NSRange(location: line.start, length: prefix.length)]))
                }
                let chars = Array(line.text.dropFirst(prefix.length))
                let lineMentions = take(mentions, cursor: &mentionCursor, from: start, to: line.start + length)
                var offsets = [start]
                offsets.reserveCapacity(chars.count + 1)
                for character in chars { offsets.append(offsets[offsets.count - 1] + character.utf16.count) }
                func range(_ from: Int, _ to: Int) -> NSRange {
                    NSRange(location: offsets[from], length: offsets[to] - offsets[from])
                }
                let events = scan(chars, mentions: positions(of: lineMentions, in: chars))
                var open: [(style: Style, at: Int, length: Int)] = []
                for index in events.keys.sorted() {
                    switch events[index]! {
                    case .open(let style, let markerLength): open.append((style, index, markerLength))
                    case .close(let markerLength):
                        guard let pair = open.popLast() else { continue }
                        spans.append(Span(
                            style: pair.style, range: range(pair.at, index + markerLength),
                            markers: [range(pair.at, pair.at + pair.length), range(index, index + markerLength)]))
                    case .code(let end):
                        spans.append(Span(style: .code, range: range(index, end), markers: [range(index, index + 1), range(end - 1, end)]))
                    case .url(let end):
                        spans.append(Span(style: .link(String(chars[index..<end])), range: range(index, end), markers: []))
                    case .mention: break
                    }
                }
            }
        }
        return spans
    }

    // MARK: - Lines

    struct Line {
        var text: Substring
        /// UTF-16 offset in the whole text.
        var start: Int
    }

    struct Prefix: Equatable {
        enum Kind: Equatable { case plain, bullet, quote, number(Int) }
        var kind: Kind = .plain
        /// In characters and in UTF-16 units alike: a prefix is ASCII.
        var length = 0
    }

    enum Section {
        /// `first` and `last` are the fence lines, the same line for ```one line```.
        case code(language: String, body: String, first: Line, last: Line)
        case line(Line, Prefix)
    }

    static func sections(of text: String) -> [Section] {
        let lines = split(text)
        var nextFence = [Int?](repeating: nil, count: lines.count + 1)
        for index in lines.indices.reversed() {
            let line = lines[index].text
            nextFence[index] = line.drop(while: \.isWhitespace).hasPrefix("```")
                && line.allSatisfy { $0 == "`" || $0.isWhitespace } ? index : nextFence[index + 1]
        }
        var sections: [Section] = []
        var index = 0
        while index < lines.count {
            let line = lines[index].text
            if let language = fenceLanguage(line), let end = nextFence[index + 1] {
                let body = lines[(index + 1)..<end].map { String($0.text) }.joined(separator: "\n")
                sections.append(.code(language: language, body: body, first: lines[index], last: lines[end]))
                index = end + 1
                continue
            }
            if line.count > 6, line.hasPrefix("```"), line.hasSuffix("```"), !line.dropFirst(3).dropLast(3).contains("`") {
                sections.append(.code(language: "", body: String(line.dropFirst(3).dropLast(3)), first: lines[index], last: lines[index]))
            } else {
                sections.append(.line(lines[index], prefix(of: line)))
            }
            index += 1
        }
        return sections
    }

    /// ⇧Return leaves the next item's marker behind. Sent like that it would be a line with "-" under the list.
    static func droppingEmptyLastItem(_ text: String) -> String {
        guard text.hasSuffix(" ") else { return text }
        let last = sections(of: text).suffix(2)
        guard last.count == 2, case .line(_, let before) = last.first, case .line(let line, let prefix) = last.last,
              line.text.dropFirst(prefix.length).allSatisfy(\.isWhitespace)
        else { return text }
        switch (before.kind, prefix.kind) {
        case (.bullet, .bullet), (.quote, .quote), (.number, .number):
            return String(decoding: text.utf16.prefix(line.start), as: UTF16.self)
        default: return text
        }
    }

    static func prefix(of line: Substring) -> Prefix {
        if line.hasPrefix("- ") { return Prefix(kind: .bullet, length: 2) }
        if line.hasPrefix("> ") { return Prefix(kind: .quote, length: 2) }
        let digits = line.prefix(7).prefix { $0.isASCII && $0.isNumber }
        // No leading zero and not too long, or the number would not come back as typed.
        guard !digits.isEmpty, digits.count <= 6, digits == "0" || digits.first != "0",
              line.dropFirst(digits.count).hasPrefix(". "), let number = Int(digits)
        else { return Prefix() }
        return Prefix(kind: .number(number), length: digits.count + 2)
    }

    private static func split(_ text: String) -> [Line] {
        var lines: [Line] = []
        var lineStart = text.startIndex
        var start = 0, offset = 0
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            offset += character.utf16.count
            if character.isNewline {
                lines.append(Line(text: text[lineStart..<index], start: start))
                start = offset
                lineStart = next
            }
            index = next
        }
        lines.append(Line(text: text[lineStart...], start: start))
        return lines
    }

    /// The same rule as Raven's composer: ``` or ```lang alone on a line.
    private static func fenceLanguage(_ line: Substring) -> String? {
        guard line.hasPrefix("```") else { return nil }
        let language = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
        let isValid = language.unicodeScalars.allSatisfy {
            $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || "#+.-".unicodeScalars.contains($0))
        }
        return isValid && language.utf8.count <= 32 ? language : nil
    }

    /// The mentions that lie wholly in `from..<to`, shifted to start at `from`. Both move forward only.
    static func take(_ mentions: [Mention], cursor: inout Int, from: Int, to: Int) -> [Mention] {
        while cursor < mentions.count, mentions[cursor].range.location < from { cursor += 1 }
        var taken: [Mention] = []
        while cursor < mentions.count, NSMaxRange(mentions[cursor].range) <= to {
            var mention = mentions[cursor]
            mention.range.location -= from
            taken.append(mention)
            cursor += 1
        }
        return taken
    }

    // MARK: - Inline

    /// What starts at a character of a line. Everything without an event is text.
    enum Event {
        /// A marker of `length` characters. Its close comes later, properly nested.
        case open(Style, length: Int)
        case close(length: Int)
        case code(end: Int)
        case url(end: Int)
        case mention(Mention, end: Int)
    }

    /// By the character each starts at. A mention that cuts a character in two is left out.
    static func positions(of mentions: [Mention], in chars: [Character]) -> [Int: (Mention, end: Int)] {
        guard !mentions.isEmpty else { return [:] }
        var positions: [Int: (Mention, end: Int)] = [:]
        var index = 0, offset = 0
        for mention in mentions {
            while index < chars.count, offset < mention.range.location {
                offset += chars[index].utf16.count
                index += 1
            }
            guard offset == mention.range.location else { continue }
            var end = index, scanned = offset
            while end < chars.count, scanned < NSMaxRange(mention.range) {
                scanned += chars[end].utf16.count
                end += 1
            }
            if scanned == NSMaxRange(mention.range) { positions[index] = (mention, end) }
        }
        return positions
    }

    /// An opener that has not found its closer. `char` is nil for the "[" of a link, which nothing crosses.
    private struct Opener {
        var char: Character?
        var width: Int
        var at: Int
        /// Where its run of markers starts: "***" holds two openers.
        var run: Int
    }

    /// Openers kept at once, and so the deepest nesting. With more, the oldest one stays as typed.
    private static let maximumOpen = 8
    private static let markerCharacters: Set<Character> = ["*", "+", "~", "=", "|"]

    private static func style(_ char: Character, width: Int) -> Style {
        switch char {
        case "*": width == 2 ? .bold : .italic
        case "+": .underline
        case "~": .strikethrough
        case "=": .highlight
        default: .spoiler
        }
    }

    /// Asked about the first scalar of a character, its base: the variation selector of "❤️" is a mark too.
    private static func isWord(_ scalar: Unicode.Scalar?) -> Bool {
        guard let scalar else { return false }
        return switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .letterNumber, .otherNumber: true
        default: false
        }
    }

    static func scan(_ chars: [Character], mentions: [Int: (Mention, end: Int)]) -> [Int: Event] {
        var events: [Int: Event] = [:]
        var open: [Opener] = []
        /// Where the "]" of the link being read is, and how far its ")" reaches.
        var link: (close: Int, end: Int)?
        var previous: Character = " "
        var nextTick = 0, nextBracket = 0
        let mentionStarts = mentions.keys.sorted()
        var mentionCursor = 0
        var index = 0

        func push(_ opener: Opener) {
            if open.count >= maximumOpen, let oldest = open.firstIndex(where: { $0.char != nil }) { open.remove(at: oldest) }
            open.append(opener)
        }
        /// The nearest opener of this marker, not past a link's "[".
        func find(_ char: Character, _ width: Int) -> Int? {
            for position in open.indices.reversed() {
                if open[position].char == nil { return nil }
                if open[position].char == char, open[position].width == width { return position }
            }
            return nil
        }
        /// How much of the end of a bare address is a marker that closes something open.
        func closingTail(_ url: ArraySlice<Character>) -> Int {
            guard let last = url.last, markerCharacters.contains(last) else { return 0 }
            let count = url.reversed().prefix { $0 == last }.count
            if count == 3, find(last, 2) != nil, find(last, 1) != nil { return 3 }
            return count <= 2 && find(last, count) != nil ? count : 0
        }

        while index < chars.count {
            let character = chars[index]
            if let current = link, index == current.close {
                // What is still open inside the name stays as typed.
                if let bracket = open.lastIndex(where: { $0.char == nil }) { open.removeSubrange(bracket...) }
                events[index] = .close(length: current.end - index)
                index = current.end
                previous = ")"
                link = nil
                continue
            }
            if let (mention, end) = mentions[index] {
                events[index] = .mention(mention, end: end)
                index = end
                previous = " "
                continue
            }
            if link == nil, character == "`", previous != "`" {
                // Remembered between turns, so an unpaired backtick is not a new search each time.
                if nextTick <= index { nextTick = chars[(index + 1)...].firstIndex(of: "`") ?? chars.count }
                if nextTick < chars.count, nextTick > index + 1, nextTick + 1 == chars.count || chars[nextTick + 1] != "`" {
                    events[index] = .code(end: nextTick + 1)
                    index = nextTick + 1
                    previous = "`"
                    continue
                }
            } else if link == nil, character == "h" || character == "H", !previous.isLetter, !previous.isNumber,
                      startsWithWeb(chars, at: index) {
                var end = index
                while end < chars.count, end < index + 2048, !chars[end].isWhitespace, !"<>\"`".contains(chars[end]) { end += 1 }
                var url = chars[index..<end]
                while true {
                    url = trimmed(url)
                    let tail = closingTail(url)
                    if tail == 0 { break }
                    url = url.dropLast(tail)
                }
                if MessageHTML.safeLink(String(url)) != nil {
                    events[index] = .url(end: url.endIndex)
                    index = url.endIndex
                } else {
                    index = end
                }
                previous = "x"
                continue
            } else if link == nil, character == "[" {
                if nextBracket <= index {
                    nextBracket = chars[(index + 1)...].firstIndex { $0 == "[" || $0 == "]" } ?? chars.count
                }
                while mentionCursor < mentionStarts.count, mentionStarts[mentionCursor] <= index { mentionCursor += 1 }
                let close = nextBracket
                // A mention or code in a name would take the link apart.
                if close < chars.count, chars[close] == "]", close > index + 1,
                   mentionCursor == mentionStarts.count || mentionStarts[mentionCursor] >= close,
                   let (url, end) = address(chars, after: close),
                   !chars[(index + 1)..<close].allSatisfy(\.isWhitespace), !chars[(index + 1)..<close].contains("`") {
                    events[index] = .open(.link(url), length: 1)
                    push(Opener(char: nil, width: 1, at: index, run: index))
                    link = (close, end)
                    previous = "["
                    index += 1
                    continue
                }
            } else if markerCharacters.contains(character) {
                var end = index + 1
                // Inside a link's name the run ends at its "]" anyway.
                while end < chars.count, chars[end] == character { end += 1 }
                let count = end - index
                if character == "*" ? count <= 3 : count == 2 {
                    let before = index > 0 ? chars[index - 1] : nil
                    let after = end < chars.count ? chars[end] : nil
                    let widths = count == 3 ? [2, 1] : [count]
                    let canClose = before.map { !$0.isWhitespace } == true && !isWord(after?.unicodeScalars.first)
                    var found = canClose ? widths.compactMap { find(character, $0) } : []
                    if !found.isEmpty, found.count == widths.count {
                        // "***a** b*": which of the two is inside is decided by which closes first.
                        if count < 3, found[0] + 1 < open.count, open[found[0] + 1].char == character,
                           open[found[0] + 1].run == open[found[0]].run {
                            let position = found[0]
                            open.swapAt(position, position + 1)
                            open[position].at = open[position].run
                            open[position + 1].at = open[position].run + open[position].width
                            found[0] = position + 1
                        }
                        found.sort(by: >)
                        var at = index
                        for position in found {
                            let opener = open[position]
                            events[opener.at] = .open(style(character, width: opener.width), length: opener.width)
                            events[at] = .close(length: opener.width)
                            at += opener.width
                            // What opened inside and has not closed stays as typed.
                            open.removeSubrange(position...)
                        }
                    } else if !isWord(before?.unicodeScalars.first), after.map({ !$0.isWhitespace }) == true {
                        var at = index
                        for width in widths {
                            push(Opener(char: character, width: width, at: at, run: index))
                            at += width
                        }
                    }
                }
                previous = character
                index = end
                continue
            }
            previous = character
            index += 1
        }
        return events
    }

    private static func startsWithWeb(_ chars: [Character], at index: Int) -> Bool {
        let start = String(chars[index..<min(index + 8, chars.count)]).lowercased()
        return start.hasPrefix("http://") || start.hasPrefix("https://")
    }

    /// Leaves out punctuation that belongs to the sentence, and a `)` that the URL did not open.
    private static func trimmed(_ candidate: ArraySlice<Character>) -> ArraySlice<Character> {
        var url = candidate
        var unmatched = url.reduce(0) { $0 + ($1 == ")" ? 1 : $1 == "(" ? -1 : 0) }
        while let last = url.last {
            if last == ")" {
                guard unmatched > 0 else { break }
                unmatched -= 1
            } else if !".,;:!?']}".contains(last) {
                break
            }
            url.removeLast()
        }
        return url
    }

    /// `(address)` right after the "]" of a name, when the address is a link that may be live.
    private static func address(_ chars: [Character], after close: Int) -> (String, end: Int)? {
        let start = close + 2
        guard start < chars.count, chars[close + 1] == "(" else { return nil }
        let scheme = String(chars[start..<min(start + 8, chars.count)]).lowercased()
        guard scheme.hasPrefix("http://") || scheme.hasPrefix("https://") || scheme.hasPrefix("mailto:") else { return nil }
        var depth = 0
        var index = start
        while index < chars.count, index < start + 2048 {
            let character = chars[index]
            if character.isWhitespace || "<>\"".contains(character) { return nil }
            if character == "(" {
                depth += 1
            } else if character == ")" {
                if depth == 0 {
                    let url = String(chars[start..<index])
                    guard url.unicodeScalars.allSatisfy({ $0.value > 0x1F && $0.value != 0x7F }),
                          MessageHTML.safeLink(url) != nil
                    else { return nil }
                    return (url, index + 1)
                }
                depth -= 1
            }
            index += 1
        }
        return nil
    }
}
