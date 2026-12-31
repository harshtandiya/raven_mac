import RavenKit
import SwiftUI

struct MainView: View {
    let session: Session
    @ViewState private var isSnappedShut = false

    var body: some View {
        @Bindable var session = session
        NavigationSplitView {
            SidebarView(session: session).navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) { StatusBar(session: session) }
                .navigationTitle(title)
                .navigationSubtitle(session.selectedChannel?.about ?? "")
                .toolbar { toolbar }
                .inspector(isPresented: isThreadShown) {
                    threadPanel
                        .inspectorColumnWidth(min: 260, ideal: 300, max: 480)
                        .interactiveDismissDisabled()
                }
        }
        .background(TypeAnywhere(session: session))
        .sheet(isPresented: $session.isSwitcherShown) { QuickSwitcher(session: session) }
    }

    @ViewBuilder private var detail: some View {
        if let id = session.selectedID {
            conversation(id)
        } else {
            ContentUnavailableView("No Channel Selected", systemImage: "bubble.left.and.bubble.right", description: Text("Pick a channel, or press ⌘K to find one."))
        }
    }

    /// The panel closes only through `closeThread`. A `false` from SwiftUI while a thread is open is an earlier
    /// close that ends late and has folded the panel up again, so it is presented anew.
    private var isThreadShown: Binding<Bool> {
        Binding { session.thread != nil && !isSnappedShut } set: {
            guard !$0, session.thread != nil, !isSnappedShut else { return }
            isSnappedShut = true
            Task { isSnappedShut = false }
        }
    }

    @ViewBuilder private var threadPanel: some View {
        if let thread = session.thread {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text("Thread").font(.headline)
                    if let id = thread.parentID, let name = session.channelNames[id] {
                        Text((session.channels[id]?.isDirectMessage == true ? "" : "#") + name)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button("Close Thread", systemImage: "xmark", action: session.closeThread)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Close thread (⌘[)")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider()
                conversation(thread.id)
            }
        }
    }

    private func conversation(_ id: String) -> some View {
        VStack(spacing: 0) {
            transcript(id).frame(maxWidth: .infinity, maxHeight: .infinity)
            ComposerView(session: session, channelID: id)
        }
    }

    @ViewBuilder private func transcript(_ id: String) -> some View {
        let window = session.windows[id]
        let items = session.items(in: id)
        if let error = window?.error {
            ContentUnavailableView {
                Label("Can't Load Messages", systemImage: "exclamationmark.bubble")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { session.load(id) }
            }
        } else if window?.isLoaded != true {
            ProgressView().controlSize(.small)
        } else if items.isEmpty {
            ContentUnavailableView("No Messages Yet", systemImage: "bubble", description: Text("Write the first one."))
        } else {
            TranscriptView(
                channelID: id, items: items, users: session.users, channelNames: session.channelNames,
                currentUserID: session.me.id, timeZone: session.site.timeZone, hasOlder: window?.hasOlder ?? false,
                isLoadingOlder: window?.isLoadingOlder ?? false, firstUnreadID: session.firstUnreadIDs[id],
                actions: TranscriptActions(
                    loadOlder: { session.loadOlder(in: id) },
                    didSee: session.didSee,
                    retry: session.retry,
                    discard: session.discard,
                    reply: { session.reply(to: $0) },
                    react: { session.react(to: $0, with: $1) },
                    openThread: session.openThread,
                    openChannel: session.openMentionedChannel,
                    openInBrowser: { session.openInBrowser($0) },
                    loadData: session.client.data(at:)
                )
            )
        }
    }

    private var title: String {
        guard let channel = session.selectedChannel else { return "Raven" }
        return (channel.isDirectMessage ? "" : "#") + session.title(of: channel)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button("Find Channel", systemImage: "magnifyingglass") { session.isSwitcherShown = true }
                .help("Find channel or person (⌘K)")
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Open in Browser", systemImage: "safari") { session.openInBrowser() }
                .help("Open in browser")
                .disabled(session.selectedID == nil)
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
            bar { Label(notice, systemImage: "exclamationmark.triangle.fill").lineLimit(2) }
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
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
    }
}
