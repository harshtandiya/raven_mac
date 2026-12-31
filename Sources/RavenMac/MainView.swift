import RavenKit
import SwiftUI

struct MainView: View {
    let session: Session

    var body: some View {
        NavigationSplitView {
            SidebarView(session: session).navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
        } detail: {
            detail
                .safeAreaInset(edge: .top, spacing: 0) { StatusBar(session: session) }
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
                .toolbar { toolbar }
        }
        .overlay(alignment: .top) {
            if session.isSwitcherShown {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.08).contentShape(.rect).onTapGesture { session.isSwitcherShown = false }
                    QuickSwitcher(session: session).padding(.top, 70)
                }
                .ignoresSafeArea()
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let id = session.openID {
            VStack(spacing: 0) {
                transcript(id).frame(maxWidth: .infinity, maxHeight: .infinity)
                ComposerView(session: session, channelID: id)
            }
        } else {
            ContentUnavailableView("No Channel Selected", systemImage: "bubble.left.and.bubble.right", description: Text("Pick a channel, or press ⌘K to find one."))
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
                isLoadingOlder: window?.isLoadingOlder ?? false, firstUnreadID: session.firstUnreadID,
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
        if session.thread != nil { return "Thread" }
        guard let channel = session.selectedChannel else { return "Raven" }
        return (channel.isDirectMessage ? "" : "#") + session.title(of: channel)
    }

    private var subtitle: String {
        if let thread = session.thread {
            return thread.root.map { "\(session.name(of: $0.authorID)): \($0.plainText)" } ?? ""
        }
        return session.selectedChannel?.about ?? ""
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if session.thread != nil {
            ToolbarItem(placement: .navigation) {
                Button("Back", systemImage: "chevron.backward", action: session.closeThread).help("Back to channel (⌘[)")
            }
        }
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
                Image(systemName: "bolt.slash.fill")
                Text("Live updates are off: \(rejection)").lineLimit(2)
                Button("Try Again", action: session.retryConnection).controlSize(.small)
            }
        } else if let notice = session.notice {
            bar {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(notice).lineLimit(2)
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
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
    }
}
