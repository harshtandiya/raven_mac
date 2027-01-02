import RavenKit
import SwiftUI

/// Column 1, and beside it the list of the selected area, the conversation in a card, and a thread in another.
struct MainView: View {
    /// The rail, the list, the conversation and a thread, each at its narrowest, with the gaps between.
    static let minimumWidth: CGFloat = 922

    let session: Session
    /// The width right of column 1.
    @ViewState private var paneWidth: CGFloat = 1020
    /// As dragged. 0 until then, so the ideal width still counts.
    @AppStorage("listWidth") private var listWidth = 0.0
    @AppStorage("threadWidth") private var threadWidth = 0.0

    private var isThreadBeside: Bool { session.thread != nil && session.selectedID != nil }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            AreaList(session: session)
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(AreaList.width)
        } detail: {
            panes.toolbar {
                ToolbarItem(placement: .principal) { SearchField(session: session).id(ObjectIdentifier(session)) }
            }
        }
        .toolbar(removing: .title)
        .toolbarBackground(stripBackground, for: .windowToolbar)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .modifier(RoomForTitleBar())
        // No background of its own behind the split view: the sidebar shows the system's material.
        .containerBackground(Theme.canvas, for: .window)
        .background(TypeAnywhere(session: session))
        .confirmationDialog(
            "Leave “\(session.channelToLeave.map(session.title) ?? "")”?",
            isPresented: Binding { session.channelToLeave != nil } set: { if !$0 { session.channelToLeave = nil } },
            presenting: session.channelToLeave
        ) { channel in
            Button("Leave Channel", role: .destructive) { session.leave(channel.id) }
        } message: { channel in
            Text(Session.leaveWarning(channel))
        }
        .sheet(item: Binding { session.forwardForm } set: { session.forwardForm = $0 }) { form in
            ForwardSheet(session: session, form: form)
        }
        .sheet(item: Binding { session.laterState.timeForm } set: { session.laterState.timeForm = $0 }) { form in
            TimeSheet(session: session, form: form)
        }
        .confirmationDialog(
            "Delete this scheduled message?",
            isPresented: Binding { session.laterState.scheduledToDelete != nil } set: {
                if !$0 { session.laterState.scheduledToDelete = nil }
            },
            presenting: session.laterState.scheduledToDelete
        ) { item in
            Button("Delete", role: .destructive) { session.deleteScheduled(item) }
        } message: { item in
            Text(verbatim: item.preview)
        }
        .confirmationDialog(
            "Leave “\(session.workspaceToLeave?.name ?? "")”?",
            isPresented: Binding { session.workspaceToLeave != nil } set: { if !$0 { session.workspaceToLeave = nil } },
            presenting: session.workspaceToLeave
        ) { workspace in
            Button("Leave Workspace", role: .destructive) { session.leave(workspace) }
        } message: { workspace in
            Text(Session.leaveWarning(workspace))
        }
        .sheet(item: Binding { session.channelDetails } set: { session.channelDetails = $0 }) { form in
            ChannelDetailsSheet(session: session, form: form)
        }
    }

    /// In full screen the strip has a window of its own, which is white when it has no background. Clear over the rail, whose
    /// material shows through.
    private var stripBackground: LinearGradient {
        // The whole gradient within a tenth of a point. Two stops at one place get smeared over several points, more in a wider window.
        let width = AreaList.width + paneWidth
        return LinearGradient(
            colors: [.clear, Theme.canvas], startPoint: UnitPoint(x: (AreaList.width - 0.1) / width, y: 0),
            endPoint: UnitPoint(x: AreaList.width / width, y: 0))
    }

    /// Not columns of the split view, and no `.inspector`: SwiftUI draws a line beside those and has no switch for it.
    private var panes: some View {
        let widths = PaneWidths(list: listWidth, thread: threadWidth, available: paneWidth, hasThread: isThreadBeside)
        return HStack(spacing: 0) {
            ListColumn(session: session)
                .frame(width: widths.list)
            handle(PaneHandle(name: "Width of the list", width: widths.list, range: widths.listRange) { listWidth = $0 })
            ConversationCard(session: session)
                .card()
                .padding(.bottom, Theme.gap)
            if let thread = session.thread, isThreadBeside {
                handle(PaneHandle(name: "Width of the thread", width: widths.thread, range: widths.threadRange, isOnRight: true) {
                    threadWidth = $0
                })
                ThreadPane(session: session, thread: thread, isPage: false)
                    .card()
                    .frame(width: widths.thread)
                    .padding(.bottom, Theme.gap)
                    .modifier(ThreadEntrance(byMouse: session.isThreadOpenedByMouse))
            }
        }
        .padding(.trailing, Theme.gap)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paneWidth = $0 }
        .background(Theme.canvas)
        .background(NeverFolds())
    }

    /// As wide as the gap, but a little more to take hold of, over the edges of its neighbors.
    private func handle(_ handle: PaneHandle) -> some View {
        handle
            .frame(width: Theme.gap + 4)
            .padding(.horizontal, -2)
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
