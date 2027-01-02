import Foundation

/// A picked `@user` or `#channel` mention inside plain composer text.
public struct Mention: Sendable, Hashable, Codable {
    public enum Kind: Sendable, Hashable, Codable {
        case user
        case channel
    }

    public var kind: Kind
    public var id: String
    public var label: String
    /// UTF-16 range in the plain text, "@" or "#" included.
    public var range: NSRange

    public init(kind: Kind, id: String, label: String, range: NSRange) {
        self.kind = kind
        self.id = id
        self.label = label
        self.range = range
    }

    public var sigil: String { kind == .user ? "@" : "#" }
    public var displayText: String { sigil + label }

    /// Shifts or drops mentions after a single UTF-16 edit `(editRange, replacementLength)`.
    /// Pure function:
    /// - Mentions strictly after the edit shift by `replacementLength - editRange.length`.
    /// - Mentions strictly before the edit stay untouched.
    /// - Any edit touching the interior of a mention drops it back to plain text.
    public static func adjusting(_ mentions: [Mention], editRange: NSRange, replacementLength: Int) -> [Mention] {
        guard editRange.location != NSNotFound, editRange.location >= 0, editRange.length >= 0, replacementLength >= 0 else {
            return mentions
        }
        let editStart = editRange.location
        let editEnd = editRange.location + editRange.length
        let delta = replacementLength - editRange.length
        return mentions.compactMap { mention in
            let start = mention.range.location
            let end = start + mention.range.length
            if editEnd <= start {
                var moved = mention
                moved.range = NSRange(location: start + delta, length: mention.range.length)
                return moved
            } else if editStart >= end {
                return mention
            } else {
                return nil
            }
        }
    }

    /// Replaces `triggerRange` with `@label ` (or `#label `) and updates existing mentions in step.
    /// Returns the new text, updated mentions, and caret UTF-16 offset right after the trailing space.
    public static func inserting(
        kind: Kind, id: String, label: String, replacing triggerRange: NSRange,
        in text: String, mentions: [Mention]
    ) -> (text: String, mentions: [Mention], caret: Int) {
        let token = (kind == .user ? "@" : "#") + label
        let replacement = token + " "
        let nsText = text as NSString
        guard triggerRange.location >= 0, triggerRange.length >= 0,
              NSMaxRange(triggerRange) <= nsText.length
        else {
            return (text, mentions, triggerRange.location)
        }
        let newText = nsText.replacingCharacters(in: triggerRange, with: replacement)
        var updated = adjusting(mentions, editRange: triggerRange, replacementLength: (replacement as NSString).length)
        let mentionRange = NSRange(location: triggerRange.location, length: (token as NSString).length)
        updated.append(Mention(kind: kind, id: id, label: label, range: mentionRange))
        updated.sort { $0.range.location < $1.range.location }
        return (newText, updated, triggerRange.location + (replacement as NSString).length)
    }

    /// Trims leading and trailing whitespace/newlines while keeping mention UTF-16 ranges aligned.
    public static func trimming(_ text: String, mentions: [Mention]) -> (text: String, mentions: [Mention]) {
        let text = Formatting.droppingEmptyLastItem(text)
        guard !text.isEmpty else { return ("", []) }
        var leading = 0
        for character in text {
            if character.isWhitespace { leading += character.utf16.count } else { break }
        }
        let totalUTF16 = text.utf16.count
        if leading >= totalUTF16 { return ("", []) }
        var trailing = 0
        for character in text.reversed() {
            if character.isWhitespace { trailing += character.utf16.count } else { break }
        }
        let trimmedLength = totalUTF16 - leading - trailing
        let nsText = text as NSString
        let trimmed = nsText.substring(with: NSRange(location: leading, length: trimmedLength))
        var adjusted = mentions
        if trailing > 0 {
            adjusted = adjusting(adjusted, editRange: NSRange(location: leading + trimmedLength, length: trailing), replacementLength: 0)
        }
        if leading > 0 {
            adjusted = adjusting(adjusted, editRange: NSRange(location: 0, length: leading), replacementLength: 0)
        }
        return (trimmed, adjusted)
    }

    /// Filters mentions to valid, non-overlapping ranges inside `text` whose text still matches `sigil + label`.
    static func sanitized(_ mentions: [Mention], in text: String) -> [Mention] {
        guard !mentions.isEmpty else { return [] }
        let nsText = text as NSString
        let total = nsText.length
        let sorted = mentions.sorted {
            if $0.range.location != $1.range.location { return $0.range.location < $1.range.location }
            return $0.range.length < $1.range.length
        }
        var kept: [Mention] = []
        kept.reserveCapacity(sorted.count)
        var lastEnd = 0
        for mention in sorted {
            guard !mention.id.isEmpty,
                  mention.range.location >= lastEnd,
                  mention.range.length > 1,
                  NSMaxRange(mention.range) <= total,
                  nsText.substring(with: mention.range) == mention.displayText
            else { continue }
            kept.append(mention)
            lastEnd = NSMaxRange(mention.range)
        }
        return kept
    }
}

/// An active `@query` or `#query` token right before the caret.
public struct MentionTrigger: Sendable, Equatable {
    public var kind: Mention.Kind
    public var query: String
    /// UTF-16 range from the trigger (`@` or `#`) to the caret.
    public var range: NSRange

    public init(kind: Mention.Kind, query: String, range: NSRange) {
        self.kind = kind
        self.query = query
        self.range = range
    }

    /// Finds an active `@` or `#` trigger right before `caret` (UTF-16 offset).
    /// Rejects triggers preceded by a word character (so emails like `a@b.com` never open the list).
    /// Queries containing a space stay open only while `hasMatches(kind, query)` returns true.
    public static func detect(
        in text: String,
        caret: Int,
        existingMentions: [Mention] = [],
        hasMatches: (Mention.Kind, String) -> Bool
    ) -> MentionTrigger? {
        let utf16 = text.utf16
        let length = utf16.count
        guard caret > 0, caret <= length else { return nil }
        // Do not trigger while the caret sits strictly inside an existing mention.
        if existingMentions.contains(where: { caret > $0.range.location && caret < NSMaxRange($0.range) }) {
            return nil
        }

        let maxLookback = 80
        let stopIndex = max(0, caret - maxLookback)
        let caretIdx = utf16.index(utf16.startIndex, offsetBy: caret)
        var cursor = caretIdx
        var offset = caret

        // Collect potential trigger positions from closest to furthest.
        var found: MentionTrigger?
        while offset > stopIndex {
            cursor = utf16.index(before: cursor)
            offset -= 1
            let unit = utf16[cursor]
            // Stop at a line break.
            if unit == 0x0A || unit == 0x0D { break }
            // Stop if we stepped back into an existing picked mention.
            if existingMentions.contains(where: { offset >= $0.range.location && offset < NSMaxRange($0.range) }) {
                break
            }
            guard unit == 0x40 /* @ */ || unit == 0x23 /* # */ else { continue }
            // Character right before trigger must not be a word character (letter, number, underscore).
            if offset > 0, isWordCharacter(before: cursor, in: text) { continue }
            let kind: Mention.Kind = unit == 0x40 ? .user : .channel
            let queryStart = utf16.index(after: cursor)
            let query = String(utf16[queryStart..<caretIdx]) ?? ""
            // Reject queries that start with whitespace ("@ hello").
            if let first = query.first, first.isWhitespace { continue }
            let triggerRange = NSRange(location: offset, length: caret - offset)
            let containsSpace = query.contains(where: \.isWhitespace)
            if containsSpace {
                if hasMatches(kind, query) {
                    found = MentionTrigger(kind: kind, query: query, range: triggerRange)
                    break
                }
                // Keep scanning earlier in case there is an outer trigger (unlikely, capped by maxLookback).
                continue
            } else {
                found = MentionTrigger(kind: kind, query: query, range: triggerRange)
                break
            }
        }
        return found
    }

    private static func isWordCharacter(before cursor: String.UTF16View.Index, in text: String) -> Bool {
        // `cursor` sits on '@' or '#' (ASCII), so it is always a Unicode scalar boundary.
        guard let scalarPos = cursor.samePosition(in: text.unicodeScalars),
              scalarPos > text.unicodeScalars.startIndex
        else { return false }
        let scalar = text.unicodeScalars[text.unicodeScalars.index(before: scalarPos)]
        return scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "_"
    }
}

/// Pre-folded search index for fast, accent-insensitive mention autocomplete (well under 5 ms for 1,000+ people).
public struct MentionIndex: Sendable {
    public struct UserEntry: Sendable, Hashable {
        public let user: User
        public let displayName: String
        let foldedName: String
        let foldedWords: [String]
        let isMe: Bool
    }

    public struct ChannelEntry: Sendable, Hashable {
        public let channel: Channel
        public let displayName: String
        let foldedName: String
        let foldedWords: [String]
    }

    public let users: [UserEntry]
    public let channels: [ChannelEntry]

    public init(users: [User], currentUserID: String, channels: [Channel]) {
        self.users = users.compactMap { user in
            guard user.isEnabled else { return nil }
            let display = user.fullName.isEmpty ? user.id : user.fullName
            let folded = Self.fold(display)
            return UserEntry(
                user: user,
                displayName: display,
                foldedName: folded,
                foldedWords: Self.words(folded),
                isMe: user.id == currentUserID
            )
        }.sorted { a, b in
            if a.isMe != b.isMe { return !a.isMe }
            if a.foldedName != b.foldedName { return a.foldedName < b.foldedName }
            return a.user.id < b.user.id
        }

        self.channels = channels.compactMap { channel in
            guard !channel.isDirectMessage else { return nil }
            let display = channel.name
            let folded = Self.fold(display)
            return ChannelEntry(
                channel: channel,
                displayName: display,
                foldedName: folded,
                foldedWords: Self.words(folded)
            )
        }.sorted { a, b in
            if a.foldedName != b.foldedName { return a.foldedName < b.foldedName }
            let aw = a.channel.workspace ?? "", bw = b.channel.workspace ?? ""
            if aw != bw { return aw < bw }
            return a.channel.id < b.channel.id
        }
    }

    /// Returns up to `limit` matching enabled users.
    /// Order: others before me; starts-with, then word-starts-with, then contains; then by name and id.
    public func searchUsers(_ query: String, limit: Int = 20) -> [User] {
        let rawFolded = Self.fold(query)
        let trimmed = rawFolded.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return Array(users.prefix(limit).map(\.user))
        }
        let hasTrailingSpace = rawFolded.last?.isWhitespace == true
        let queryWords = Self.words(trimmed)

        var matches: [(score: Int, entry: UserEntry)] = []
        matches.reserveCapacity(min(limit * 2, 64))

        for entry in users {
            guard let score = Self.score(
                name: entry.foldedName,
                nameWords: entry.foldedWords,
                query: hasTrailingSpace ? rawFolded : trimmed,
                trimmedQuery: trimmed,
                queryWords: queryWords,
                hasTrailingSpace: hasTrailingSpace
            ) else { continue }
            matches.append((score, entry))
        }

        matches.sort { a, b in
            if a.entry.isMe != b.entry.isMe { return !a.entry.isMe }
            if a.score != b.score { return a.score < b.score }
            if a.entry.foldedName != b.entry.foldedName { return a.entry.foldedName < b.entry.foldedName }
            return a.entry.user.id < b.entry.user.id
        }
        return matches.prefix(limit).map(\.entry.user)
    }

    /// Returns up to `limit` matching non-DM channels.
    /// Order: starts-with, then word-starts-with, then contains; then by name, workspace and id.
    public func searchChannels(_ query: String, limit: Int = 20) -> [Channel] {
        let rawFolded = Self.fold(query)
        let trimmed = rawFolded.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return Array(channels.prefix(limit).map(\.channel))
        }
        let hasTrailingSpace = rawFolded.last?.isWhitespace == true
        let queryWords = Self.words(trimmed)

        var matches: [(score: Int, entry: ChannelEntry)] = []
        matches.reserveCapacity(min(limit * 2, 64))

        for entry in channels {
            guard let score = Self.score(
                name: entry.foldedName,
                nameWords: entry.foldedWords,
                query: hasTrailingSpace ? rawFolded : trimmed,
                trimmedQuery: trimmed,
                queryWords: queryWords,
                hasTrailingSpace: hasTrailingSpace
            ) else { continue }
            matches.append((score, entry))
        }

        matches.sort { a, b in
            if a.score != b.score { return a.score < b.score }
            if a.entry.foldedName != b.entry.foldedName { return a.entry.foldedName < b.entry.foldedName }
            let aw = a.entry.channel.workspace ?? "", bw = b.entry.channel.workspace ?? ""
            if aw != bw { return aw < bw }
            return a.entry.channel.id < b.entry.channel.id
        }
        return matches.prefix(limit).map(\.entry.channel)
    }

    public func hasMatches(kind: Mention.Kind, query: String) -> Bool {
        switch kind {
        case .user: !searchUsers(query, limit: 1).isEmpty
        case .channel: !searchChannels(query, limit: 1).isEmpty
        }
    }

    private static func score(
        name: String,
        nameWords: [String],
        query: String,
        trimmedQuery: String,
        queryWords: [String],
        hasTrailingSpace: Bool
    ) -> Int? {
        if name.hasPrefix(query) { return 0 }
        if !hasTrailingSpace {
            if !queryWords.isEmpty && queryWords.allSatisfy({ part in nameWords.contains { $0.hasPrefix(part) } }) {
                return 1
            }
            return name.contains(trimmedQuery) ? 2 : nil
        }
        // Trailing space: keep matching across the space only when the name itself contains that space sequence.
        return name.contains(query) ? 2 : nil
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func words(_ text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
