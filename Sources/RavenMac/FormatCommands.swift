import Foundation
import RavenKit

/// A command of the Format menu and of the bar over the composer.
enum FormatCommand: CaseIterable {
    case bold, italic, underline, strikethrough, highlight, spoiler, code, bulletList, numberedList, quote

    var style: Formatting.Style {
        switch self {
        case .bold: .bold
        case .italic: .italic
        case .underline: .underline
        case .strikethrough: .strikethrough
        case .highlight: .highlight
        case .spoiler: .spoiler
        case .code: .code
        case .bulletList: .bullet
        case .numberedList: .number
        case .quote: .quote
        }
    }
}

/// What a command does to composer text: replacements that do not overlap, in the text as it was, and where the
/// selection is afterwards.
struct TextChange: Equatable {
    struct Edit: Equatable {
        var range: NSRange
        var text: String
        var delta: Int { text.utf16.count - range.length }
    }

    var edits: [Edit]
    var selection = NSRange()

    /// Last first, so that no edit moves one still to come. Of two at the same place the removal goes first.
    private var ordered: [Edit] {
        edits.sorted { $0.range.location != $1.range.location ? $0.range.location > $1.range.location : $0.range.length > $1.range.length }
    }

    func applied(to text: String, mentions: [Mention]) -> (text: String, mentions: [Mention]) {
        let result = NSMutableString(string: text)
        var mentions = mentions
        for edit in ordered {
            result.replaceCharacters(in: edit.range, with: edit.text)
            mentions = Mention.adjusting(mentions, editRange: edit.range, replacementLength: edit.text.utf16.count)
        }
        return (result as String, mentions)
    }

    /// Where a position of the old text is now. What is put in at `position` goes before it only for a start.
    func moved(_ position: Int, isStart: Bool) -> Int {
        var result = position
        for edit in edits {
            let end = NSMaxRange(edit.range)
            if edit.range.length == 0 {
                if edit.range.location < position || (isStart && edit.range.location == position) { result += edit.delta }
            } else if end <= position {
                result += edit.delta
            } else if edit.range.location < position {
                result += edit.range.location + edit.text.utf16.count - position
            }
        }
        return result
    }

    mutating func keepSelection(_ selection: NSRange) {
        let start = moved(selection.location, isStart: true)
        let end = selection.length == 0 ? start : moved(NSMaxRange(selection), isStart: false)
        self.selection = NSRange(location: start, length: max(end - start, 0))
    }
}

/// The commands as pure functions of the text, the selection and the mentions. The scanner says what is there.
enum FormatCommands {
    // MARK: Toggling

    /// Nil when it cannot be done: the markers would only be characters there, such as inside a word.
    static func toggle(_ command: FormatCommand, text: String, selection: NSRange, mentions: [Mention]) -> TextChange? {
        switch command {
        case .bulletList, .numberedList, .quote: togglePrefix(command, text: text, selection: selection, mentions: mentions)
        default: togglePair(command.style, text: text, selection: selection, mentions: mentions)
        }
    }

    private static func togglePair(
        _ style: Formatting.Style, text: String, selection: NSRange, mentions: [Mention]
    ) -> TextChange? {
        guard let marker = style.marker else { return nil }
        let width = marker.utf16.count
        let spans = Formatting.spans(in: text, mentions: mentions)
        let same = spans.filter { $0.style == style }
        let selection = grown(selection, over: mentions)
        func removing(_ spans: [Formatting.Span]) -> [TextChange.Edit] {
            spans.flatMap { $0.markers.map { TextChange.Edit(range: $0, text: "") } }
        }

        if selection.length == 0 {
            let caret = selection.location
            if let inside = same.filter({ $0.range.location < caret && caret < NSMaxRange($0.range) })
                .min(by: { $0.range.length < $1.range.length }) {
                var change = TextChange(edits: removing([inside]))
                change.keepSelection(selection)
                return change
            }
            if isEmptyPair(style, text: text, caret: caret) {
                return TextChange(
                    edits: [.init(range: NSRange(location: caret - width, length: width * 2), text: "")],
                    selection: NSRange(location: caret - width, length: 0))
            }
            return TextChange(
                edits: [.init(range: selection, text: marker + marker)],
                selection: NSRange(location: caret + width, length: 0))
        }

        var segments = segments(of: selection, text: text, spans: spans)
        guard !segments.isEmpty else { return nil }
        let holders = segments.map { segment in
            same.filter { $0.range.location <= segment.location && NSMaxRange($0.range) >= NSMaxRange(segment) }
                .min { $0.range.length < $1.range.length }
        }
        if holders.allSatisfy({ $0 != nil }) {
            var unique: [Formatting.Span] = []
            for span in holders.compactMap({ $0 }) where !unique.contains(span) { unique.append(span) }
            var change = TextChange(edits: removing(unique))
            change.keepSelection(selection)
            return change
        }

        var edits: [TextChange.Edit] = []
        segments = zip(segments, holders).filter { $0.1 == nil }.map(\.0)
        for index in segments.indices {
            var segment = segments[index]
            // Pairs of this kind that the segment touches become part of the one around it.
            let touched = same.filter { NSIntersectionRange($0.range, segment).length > 0 }
            for span in touched { segment = NSUnionRange(segment, span.range) }
            segments[index] = segment
            edits += removing(touched)
            edits.append(.init(range: NSRange(location: segment.location, length: 0), text: marker))
            edits.append(.init(range: NSRange(location: NSMaxRange(segment), length: 0), text: marker))
        }
        var change = TextChange(edits: edits)
        change.keepSelection(selection)
        // Only if every pair is read as one.
        let (newText, newMentions) = change.applied(to: text, mentions: mentions)
        let formed = Formatting.spans(in: newText, mentions: newMentions).filter { $0.style == style }
        // "*" around "**both**" starts inside the "***", so a pair may begin a marker or two further in.
        let isFormed = segments.allSatisfy { segment in
            let start = change.moved(segment.location, isStart: false)
            let end = change.moved(NSMaxRange(segment), isStart: true)
            return formed.contains { abs($0.range.location - start) <= 2 && abs(NSMaxRange($0.range) - end) <= 2 }
        }
        return isFormed ? change : nil
    }

    /// The parts of the selection that a pair can go around: one for each line, without its spaces and its prefix.
    private static func segments(of selection: NSRange, text: String, spans: [Formatting.Span]) -> [NSRange] {
        let string = text as NSString
        let code = spans.filter { $0.style == .codeBlock }.map(\.range)
        let prefixes = spans.filter { [.bullet, .number, .quote].contains($0.style) }.map(\.markers[0])
        return lines(of: selection, in: string).compactMap { line in
            guard !code.contains(where: { NSIntersectionRange($0, line).length > 0 }) else { return nil }
            var start = max(line.location, selection.location)
            var end = min(NSMaxRange(line), NSMaxRange(selection))
            if let prefix = prefixes.first(where: { $0.location == line.location }) { start = max(start, NSMaxRange(prefix)) }
            func isSpace(_ index: Int) -> Bool {
                UnicodeScalar(string.character(at: index))?.properties.isWhitespace == true
            }
            while start < end, isSpace(start) { start += 1 }
            while end > start, isSpace(end - 1) { end -= 1 }
            return end > start ? NSRange(location: start, length: end - start) : nil
        }
    }

    /// The lines the selection touches, without their line breaks.
    private static func lines(of selection: NSRange, in string: NSString) -> [NSRange] {
        var lines: [NSRange] = []
        var position = selection.location
        repeat {
            var start = 0, end = 0, contentsEnd = 0
            string.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: position, length: 0))
            lines.append(NSRange(location: start, length: contentsEnd - start))
            guard end > position else { break }
            position = end
        } while position < NSMaxRange(selection)
        return lines
    }

    private static func grown(_ selection: NSRange, over mentions: [Mention]) -> NSRange {
        var result = selection
        for mention in mentions {
            let isCaretInside = selection.length == 0 && selection.location > mention.range.location
                && selection.location < NSMaxRange(mention.range)
            if isCaretInside { return NSRange(location: NSMaxRange(mention.range), length: 0) }
            if NSIntersectionRange(result, mention.range).length > 0 { result = NSUnionRange(result, mention.range) }
        }
        return result
    }

    /// Markers with nothing between them yet and the caret in the middle, as a command without a selection leaves them.
    private static func isEmptyPair(_ style: Formatting.Style, text: String, caret: Int) -> Bool {
        guard let marker = style.marker, let unit = marker.utf16.first else { return false }
        let units = Array(text.utf16)
        var before = 0, after = 0
        while before < caret, units[caret - before - 1] == unit { before += 1 }
        while caret + after < units.count, units[caret + after] == unit { after += 1 }
        let count = min(before, after)
        return style == .italic ? count == 1 || count == 3 : count >= marker.utf16.count
    }

    private static func togglePrefix(
        _ command: FormatCommand, text: String, selection: NSRange, mentions: [Mention]
    ) -> TextChange? {
        let string = text as NSString
        let spans = Formatting.spans(in: text, mentions: mentions)
        let code = spans.filter { $0.style == .codeBlock }.map(\.range)
        var targets = lines(of: selection, in: string).filter { line in
            !code.contains { NSLocationInRange(line.location, $0) }
        }
        if targets.count > 1 { targets = targets.filter { !string.substring(with: $0).allSatisfy(\.isWhitespace) } }
        guard !targets.isEmpty else { return nil }
        func prefix(at line: NSRange) -> Formatting.Span? {
            spans.first { [.bullet, .number, .quote].contains($0.style) && $0.range.location == line.location }
        }
        let isOn = targets.allSatisfy { prefix(at: $0)?.style == command.style }
        var number = targets[0].location > 0
            ? Self.number(of: string.substring(with: lines(of: NSRange(location: targets[0].location - 1, length: 0), in: string)[0])) ?? 0
            : 0
        var change = TextChange(edits: targets.map { line in
            let old = prefix(at: line)?.markers[0] ?? NSRange(location: line.location, length: 0)
            if isOn { return .init(range: old, text: "") }
            number += 1
            return .init(range: old, text: command == .bulletList ? "- " : command == .quote ? "> " : "\(number). ")
        })
        change.keepSelection(selection)
        return change
    }

    /// The number of a numbered line.
    private static func number(of line: String) -> Int? {
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard line.dropFirst(digits.count).hasPrefix(". ") else { return nil }
        return Int(digits)
    }

    // MARK: ⇧Return

    /// The next line of a list or quote begins with its marker, and an empty item ends it. Nil for a plain new line.
    static func newLine(text: String, selection: NSRange, mentions: [Mention]) -> TextChange? {
        let string = text as NSString
        let line = lines(of: NSRange(location: selection.location, length: 0), in: string)[0]
        let spans = Formatting.spans(in: text, mentions: mentions)
        guard let span = spans.first(where: { [.bullet, .number, .quote].contains($0.style) && $0.range.location == line.location }),
              selection.location >= NSMaxRange(span.markers[0])
        else { return nil }
        if selection.length == 0, string.substring(with: span.content).allSatisfy(\.isWhitespace) {
            return TextChange(edits: [.init(range: span.range, text: "")], selection: NSRange(location: line.location, length: 0))
        }
        let current = number(of: string.substring(with: line))
        let marker = switch span.style {
        case .bullet: "- "
        case .quote: "> "
        default: "\((current ?? 0) + 1). "
        }
        var change = TextChange(edits: [.init(range: selection, text: "\n" + marker)])
        change.selection = NSRange(location: selection.location + 1 + marker.utf16.count, length: 0)
        // The numbers that follow move up by one.
        if span.style == .number, var expected = current, NSMaxRange(selection) <= NSMaxRange(line) {
            var next = NSMaxRange(string.lineRange(for: line))
            while next < string.length {
                let following = lines(of: NSRange(location: next, length: 0), in: string)[0]
                let content = string.substring(with: following)
                guard number(of: content) == expected + 1 else { break }
                expected += 1
                let digits = content.prefix { $0.isNumber }.utf16.count
                change.edits.append(.init(range: NSRange(location: following.location, length: digits), text: "\(expected + 1)"))
                next = NSMaxRange(string.lineRange(for: following))
            }
        }
        return change
    }

    // MARK: Links

    struct Link: Equatable {
        /// What the new link replaces.
        var range: NSRange
        var name: String
        var address: String
        /// A named link is there, which can be removed.
        var isNamed: Bool
    }

    /// The link under the caret or around the selection, or one to make from the selection.
    static func link(text: String, selection: NSRange, mentions: [Mention]) -> Link {
        let string = text as NSString
        for span in Formatting.spans(in: text, mentions: mentions) {
            guard case .link(let address) = span.style, span.range.location <= selection.location,
                  NSMaxRange(selection) <= NSMaxRange(span.range)
            else { continue }
            let isNamed = !span.markers.isEmpty
            return Link(range: span.range, name: isNamed ? string.substring(with: span.content) : "", address: address, isNamed: isNamed)
        }
        let selected = string.substring(with: selection)
        let isAddress = webAddress(selected) != nil
        return Link(range: selection, name: isAddress ? "" : selected, address: isAddress ? selected : "", isNamed: false)
    }

    /// Nil when the two do not make a link, or when it would take a mention apart. Without a name the address
    /// stands for itself.
    static func setLink(name: String, address: String, replacing range: NSRange, text: String, mentions: [Mention]) -> TextChange? {
        var address = address.trimmingCharacters(in: .whitespacesAndNewlines).replacing(" ", with: "%20")
        guard !address.isEmpty else { return nil }
        if !address.contains("://"), !address.lowercased().hasPrefix("mailto:") {
            address = (address.contains("@") && !address.contains("/") ? "mailto:" : "https://") + address
        }
        let name = name.filter { !"[]`".contains($0) && !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        guard MessageHTML.safeLink(address) != nil,
              !mentions.contains(where: { NSIntersectionRange($0.range, range).length > 0 })
        else { return nil }
        let markup = name.isEmpty ? address : "[\(name)](\(address))"
        var change = TextChange(edits: [.init(range: range, text: markup)])
        change.selection = NSRange(location: range.location + markup.utf16.count, length: 0)
        let (newText, newMentions) = change.applied(to: text, mentions: mentions)
        let made = Formatting.spans(in: newText, mentions: newMentions).contains {
            if case .link(let url) = $0.style { url == address && $0.range.location == range.location } else { false }
        }
        return made ? change : nil
    }

    static func removeLink(_ link: Link) -> TextChange {
        TextChange(
            edits: [.init(range: link.range, text: link.name)],
            selection: NSRange(location: link.range.location + link.name.utf16.count, length: 0))
    }

    /// One web address and nothing else.
    private static func webAddress(_ text: String) -> URL? {
        let start = text.prefix(8).lowercased()
        guard start.hasPrefix("http://") || start.hasPrefix("https://"), !text.contains(where: \.isWhitespace) else { return nil }
        return MessageHTML.safeLink(text)
    }

    /// An address pasted on selected words makes them a link, as on the web. Nil for a plain paste.
    static func pastedLink(_ pasted: String, text: String, selection: NSRange, mentions: [Mention]) -> TextChange? {
        let address = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard selection.length > 0, webAddress(address) != nil else { return nil }
        let selected = (text as NSString).substring(with: selection)
        guard webAddress(selected) == nil, !selected.contains(where: { $0.isNewline || "[]`".contains($0) }),
              selected == selected.trimmingCharacters(in: .whitespaces),
              // Not into a link or code that is there already.
              !Formatting.spans(in: text, mentions: mentions).contains(where: { span in
                  switch span.style {
                  case .link, .code, .codeBlock: NSIntersectionRange(span.range, selection).length > 0
                  default: false
                  }
              })
        else { return nil }
        return setLink(name: selected, address: address, replacing: selection, text: text, mentions: mentions)
    }

    // MARK: What the caret is in

    static func active(text: String, selection: NSRange, mentions: [Mention]) -> Set<FormatCommand> {
        let spans = Formatting.spans(in: text, mentions: mentions)
        let string = text as NSString
        guard NSMaxRange(selection) <= string.length else { return [] }
        let lineStarts = lines(of: selection, in: string).map(\.location)
        return Set(FormatCommand.allCases.filter { command in
            let same = spans.filter { $0.style == command.style }
            switch command {
            case .bulletList, .numberedList, .quote:
                return lineStarts.allSatisfy { start in same.contains { $0.range.location == start } }
            default:
                if selection.length == 0 {
                    return same.contains { $0.range.location < selection.location && selection.location < NSMaxRange($0.range) }
                        || isEmptyPair(command.style, text: text, caret: selection.location)
                }
                return same.contains { $0.range.location <= selection.location && NSMaxRange($0.range) >= NSMaxRange(selection) }
            }
        })
    }
}
