import RavenKit
import SwiftUI

/// Column 1, and beside it the list of the selected area, the conversation in a card, and a thread in another.
struct MainView: View {
    let session: Session
    @ViewState private var columns = NavigationSplitViewVisibility.all
    /// Column 1 was folded away here to make room, so it comes back here too.
    @ViewState private var isAutoHidden = false
    @ViewState private var width: CGFloat = 1180
    /// The width right of column 1.
    @ViewState private var paneWidth: CGFloat = 1020
    /// As dragged. 0 until then, so the ideal width still counts.
    @AppStorage("listWidth") private var listWidth = 0.0
    @AppStorage("threadWidth") private var threadWidth = 0.0

    /// Below this the four columns do not fit side by side at their ideal widths.
    private static let widthForAll: CGFloat = 1150

    private var isThreadBeside: Bool { session.thread != nil && session.selectedID != nil }
    private var isTight: Bool { isThreadBeside && width < Self.widthForAll }
    private var hasColumnOne: Bool { columns != .detailOnly }

    var body: some View {
        @Bindable var session = session
        NavigationSplitView(columnVisibility: $columns) {
            AreaList(session: session)
                .navigationSplitViewColumnWidth(min: 140, ideal: 160, max: 200)
        } detail: {
            panes
        }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .containerBackground(Theme.canvas, for: .window)
        .background(Theme.canvas)
        .background(TypeAnywhere(session: session))
        .sheet(isPresented: $session.isSwitcherShown) { QuickSwitcher(session: session) }
        // The split view is wider than the window when its columns do not fit, so measure a frame that is not.
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: isTight, initial: true) { fit() }
        // Whoever shows column 1 decides about the columns from then on.
        .onChange(of: columns) { if columns != .detailOnly { isAutoHidden = false } }
    }

    private func fit() {
        if isTight, hasColumnOne {
            isAutoHidden = true
            columns = .detailOnly
        } else if !isTight, isAutoHidden {
            isAutoHidden = false
            columns = .all
        }
    }

    /// Not columns of the split view, and no `.inspector`: SwiftUI draws a line beside those and has no switch for it.
    private var panes: some View {
        let widths = PaneWidths(list: listWidth, thread: threadWidth, available: paneWidth, hasThread: isThreadBeside)
        return HStack(spacing: 0) {
            ListColumn(session: session, isUnderTitleBar: hasColumnOne)
                .frame(width: widths.list)
            handle(PaneHandle(name: "Width of the list", width: widths.list, range: widths.listRange) { listWidth = $0 })
            ConversationCard(session: session)
                .card()
                .padding(.vertical, Theme.gap)
                .ignoresSafeArea(.container, edges: .top)
            if let thread = session.thread, isThreadBeside {
                handle(PaneHandle(name: "Width of the thread", width: widths.thread, range: widths.threadRange, isOnRight: true) {
                    threadWidth = $0
                })
                ThreadPane(session: session, thread: thread, isPage: false)
                    .card()
                    .frame(width: widths.thread)
                    .padding(.vertical, Theme.gap)
                    .ignoresSafeArea(.container, edges: .top)
            }
        }
        .padding(.trailing, Theme.gap)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paneWidth = $0 }
        .background(Theme.canvas)
    }

    /// As wide as the gap, but a little more to take hold of, over the edges of its neighbors.
    private func handle(_ handle: PaneHandle) -> some View {
        handle
            .frame(width: Theme.gap + 4)
            .padding(.horizontal, -2)
            .ignoresSafeArea(.container, edges: .top)
            .zIndex(1)
    }
}

/// What the panes beside the conversation get, and how far each can be dragged. The conversation gets the rest.
struct PaneWidths {
    static let listLimits: ClosedRange<CGFloat> = 220...340
    static let threadLimits: ClosedRange<CGFloat> = 280...480
    static let conversationMinimum: CGFloat = 320

    let list, thread: CGFloat
    let listRange, threadRange: ClosedRange<CGFloat>

    /// `list` and `thread` are the dragged widths, 0 for none.
    init(list: Double, thread: Double, available: CGFloat, hasThread: Bool) {
        let room = available - Theme.gap * (hasThread ? 3 : 2) - Self.conversationMinimum
        func fitted(_ dragged: Double, ideal: CGFloat, _ limits: ClosedRange<CGFloat>, room: CGFloat)
            -> (CGFloat, ClosedRange<CGFloat>)
        {
            let range = limits.lowerBound...max(limits.lowerBound, min(limits.upperBound, room))
            return (min(max(dragged > 0 ? dragged : ideal, range.lowerBound), range.upperBound), range)
        }
        // The list gives way before the thread does.
        (self.thread, threadRange) = fitted(thread, ideal: 318, Self.threadLimits, room: room - Self.listLimits.lowerBound)
        (self.list, listRange) = fitted(list, ideal: 252, Self.listLimits, room: room - (hasThread ? self.thread : 0))
    }
}

/// One quiet line above the messages, only while something is wrong.
struct StatusBar: View {
    let session: Session

    var body: some View {
        if let rejection = session.rejection {
            off(rejection)
        } else if let notice = session.notice {
            bar {
                Label(notice, systemImage: "exclamationmark.triangle.fill").lineLimit(2)
                if let url = session.noticeURL {
                    Button("Open in Browser") { session.openInBrowser(url: url) }.controlSize(.small)
                }
            }
        } else if let address = session.missingServer {
            off("no live server at \(address)")
        } else if session.isOffline {
            bar {
                ProgressView().controlSize(.mini)
                Text("Reconnecting…")
            }
        }
    }

    private func off(_ reason: String) -> some View {
        bar {
            Label("Live updates are off: \(reason)", systemImage: "bolt.slash.fill").lineLimit(2)
            Button("Try Again", action: session.retryConnection).controlSize(.small)
        }
    }

    private func bar(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8, content: content)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .padding(.horizontal, 16)
            .background(.bar, ignoresSafeAreaEdges: [])
            .overlay(alignment: .bottom) { Divider() }
    }
}
