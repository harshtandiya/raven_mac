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
        // In full screen the system draws the toolbar as an opaque strip, over the cards that reach up under it.
        .windowToolbarFullScreenVisibility(.onHover)
        .modifier(RoomForTitleBar())
        // No background of its own behind the split view: the sidebar shows the system's material.
        .containerBackground(Theme.canvas, for: .window)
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
            atOnce { columns = .detailOnly }
        } else if !isTight, isAutoHidden {
            isAutoHidden = false
            atOnce { columns = .all }
        }
    }

    /// An animated width would lay out the transcript on every frame.
    private func atOnce(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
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
                    .modifier(ThreadEntrance(byMouse: session.isThreadOpenedByMouse))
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

/// Motion answers the mouse. A key never sets anything moving.
enum Motion {
    static func isClick(_ event: NSEvent.EventType?) -> Bool {
        event == .leftMouseDown || event == .leftMouseUp || event == .rightMouseDown || event == .rightMouseUp
    }

    /// Where the thread card comes from. With Reduce Motion it only fades.
    static func threadStart(byMouse: Bool, reduceMotion: Bool) -> (opacity: Double, offset: CGFloat) {
        byMouse ? (0, reduceMotion ? 0 : 10) : (1, 0)
    }
}

/// The card comes in when a click opened it. The layout has changed already, and closing is instant.
private struct ThreadEntrance: ViewModifier {
    @ViewState private var isIn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(byMouse: Bool) { _isIn = ViewState(initialValue: !byMouse) }

    func body(content: Content) -> some View {
        let start = Motion.threadStart(byMouse: true, reduceMotion: reduceMotion)
        content
            .opacity(isIn ? 1 : start.opacity)
            .offset(x: isIn ? 0 : start.offset)
            .onAppear { if !isIn { withAnimation(.swift(0.2)) { isIn = true } } }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Opacity and a little from above. Only the bar moves: the messages under it are in place at once.
    private var motion: AnyTransition {
        let moved = reduceMotion ? AnyTransition.opacity : .opacity.combined(with: .offset(y: -6))
        return .asymmetric(insertion: moved.animation(.swift(0.2)), removal: moved.animation(.swift(0.15)))
    }

    var body: some View {
        // A stack of its own, so that a line that goes can still fade.
        VStack(spacing: 0) { line }
    }

    @ViewBuilder private var line: some View {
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
            .transition(motion)
    }
}
