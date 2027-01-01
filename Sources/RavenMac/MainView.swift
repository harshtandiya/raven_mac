import RavenKit
import SwiftUI

/// Areas, the list of the selected area, the conversation in a card, and a thread beside it.
struct MainView: View {
    let session: Session
    @ViewState private var columns = NavigationSplitViewVisibility.all
    /// Column 1 was folded away here to make room, so it comes back here too.
    @ViewState private var isAutoHidden = false
    @ViewState private var isSnappedShut = false
    /// The thread that has been presented anew once already.
    @ViewState private var snappedOpening = 0
    @ViewState private var width: CGFloat = 1180

    /// Below this the four columns do not fit side by side at their ideal widths.
    private static let widthForAll: CGFloat = 1150

    private var isTight: Bool { session.thread != nil && session.selectedID != nil && width < Self.widthForAll }
    private var hasColumnOne: Bool { columns != .doubleColumn && columns != .detailOnly }

    var body: some View {
        @Bindable var session = session
        NavigationSplitView(columnVisibility: $columns) {
            AreaList(session: session)
                .navigationSplitViewColumnWidth(min: 140, ideal: 160, max: 200)
        } content: {
            ListColumn(session: session, isUnderTitleBar: hasColumnOne)
                .navigationSplitViewColumnWidth(min: 220, ideal: 252, max: 340)
        } detail: {
            detail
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
        // Whoever shows column 1, or folds more away, decides about the columns from then on.
        .onChange(of: columns) { if columns != .doubleColumn { isAutoHidden = false } }
    }

    private func fit() {
        if isTight, hasColumnOne {
            isAutoHidden = true
            columns = .doubleColumn
        } else if !isTight, isAutoHidden {
            isAutoHidden = false
            columns = .all
        }
    }

    private var detail: some View {
        ConversationCard(session: session)
            .card()
            .padding(Theme.gap)
            .background(Theme.canvas)
            // With the whole detail alone, the window buttons sit over its left edge.
            .ignoresSafeArea(.container, edges: columns == .detailOnly ? [] : .top)
            .inspector(isPresented: isThreadShown) {
                threadPanel
                    .inspectorColumnWidth(min: 280, ideal: 318, max: 480)
                    .interactiveDismissDisabled()
            }
    }

    private var isThreadBeside: Bool { session.thread != nil && session.selectedID != nil }

    /// A `false` from SwiftUI while a thread is open is an earlier close that ends late and has folded the panel up
    /// again, so it is presented anew. Once: a second `false` means the system wants it shut, and asking again
    /// would go round for ever.
    private var isThreadShown: Binding<Bool> {
        Binding { isThreadBeside && !isSnappedShut } set: {
            guard !$0, isThreadBeside, !isSnappedShut else { return }
            guard snappedOpening != session.threadOpenings else { return session.closeThread() }
            snappedOpening = session.threadOpenings
            isSnappedShut = true
            Task { isSnappedShut = false }
        }
    }

    @ViewBuilder private var threadPanel: some View {
        if let thread = session.thread, isThreadBeside {
            ThreadPane(session: session, thread: thread, isPage: false)
                .card()
                .padding(Theme.gap)
                .background(Theme.canvas)
                .ignoresSafeArea(.container, edges: .top)
        }
    }
}

/// One quiet line above the messages, only while something is wrong.
struct StatusBar: View {
    let session: Session

    var body: some View {
        if let rejection = session.rejection {
            bar {
                Label("Live updates are off: \(rejection)", systemImage: "bolt.slash.fill").lineLimit(2)
                Button("Try Again", action: session.retryConnection).controlSize(.small)
            }
        } else if let notice = session.notice {
            bar {
                Label(notice, systemImage: "exclamationmark.triangle.fill").lineLimit(2)
                if let url = session.noticeURL {
                    Button("Open in Browser") { session.openInBrowser(url: url) }.controlSize(.small)
                }
            }
        } else if session.isOffline {
            bar {
                ProgressView().controlSize(.mini)
                Text("Reconnecting…")
            }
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
