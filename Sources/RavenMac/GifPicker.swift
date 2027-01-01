import AppKit
import Observation
import RavenKit
import SwiftUI

/// One open picker: trending until something is typed, then the search, page by page.
@Observable
final class GifSearch {
    enum Status: Equatable { case idle, loading, failed(isRateLimited: Bool) }
    enum Direction { case up, down, left, right }

    static let tileWidth: CGFloat = 147
    static let spacing: CGFloat = 6
    static let trendingLife = Duration.seconds(5 * 60)

    /// In KLIPY's order.
    private(set) var items: [KlipyGif] = []
    private(set) var status = Status.idle
    /// What `items` belong to.
    private(set) var query = ""
    private(set) var highlighted = 0
    /// What the field says. The search waits for a pause in the typing.
    var text = "" {
        didSet {
            guard text != oldValue else { return }
            isNavigating = false
            pause?.cancel()
            pause = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { self?.searchNow() }
            }
        }
    }
    @ObservationIgnored private var page = 0
    @ObservationIgnored private var hasNext = true
    /// ↑ or ↓ was used since the last typing, so ← and → are the grid's and not the caret's.
    @ObservationIgnored private var isNavigating = false
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored let klipy: KlipyClient
    @ObservationIgnored private let state: GifState

    init(klipy: KlipyClient, state: GifState) {
        (self.klipy, self.state) = (klipy, state)
    }

    private var typed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    func open() {
        if items.isEmpty, status == .idle { show(typed) }
    }

    /// Closed: nothing more is asked for or taken.
    func cancel() {
        pause?.cancel()
        request?.cancel()
    }

    func searchNow() {
        pause?.cancel()
        if typed != query { show(typed) }
    }

    private func show(_ query: String) {
        request?.cancel()
        self.query = query
        highlighted = 0
        if query.isEmpty, let recent = state.trending, recent.at.duration(to: .now) < Self.trendingLife {
            (items, page, hasNext, status) = (recent.page.items, 1, recent.page.hasNext, .idle)
        } else {
            (items, page, hasNext) = ([], 0, true)
            load()
        }
    }

    /// Not after a failure: scrolling would keep hitting a failing or rate-limited key. Try Again is explicit.
    func loadMore() {
        if hasNext, status == .idle { load() }
    }

    func retry() {
        if case .failed = status { load() }
    }

    private func load() {
        status = .loading
        let (query, next, klipy) = (query, page + 1, klipy)
        request = Task { [weak self] in
            do {
                let result = try await klipy.gifs(query, page: next)
                // Cancelled means a newer query, or closed: an old answer never lands in a new list.
                guard !Task.isCancelled, let self else { return }
                // An empty answer would say "No GIFs found" in every picker until it ran out.
                if query.isEmpty, next == 1, !result.items.isEmpty { state.trending = (result, .now) }
                items += result.items
                (page, hasNext, status) = (next, result.hasNext, .idle)
            } catch {
                guard !Task.isCancelled else { return }
                self?.status = .failed(isRateLimited: (error as? KlipyError)?.isRateLimited == true)
            }
        }
    }

    /// The tile for Return. Nil while the list is not yet that of the field, which is then searched at once.
    func pick() -> KlipyGif? {
        guard typed == query else {
            searchNow()
            return nil
        }
        return items.indices.contains(highlighted) ? items[highlighted] : nil
    }

    // MARK: Layout

    /// The tile's shape from KLIPY's size, within bounds: its numbers are not to be trusted.
    static func height(of gif: KlipyGif) -> CGFloat {
        let (width, height) = (gif.preview.width, gif.preview.height)
        guard width > 0, height > 0 else { return tileWidth }
        return (tileWidth * min(max(height / width, 0.4), 2)).rounded()
    }

    /// Two columns, each tile to the shorter one, so a new page moves none that is there.
    static func columns(_ heights: [CGFloat]) -> [[Int]] {
        var columns: [[Int]] = [[], []]
        var used: [CGFloat] = [0, 0]
        for (index, height) in heights.enumerated() {
            let column = used[1] < used[0] ? 1 : 0
            columns[column].append(index)
            used[column] += height + spacing
        }
        return columns
    }

    var columns: [[Int]] { Self.columns(items.map(Self.height)) }

    /// False when the arrow belongs to the caret.
    func move(_ direction: Direction) -> Bool {
        switch direction {
        case .up, .down: isNavigating = true
        case .left, .right: guard isNavigating || text.isEmpty else { return false }
        }
        let columns = columns
        guard let column = columns.firstIndex(where: { $0.contains(highlighted) }),
              let row = columns[column].firstIndex(of: highlighted)
        else { return true }
        switch direction {
        case .up:
            if row > 0 { highlighted = columns[column][row - 1] }
        case .down:
            if row + 1 < columns[column].count { highlighted = columns[column][row + 1] } else { loadMore() }
        case .left, .right:
            let other = direction == .left ? 0 : 1
            guard other != column else { break }
            let here = middle(row, of: columns[column])
            if let nearest = columns[other].indices.min(by: {
                abs(middle($0, of: columns[other]) - here) < abs(middle($1, of: columns[other]) - here)
            }) { highlighted = columns[other][nearest] }
        }
        return true
    }

    private func middle(_ row: Int, of column: [Int]) -> CGFloat {
        column.prefix(row).reduce(0) { $0 + Self.height(of: items[$1]) + Self.spacing } + Self.height(of: items[column[row]]) / 2
    }

    static func label(_ gif: KlipyGif) -> String { gif.title.isEmpty ? "GIF" : gif.title }
}

/// Search field and two columns of KLIPY GIFs, in a popover from the composer.
struct GifPicker: View {
    let onPick: (KlipyGif, String) -> Void
    /// Esc.
    let onClose: () -> Void
    @ViewState private var search: GifSearch

    init(search: GifSearch, onPick: @escaping (KlipyGif, String) -> Void, onClose: @escaping () -> Void) {
        _search = ViewState(initialValue: search)
        self.onPick = onPick
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 8) {
            GifSearchField(text: Binding { search.text } set: { search.text = $0 }, onCommand: handle)
            if !search.items.isEmpty {
                grid
                // A later page that failed keeps the grid, and says why it stopped.
                if case .failed(let isRateLimited) = search.status {
                    Text(Self.failure(isRateLimited))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Try Again") { search.retry() }
                }
            } else {
                Group {
                    switch search.status {
                    case .loading:
                        ProgressView().accessibilityLabel("Loading GIFs")
                    case .failed(let isRateLimited):
                        ContentUnavailableView {
                            Label("GIFs didn't load", systemImage: isRateLimited ? "hourglass" : "wifi.slash")
                        } description: {
                            Text(Self.failure(isRateLimited))
                        } actions: {
                            Button("Try Again") { search.retry() }
                        }
                    case .idle:
                        ContentUnavailableView(
                            search.query.isEmpty ? "No GIFs found" : "No GIFs for “\(search.query)”", systemImage: "magnifyingglass")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(10)
        .frame(width: 2 * GifSearch.tileWidth + GifSearch.spacing + 20, height: 420)
        .onAppear { search.open() }
        .onDisappear { search.cancel() }
    }

    static func failure(_ isRateLimited: Bool) -> String {
        isRateLimited
            ? "Too many GIF searches. Try again in a few minutes."
            : "Unable to load GIFs. Check your connection and try again."
    }

    private var grid: some View {
        let columns = search.columns
        return ScrollViewReader { scroll in
            ScrollView {
                HStack(alignment: .top, spacing: GifSearch.spacing) {
                    ForEach(columns.indices, id: \.self) { column in
                        LazyVStack(spacing: GifSearch.spacing) {
                            ForEach(columns[column], id: \.self) { tile($0) }
                        }
                        .frame(width: GifSearch.tileWidth)
                    }
                }
            }
            .onChange(of: search.highlighted) { _, index in scroll.scrollTo(index) }
        }
        // A new search starts at the top.
        .id(search.query)
    }

    @ViewBuilder private func tile(_ index: Int) -> some View {
        // The columns can be a turn older than the items.
        if search.items.indices.contains(index) {
            let gif = search.items[index]
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            Button { onPick(gif, search.query) } label: {
                AnimatedImage(path: gif.preview.url, label: GifSearch.label(gif), maxPixels: 400, load: search.klipy.media)
                    .frame(width: GifSearch.tileWidth, height: GifSearch.height(of: gif))
                    .clipShape(shape)
                    // A failed or still picture has a button of its own, which would take the click.
                    .allowsHitTesting(false)
                    .contentShape(shape)
            }
            .buttonStyle(PressStyle())
            .overlay {
                if index == search.highlighted { shape.strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false) }
            }
            .accessibilityLabel(GifSearch.label(gif))
            .accessibilityAddTraits(index == search.highlighted ? .isSelected : [])
            .id(index)
            .onAppear { if index >= search.items.count - 4 { search.loadMore() } }
        }
    }

    /// The keys of the search field. True when taken.
    private func handle(_ command: Selector) -> Bool {
        let direction: GifSearch.Direction? = switch command {
        case #selector(NSResponder.moveUp(_:)): .up
        case #selector(NSResponder.moveDown(_:)): .down
        case #selector(NSResponder.moveLeft(_:)): .left
        case #selector(NSResponder.moveRight(_:)): .right
        default: nil
        }
        if let direction {
            let before = search.highlighted
            guard search.move(direction) else { return false }
            if search.highlighted != before {
                AccessibilityNotification.Announcement(GifSearch.label(search.items[search.highlighted])).post()
            }
            return true
        }
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            if let gif = search.pick() { onPick(gif, search.query) }
        case #selector(NSResponder.cancelOperation(_:)):
            onClose()
        default:
            return false
        }
        return true
    }
}

/// The system's search field. It takes the keyboard when it comes on screen, and hands its commands on first.
private struct GifSearchField: NSViewRepresentable {
    @Binding var text: String
    let onCommand: (Selector) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = Field()
        field.placeholderString = "Search KLIPY"
        field.setAccessibilityLabel("Search KLIPY")
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    final class Field: NSSearchField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Later: the popover's window is not ready for it yet.
            if window != nil { Task { window?.makeFirstResponder(self) } }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: GifSearchField

        init(_ parent: GifSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            // While an input method composes text, every key belongs to it.
            !textView.hasMarkedText() && parent.onCommand(selector)
        }
    }
}

/// The picked GIF, in the composer until it is sent or removed.
struct StagedGifPreview: View {
    let gif: KlipyGif
    let klipy: KlipyClient
    let onRemove: () -> Void

    var body: some View {
        let height: CGFloat = 80
        let ratio = gif.preview.width > 0 && gif.preview.height > 0 ? gif.preview.width / gif.preview.height : 1
        AnimatedImage(path: gif.preview.url, label: GifSearch.label(gif), maxPixels: 400, load: klipy.media)
            .frame(width: min(max(height * ratio, 48), 200), height: height)
            .clipShape(.rect(cornerRadius: 6, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Button("Remove GIF", systemImage: "xmark.circle.fill", action: onRemove)
                    .labelStyle(.iconOnly)
                    .buttonStyle(PressStyle())
                    .font(.system(size: 16))
                    // Shows on any picture.
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.65))
                    .frame(width: 24, height: 24)
                    .contentShape(.rect)
                    .help("Remove GIF")
            }
    }
}
