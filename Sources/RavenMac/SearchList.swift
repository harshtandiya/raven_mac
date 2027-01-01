import AppKit
import RavenKit
import SwiftUI

/// Column 2 for the Search area: field, filter menu, removable filter tokens, and cursor-paged results.
struct SearchList: View {
    let session: Session
    @FocusState private var isFieldFocused: Bool
    @FocusState private var isListFocused: Bool

    private var hasActiveFilters: Bool {
        session.searchAuthorID != nil || session.searchChannelID != nil || session.searchKind != .messages
    }

    var body: some View {
        @Bindable var session = session
        let loader = session.searchLoader
        VStack(spacing: 0) {
            searchBar
                .padding(.horizontal, 10)
            if hasActiveFilters {
                activeTokens
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
            }
            List(selection: selection) {
                ForEach(loader.items) { result in
                    SearchResultRow(
                        session: session,
                        result: result,
                        isSelected: result.id == session.openedRow
                    )
                    .tag(result.id)
                    .pill(result.id == session.openedRow)
                }
                SearchMoreRow(loader: loader)
            }
            .focused($isListFocused)
            .onKeyPress(.return) { openSelectedFromKeyboard() }
            .onKeyPress(.escape) { handleEscape() }
            .columnList()
            .padding(.top, 4)
            .overlay { status(loader) }
        }
        .onAppear {
            if session.area == .search { isFieldFocused = true }
        }
        .onChange(of: session.searchFocusCount) {
            isFieldFocused = true
        }
        .onChange(of: session.searchText) {
            session.scheduleSearch()
        }
        #if DEBUG
        .onChange(of: isFieldFocused) { SearchFocusProbe.isFieldFocused = isFieldFocused }
        .onChange(of: isListFocused) { SearchFocusProbe.isListFocused = isListFocused }
        #endif
    }

    #if DEBUG
    enum SearchFocusProbe {
        static var isFieldFocused = false
        static var isListFocused = false
    }
    #endif

    private var searchBar: some View {
        @Bindable var session = session
        return HStack(spacing: 6) {
            TextField("Search", text: $session.searchText, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($isFieldFocused)
                .onSubmit {
                    session.runSearchNow()
                }
                .onKeyPress(.downArrow) { moveToResults() }
                .onKeyPress(.escape) { handleEscape() }
                .accessibilityLabel("Search messages")
            filterMenu
        }
    }

    private var prompt: String {
        switch session.searchKind {
        case .messages: "Search messages"
        case .files: "Search files"
        case .links: "Search links"
        }
    }

    private var filterMenu: some View {
        @Bindable var session = session
        let symbol = hasActiveFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
        return Menu {
            Section("Kind") {
                ForEach(SearchKind.allCases, id: \.self) { kind in
                    Button {
                        session.searchKind = kind
                        session.runSearchNow()
                    } label: {
                        if session.searchKind == kind {
                            Label(kind.rawValue, systemImage: "checkmark")
                        } else {
                            Text(kind.rawValue)
                        }
                    }
                }
            }
            Menu("From") {
                Button {
                    session.searchAuthorID = nil
                    session.runSearchNow()
                } label: {
                    choice("Anyone", isSelected: session.searchAuthorID == nil)
                }
                Divider()
                ForEach(people) { user in
                    Button {
                        session.searchAuthorID = user.id
                        session.runSearchNow()
                    } label: {
                        choice(user.id == session.me.id ? "\(user.fullName) (you)" : user.fullName, isSelected: session.searchAuthorID == user.id)
                    }
                }
            }
            Menu("In") {
                Button {
                    session.searchChannelID = nil
                    session.runSearchNow()
                } label: {
                    choice("Anywhere", isSelected: session.searchChannelID == nil)
                }
                let roomChannels = sortedChannels
                if !roomChannels.isEmpty {
                    Divider()
                    Section("Channels") {
                        ForEach(roomChannels) { channel in
                            Button {
                                session.searchChannelID = channel.id
                                session.runSearchNow()
                            } label: {
                                choice("#\(session.title(of: channel))", isSelected: session.searchChannelID == channel.id)
                            }
                        }
                    }
                }
                let dms = session.directMessages
                if !dms.isEmpty {
                    Divider()
                    Section("Direct Messages") {
                        ForEach(dms) { channel in
                            Button {
                                session.searchChannelID = channel.id
                                session.runSearchNow()
                            } label: {
                                choice(session.title(of: channel), isSelected: session.searchChannelID == channel.id)
                            }
                        }
                    }
                }
            }
            if hasActiveFilters {
                Divider()
                Button("Clear Filters", action: session.clearSearchFilters)
            }
        } label: {
            Image(systemName: symbol)
                .imageScale(.large)
                .foregroundStyle(hasActiveFilters ? .primary : .secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(hasActiveFilters ? "Filters, active" : "Filters")
        .help("Filter search results")
    }

    @ViewBuilder private func choice(_ label: String, isSelected: Bool) -> some View {
        if isSelected {
            Label(label, systemImage: "checkmark")
        } else {
            Text(label)
        }
    }

    private var activeTokens: some View {
        FlowLayout(spacing: 6) {
            if session.searchKind != .messages {
                FilterToken(label: session.searchKind.rawValue) {
                    session.searchKind = .messages
                    session.runSearchNow()
                }
            }
            if let authorID = session.searchAuthorID {
                FilterToken(label: "From: \(session.name(of: authorID))") {
                    session.searchAuthorID = nil
                    session.runSearchNow()
                }
            }
            if let channelID = session.searchChannelID {
                FilterToken(label: "In: \(session.searchChannelLabel(channelID))") {
                    session.searchChannelID = nil
                    session.runSearchNow()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func status(_ loader: SearchLoader) -> some View {
        if session.currentSearchQuery.isEmpty {
            ContentUnavailableView(
                "Search Messages",
                systemImage: "magnifyingglass",
                description: Text("Type a word or pick a filter to search.")
            )
        } else if loader.items.isEmpty {
            if let error = loader.error {
                ContentUnavailableView {
                    Label("Can't Search", systemImage: "exclamationmark.magnifyingglass")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again", action: loader.retry)
                }
            } else if loader.isLoading || !loader.isLoaded {
                ProgressView().controlSize(.small)
            } else {
                ContentUnavailableView(
                    "No Results",
                    systemImage: "magnifyingglass",
                    description: Text(session.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "Try a different filter."
                        : "Nothing matched your search.")
                )
            }
        }
    }

    private var people: [User] {
        session.users.values
            .filter(\.isEnabled)
            .sorted { ($0.fullName.localizedLowercase, $0.id) < ($1.fullName.localizedLowercase, $1.id) }
    }

    private var sortedChannels: [Channel] {
        session.channels.values
            .filter { !$0.isDirectMessage }
            .sorted { session.title(of: $0).localizedStandardCompare(session.title(of: $1)) == .orderedAscending }
    }

    private var selection: Binding<String?> {
        Binding { session.openedRow } set: { id in
            if let result = session.searchLoader.items.first(where: { $0.id == id }) {
                session.open(result, focus: isClick)
            }
        }
    }

    private func isComposing() -> Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    private func moveToResults() -> KeyPress.Result {
        if isComposing() { return .ignored }
        guard !session.searchLoader.items.isEmpty else { return .ignored }
        isFieldFocused = false
        isListFocused = true
        if session.openedRow == nil || !session.searchLoader.items.contains(where: { $0.id == session.openedRow }) {
            session.openedRow = session.searchLoader.items.first?.id
        }
        return .handled
    }

    private func openSelectedFromKeyboard() -> KeyPress.Result {
        if isComposing() { return .ignored }
        guard let result = session.searchLoader.items.first(where: { $0.id == session.openedRow })
            ?? session.searchLoader.items.first
        else { return .ignored }
        session.open(result, focus: false)
        return .handled
    }

    private func handleEscape() -> KeyPress.Result {
        if isComposing() { return .ignored }
        if !session.searchText.isEmpty {
            session.searchText = ""
            session.runSearchNow()
            isFieldFocused = true
        } else {
            session.leaveSearch()
        }
        return .handled
    }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = layout(for: proposal.width ?? .greatestFiniteMagnitude, subviews: subviews)
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = layout(for: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                item.subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [(subview: LayoutSubview, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func layout(for maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let added = current.items.isEmpty ? size.width : spacing + size.width
            if !current.items.isEmpty, current.width + added > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.items.append((subview, size))
            current.width += current.items.count == 1 ? size.width : spacing + size.width
            current.height = max(current.height, size.height)
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

private struct FilterToken: View {
    let label: String
    let remove: () -> Void

    var body: some View {
        Button(action: remove) {
            HStack(spacing: 4) {
                Text(verbatim: label).lineLimit(1)
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(Color(nsColor: .textColor))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Theme.fill, in: .capsule)
            .overlay { Capsule().strokeBorder(Theme.border) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove filter \(label)")
    }
}

private struct SearchMoreRow: View {
    let loader: SearchLoader

    var body: some View {
        if loader.items.isEmpty {
            // `status` handles empty/loading/error states.
        } else if let error = loader.error {
            VStack(spacing: 4) {
                Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
                Button("Try Again", action: loader.retry).controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .listRowSeparator(.hidden)
        } else if loader.hasMore {
            ProgressView().controlSize(.small)
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
                .id(loader.items.count)
                .onAppear { loader.loadMore() }
        }
    }
}

struct SearchResultRow: View {
    let session: Session
    let result: SearchResult
    var isSelected = false

    private var place: Place { session.searchPlace(result) }

    private var placeText: Text {
        if place.isThread {
            switch place.kind {
            case nil, .public:
                return Text(verbatim: place.name.isEmpty ? "Thread" : "Thread in #\(place.name)")
            case let kind?:
                return Text("Thread in \(Image(systemName: ChannelIcon.symbol(kind)))\u{2009}\(place.name)")
            }
        }
        return place.text
    }

    private var spokenPlace: String {
        if place.isThread {
            return place.name.isEmpty ? "Thread" : "Thread in \(place.name)"
        }
        return place.spoken
    }

    private var snippetText: Text {
        let segments = SearchSnippet.parse(result.snippet, highlighted: result.isHighlighted)
        guard !segments.isEmpty else { return Text(verbatim: result.kind == .files ? (result.fileName ?? "File") : "") }
        var attributed = AttributedString()
        for segment in segments {
            // Normalize newlines inside snippet lines so the two-line preview stays compact.
            let text = segment.text.split(whereSeparator: \.isNewline).joined(separator: " ")
            guard !text.isEmpty else { continue }
            var part = AttributedString(text)
            if segment.isMarked {
                part.inlinePresentationIntent = .stronglyEmphasized
                part.foregroundColor = Theme.mentionInk
                part.backgroundColor = Theme.mentionFill
            }
            attributed += part
        }
        return Text(attributed)
    }

    private var spokenSnippet: String {
        switch result.kind {
        case .messages: SearchSnippet.plain(result.snippet, highlighted: result.isHighlighted)
        case .files: result.fileName ?? "File"
        case .links: result.linkTitle ?? result.linkURL ?? ""
        }
    }

    var body: some View {
        let sender = session.name(of: result.authorID)
        let time = session.shortTime(result.createdAt)
        HStack(alignment: .top, spacing: 10) {
            AvatarView(
                user: session.users[result.authorID],
                name: sender,
                size: 30,
                ring: isSelected ? Theme.selected : Theme.canvas,
                load: session.client.data(at:)
            )
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: sender).fontWeight(.medium).lineLimit(1).help(sender)
                    Spacer(minLength: 0)
                    Text(verbatim: time).font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                }
                placeText
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                detail
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(sender), \(spokenPlace), \(time). \(spokenSnippet)")
    }

    @ViewBuilder private var detail: some View {
        switch result.kind {
        case .messages:
            snippetText
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        case .files:
            HStack(spacing: 6) {
                Image(systemName: result.messageType == .image ? "photo" : "doc")
                    .foregroundStyle(.secondary)
                Text(verbatim: result.fileName ?? "File")
                    .font(.callout)
                    .lineLimit(1)
                if let fileType = result.fileType, !fileType.isEmpty {
                    Text(verbatim: fileType)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            if let size = result.fileSize, size > 0 {
                Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .links:
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: result.linkTitle?.isEmpty == false ? result.linkTitle! : (result.linkURL ?? ""))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                if let url = result.linkURL {
                    Text(verbatim: result.linkSiteName?.isEmpty == false ? result.linkSiteName! : url)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}
