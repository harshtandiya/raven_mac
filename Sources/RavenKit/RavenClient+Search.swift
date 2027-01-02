import Foundation

public enum SearchKind: String, Sendable, CaseIterable, Hashable {
    case messages = "Messages"
    case files = "Files"
    case links = "Links"
}

public struct SearchQuery: Sendable, Equatable {
    public var text: String
    public var kind: SearchKind
    public var authorID: String?
    public var channelID: String?

    public init(text: String = "", kind: SearchKind = .messages, authorID: String? = nil, channelID: String? = nil) {
        self.text = text
        self.kind = kind
        self.authorID = authorID
        self.channelID = channelID
    }

    public var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A query of spaces with no filters is not a search. Picking Files or Links alone lists the newest of that kind.
    public var isEmpty: Bool { trimmedText.isEmpty && authorID == nil && channelID == nil && kind == .messages }
}

public struct SearchCursor: Sendable, Equatable {
    public var creation: String
    /// For `sqlite_search`, the `doc_id` ("Raven Message:<name>"). For `get_channel_files`, the message name.
    public var id: String
    /// For `search_links`, which pages by offset.
    public var offset: Int

    public init(creation: String = "", id: String = "", offset: Int = 0) {
        self.creation = creation
        self.id = id
        self.offset = offset
    }
}

public struct SearchResult: Identifiable, Sendable, Hashable {
    public var id: String
    public var messageID: String
    /// Raw id sent back as `cursor_id` on the next page.
    public var cursorID: String
    public var channelID: String
    /// Set when `channelID` is a thread channel.
    public var parentChannelID: String?
    public var isThreadMessage: Bool
    public var isThreadRoot: Bool
    public var isDirectMessage: Bool
    public var authorID: String
    public var createdAt: String
    public var kind: SearchKind
    public var messageType: Message.Kind
    public var snippet: String
    /// True only when the server wrapped matched words in `<mark>` (non-empty query on `sqlite_search`).
    public var isHighlighted: Bool
    public var fileName: String?
    public var fileType: String?
    public var fileSize: Int?
    public var filePath: String?
    public var linkURL: String?
    public var linkTitle: String?
    public var linkSiteName: String?

    public init(
        id: String, messageID: String, cursorID: String? = nil, channelID: String, parentChannelID: String? = nil,
        isThreadMessage: Bool = false, isThreadRoot: Bool = false, isDirectMessage: Bool = false,
        authorID: String, createdAt: String, kind: SearchKind = .messages, messageType: Message.Kind = .text,
        snippet: String = "", isHighlighted: Bool = false, fileName: String? = nil, fileType: String? = nil,
        fileSize: Int? = nil, filePath: String? = nil, linkURL: String? = nil, linkTitle: String? = nil,
        linkSiteName: String? = nil
    ) {
        self.id = id
        self.messageID = messageID
        self.cursorID = cursorID ?? messageID
        self.channelID = channelID
        self.parentChannelID = parentChannelID
        self.isThreadMessage = isThreadMessage
        self.isThreadRoot = isThreadRoot
        self.isDirectMessage = isDirectMessage
        self.authorID = authorID
        self.createdAt = createdAt
        self.kind = kind
        self.messageType = messageType
        self.snippet = snippet
        self.isHighlighted = isHighlighted
        self.fileName = fileName
        self.fileType = fileType
        self.fileSize = fileSize
        self.filePath = filePath
        self.linkURL = linkURL
        self.linkTitle = linkTitle
        self.linkSiteName = linkSiteName
    }
}

public struct SearchPage: Sendable, Equatable {
    public var results: [SearchResult]
    public var hasMore: Bool
    public var nextCursor: SearchCursor?

    public init(results: [SearchResult], hasMore: Bool, nextCursor: SearchCursor? = nil) {
        self.results = results
        self.hasMore = hasMore
        self.nextCursor = nextCursor
    }
}

/// Parses FTS snippet text safely: only paired, non-nested `<mark>...</mark>` spans become marks
/// when `highlighted` is true. Everything else—including `<b>`, `&lt;`, and stray `<mark>`—stays literal text.
public enum SearchSnippet {
    public struct Segment: Sendable, Equatable {
        public var text: String
        public var isMarked: Bool

        public init(text: String, isMarked: Bool) {
            self.text = text
            self.isMarked = isMarked
        }
    }

    private static let openTag = "<mark>"
    private static let closeTag = "</mark>"

    public static func parse(_ raw: String, highlighted: Bool) -> [Segment] {
        guard !raw.isEmpty else { return [] }
        guard highlighted else { return [Segment(text: raw, isMarked: false)] }

        var segments: [Segment] = []
        var cursor = raw.startIndex

        func append(_ slice: Substring, marked: Bool) {
            guard !slice.isEmpty else { return }
            let text = String(slice)
            if !marked, let last = segments.last, !last.isMarked {
                segments[segments.count - 1].text += text
            } else {
                segments.append(Segment(text: text, isMarked: marked))
            }
        }

        while cursor < raw.endIndex {
            guard let open = raw[cursor...].range(of: openTag) else {
                append(raw[cursor...], marked: false)
                break
            }
            append(raw[cursor..<open.lowerBound], marked: false)

            let innerStart = open.upperBound
            guard let close = raw[innerStart...].range(of: closeTag) else {
                // Unclosed `<mark>`: treat it and everything after as literal text.
                append(raw[open.lowerBound...], marked: false)
                break
            }
            if let nestedOpen = raw[innerStart..<close.lowerBound].range(of: openTag) {
                // Another `<mark>` arrived before `</mark>`: the earlier one was literal text.
                append(raw[open.lowerBound..<nestedOpen.lowerBound], marked: false)
                cursor = nestedOpen.lowerBound
                continue
            }
            let inner = raw[innerStart..<close.lowerBound]
            if inner.isEmpty {
                append(raw[open.lowerBound..<close.upperBound], marked: false)
            } else {
                append(inner, marked: true)
            }
            cursor = close.upperBound
        }
        return segments
    }

    public static func plain(_ raw: String, highlighted: Bool) -> String {
        parse(raw, highlighted: highlighted).map(\.text).joined()
    }
}

extension SearchResult {
    private static func author(of row: WireObject) -> String? {
        let bot = row.flag("is_bot_message") == true ? row.string("bot") : nil
        return bot ?? row.string("author") ?? row.string("owner")
    }

    /// Decodes a row from `raven.api.search.sqlite_search`.
    init?(sqliteRow row: WireObject, kind: SearchKind, highlighted: Bool) {
        guard let messageID = row.string("name"), let channelID = row.string("channel_id"),
              let createdAt = row.string("creation"), let authorID = Self.author(of: row)
        else { return nil }
        let cursorID = row.string("id") ?? "Raven Message:\(messageID)"
        let isThreadMessage = row.flag("is_thread_message") ?? false
        let rawParent = row.string("parent_channel_id")
        let parentID = isThreadMessage && rawParent != channelID ? rawParent : nil
        let msgType = Message.kind(row)
        let title = row.string("title") ?? ""
        let content = row.string("content") ?? ""
        let filePath = row.string("internal_link")
        let plainTitle = SearchSnippet.plain(title, highlighted: highlighted)
        let derivedFileName = filePath.flatMap { Self.fileName(from: $0) }
        let fileName = plainTitle.isEmpty ? derivedFileName : plainTitle
        let fileType = row.string("file_type") ?? fileName.flatMap { Self.fileExtension(from: $0) }

        self.init(
            id: messageID,
            messageID: messageID,
            cursorID: cursorID,
            channelID: channelID,
            parentChannelID: parentID,
            isThreadMessage: isThreadMessage,
            isThreadRoot: row.flag("is_thread") ?? false,
            isDirectMessage: row.flag("is_direct_message") ?? false,
            authorID: authorID,
            createdAt: createdAt,
            kind: kind,
            messageType: msgType,
            snippet: content,
            isHighlighted: highlighted,
            fileName: kind == .files ? fileName : nil,
            fileType: kind == .files ? fileType?.uppercased() : nil,
            fileSize: kind == .files ? row.bytes("file_size") : nil,
            filePath: kind == .files ? filePath : nil
        )
    }

    /// Decodes a row from `raven.api.search.get_channel_files`.
    init?(fileRow row: WireObject, channelID: String) {
        guard let messageID = row.string("id"), let createdAt = row.string("creation"),
              let authorID = Self.author(of: row)
        else { return nil }
        let path = row.string("internal_link")
        let name = path.flatMap(Self.fileName(from:)) ?? "File"
        let ext = Self.fileExtension(from: name)?.uppercased()
        self.init(
            id: messageID,
            messageID: messageID,
            cursorID: messageID,
            channelID: channelID,
            authorID: authorID,
            createdAt: createdAt,
            kind: .files,
            messageType: Message.kind(row),
            snippet: name,
            isHighlighted: false,
            fileName: name,
            fileType: ext,
            fileSize: row.bytes("file_size"),
            filePath: path
        )
    }

    /// Decodes a row from `raven.api.search.search_links`.
    init?(linkRow row: WireObject) {
        guard let messageID = row.string("id"), let channelID = row.string("channel_id"),
              let createdAt = row.string("creation"), let authorID = Self.author(of: row),
              let url = row.string("url")
        else { return nil }
        let isThreadMessage = row.flag("is_thread") ?? false
        let rawParent = row.string("parent_channel_id")
        let parentID = isThreadMessage && rawParent != channelID ? rawParent : nil
        let title = row.string("title")
        let snippet = row.string("description") ?? row.string("content") ?? ""
        self.init(
            id: "\(messageID)::\(url)",
            messageID: messageID,
            cursorID: messageID,
            channelID: channelID,
            parentChannelID: parentID,
            isThreadMessage: isThreadMessage,
            isThreadRoot: false,
            isDirectMessage: row.flag("is_direct_message") ?? false,
            authorID: authorID,
            createdAt: createdAt,
            kind: .links,
            messageType: .text,
            snippet: snippet,
            isHighlighted: false,
            linkURL: url,
            linkTitle: title,
            linkSiteName: row.string("site_name")
        )
    }

    static func fileName(from path: String) -> String? {
        guard let last = path.split(separator: "?").first?.split(separator: "/").last else { return nil }
        let decoded = last.removingPercentEncoding ?? String(last)
        return decoded.isEmpty ? nil : decoded
    }

    static func fileExtension(from name: String) -> String? {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
        let ext = name[name.index(after: dot)...]
        return ext.isEmpty ? nil : String(ext)
    }
}

extension RavenClient {
    /// Searches messages, files or links. Returns an empty page when the query and filters are all empty.
    public func search(_ query: SearchQuery, after cursor: SearchCursor? = nil, limit: Int = 30) async throws -> SearchPage {
        guard !query.isEmpty else { return SearchPage(results: [], hasMore: false) }
        let pageSize = max(1, min(limit, 100))
        switch query.kind {
        case .messages:
            return try await sqliteSearch(query, messageType: "Text", after: cursor, limit: pageSize)
        case .files:
            if let channelID = query.channelID {
                return try await channelFilesSearch(query, channelID: channelID, after: cursor, limit: pageSize)
            }
            return try await sqliteSearch(query, messageType: ["File", "Image"], after: cursor, limit: pageSize)
        case .links:
            return try await linksSearch(query, after: cursor, limit: pageSize)
        }
    }

    /// Loads a page centered on `messageID` without advancing `last_visit`.
    public func messages(in channelID: String, around messageID: String, limit: Int = 50) async throws -> MessagePage {
        let parameters = [
            ("channel_id", channelID),
            ("base_message", messageID),
            ("limit", String(max(2, min(limit, 100)))),
            ("update_last_visit", "false"),
        ]
        let reply = try await http.get("raven.api.chat_stream.get_messages", parameters)
        guard let page = MessagePage(reply, channelID: channelID) else { throw RavenError.badResponse }
        return page
    }

    /// Loads messages newer than `messageID` (optionally including it) without advancing `last_visit`.
    public func messages(
        in channelID: String, after messageID: String, includeFrom: Bool = false, limit: Int = 50
    ) async throws -> MessagePage {
        let parameters = [
            ("channel_id", channelID),
            ("from_message", messageID),
            ("limit", String(max(1, min(limit, 100)))),
            ("update_last_visit", "false"),
            ("include_from_message", includeFrom ? "true" : "false"),
        ]
        let reply = try await http.get("raven.api.chat_stream.get_newer_messages", parameters)
        guard let page = MessagePage(reply, channelID: channelID) else { throw RavenError.badResponse }
        return page
    }

    /// Turns search errors—including missing methods and an unbuilt index—into plain words.
    public static func searchErrorMessage(for error: any Error) -> String {
        switch error as? RavenError {
        case .offline:
            return "Can't reach the site. Check your connection and try again."
        case .notAuthorized:
            return "The site didn't accept your login."
        case .ravenUnavailable:
            return "Search isn't available on this site."
        case .server(404, _):
            return "Search isn't available on this site."
        case .server(417, let message):
            let lower = message.lowercased()
            if lower.contains("does not exist") || lower.contains("build the index") || lower.contains("not indexed") {
                return "Search is still being set up on this site. Try again in a few minutes."
            }
            if lower.contains("has no attribute") || lower.contains("no module") || lower.contains("not whitelisted")
                || lower.contains("sqlite_search") || lower.contains("search_links") || lower.contains("get_channel_files")
                || message.isEmpty {
                return "Search isn't available on this site."
            }
            return message
        case .server(let status, let message):
            return message.isEmpty ? "Search failed (\(status)). Try again." : message
        case .badResponse:
            return "Search returned an answer this app doesn't understand."
        case nil:
            return error.localizedDescription
        }
    }

    private func sqliteSearch(
        _ query: SearchQuery, messageType: Any, after cursor: SearchCursor?, limit: Int
    ) async throws -> SearchPage {
        var filters: [String: Any] = ["message_type": messageType]
        if let authorID = query.authorID { filters["owner"] = authorID }
        if let channelID = query.channelID { filters["channel_id"] = channelID }
        let filtersJSON = String(decoding: try JSONSerialization.data(withJSONObject: filters), as: UTF8.self)

        var parameters: [(String, String)] = [
            ("filters", filtersJSON),
            ("limit", String(limit)),
        ]
        let text = query.trimmedText
        if !text.isEmpty { parameters.append(("query", text)) }
        if let cursor, !cursor.creation.isEmpty, !cursor.id.isEmpty {
            parameters.append(("cursor_creation", cursor.creation))
            parameters.append(("cursor_id", cursor.id))
        }
        let fetched = try rows(await http.get("raven.api.search.sqlite_search", parameters))
        let results = fetched.compactMap { SearchResult(sqliteRow: $0, kind: query.kind, highlighted: !text.isEmpty) }
        let last = results.last
        let next = last.map { SearchCursor(creation: $0.createdAt, id: $0.cursorID) }
        return SearchPage(results: results, hasMore: fetched.count >= limit && next != nil, nextCursor: next)
    }

    private func channelFilesSearch(
        _ query: SearchQuery, channelID: String, after cursor: SearchCursor?, limit: Int
    ) async throws -> SearchPage {
        var parameters: [(String, String)] = [
            ("channel_id", channelID),
            ("limit", String(limit)),
        ]
        let text = query.trimmedText
        if !text.isEmpty { parameters.append(("search_text", text)) }
        if let authorID = query.authorID { parameters.append(("owner", authorID)) }
        if let cursor, !cursor.creation.isEmpty, !cursor.id.isEmpty {
            parameters.append(("cursor_creation", cursor.creation))
            parameters.append(("cursor_id", cursor.id))
        }
        let fetched = try rows(await http.get("raven.api.search.get_channel_files", parameters))
        let results = fetched.compactMap { SearchResult(fileRow: $0, channelID: channelID) }
        let last = results.last
        let next = last.map { SearchCursor(creation: $0.createdAt, id: $0.cursorID) }
        return SearchPage(results: results, hasMore: fetched.count >= limit && next != nil, nextCursor: next)
    }

    private func linksSearch(_ query: SearchQuery, after cursor: SearchCursor?, limit: Int) async throws -> SearchPage {
        let offset = cursor?.offset ?? 0
        var parameters: [(String, String)] = [
            ("start_after", String(offset)),
            ("limit", String(limit)),
        ]
        let text = query.trimmedText
        if !text.isEmpty { parameters.append(("search_text", text)) }
        if let authorID = query.authorID { parameters.append(("owner", authorID)) }
        if let channelID = query.channelID { parameters.append(("channel_id", channelID)) }
        let fetched = try rows(await http.get("raven.api.search.search_links", parameters))
        let results = fetched.compactMap(SearchResult.init(linkRow:))
        return SearchPage(
            results: results,
            hasMore: fetched.count >= limit,
            nextCursor: SearchCursor(offset: offset + fetched.count)
        )
    }
}
