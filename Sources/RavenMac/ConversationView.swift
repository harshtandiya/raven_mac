import RavenKit
import SwiftUI

/// The content of column 3's card: a channel or DM, a thread on its own, or nothing.
struct ConversationCard: View {
    let session: Session

    var body: some View {
        if let id = session.selectedID {
            VStack(spacing: 0) {
                if let channel = session.channels[id] {
                    ChannelHeader(session: session, channel: channel)
                    Divider()
                }
                StatusBar(session: session)
                ConversationBody(session: session, id: id)
            }
        } else if let thread = session.thread {
            ThreadPane(session: session, thread: thread, isPage: true)
        } else {
            VStack(spacing: 0) {
                StatusBar(session: session)
                ContentUnavailableView(
                    "Nothing Selected", systemImage: "bubble.left.and.bubble.right",
                    description: Text("Pick a conversation in the list, or press ⌘K to find one.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// The height of the header of a card, and of column 2's title beside it.
private let headerHeight: CGFloat = 46

struct ChannelHeader: View {
    let session: Session
    let channel: Channel

    var body: some View {
        HStack(spacing: 8) {
            ChannelIcon(session: session, channel: channel, size: channel.isDirectMessage ? 24 : 18)
            Menu {
                ChannelActions(session: session, channel: channel)
            } label: {
                Text(session.title(of: channel)).font(.headline).lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            if channel.isDirectMessage, session.isOnline(channel.peerID) {
                Text("Online").font(.caption).foregroundStyle(.secondary)
            } else if let about = channel.about, !about.isEmpty {
                Text(about).font(.callout).foregroundStyle(.secondary).lineLimit(1).help(about)
            }
            Spacer(minLength: 0)
            if let members = session.memberIDs[channel.id], !members.isEmpty {
                AvatarStack(users: members.map(session.face), size: 24, load: session.client.data(at:))
                    .help(members.count == 1 ? "1 member" : "\(members.count) members")
                    .accessibilityElement()
                    .accessibilityLabel(members.count == 1 ? "1 member" : "\(members.count) members")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: headerHeight)
    }
}

/// Messages and the composer under them.
struct ConversationBody: View {
    let session: Session
    let id: String

    var body: some View {
        VStack(spacing: 0) {
            transcript.frame(maxWidth: .infinity, maxHeight: .infinity)
            ComposerView(session: session, channelID: id)
        }
    }

    private var isThread: Bool { session.thread?.id == id }

    @ViewBuilder private var transcript: some View {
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
            ContentUnavailableView(
                isThread ? "No Replies Yet" : "No Messages Yet", systemImage: "bubble",
                description: Text("Write the first one."))
        } else {
            TranscriptView(
                channelID: id, items: items, users: session.users, channelNames: session.channelNames,
                currentUserID: session.me.id, timeZone: session.site.timeZone, hasOlder: window?.hasOlder ?? false,
                isLoadingOlder: window?.isLoadingOlder ?? false, firstUnreadID: session.firstUnreadIDs[id],
                threads: session.threadSummaries, onlineIDs: session.onlineIDs,
                canCreateThread: session.canCreateThread(in: id), openThreadID: session.thread?.id, reveal: session.reveal,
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
                    loadData: session.client.data(at:),
                    createThread: session.createThread(on:),
                    threadAppeared: session.threadAppeared
                )
            )
        }
    }
}

/// A thread, beside its channel or on its own. The first message stays on top.
struct ThreadPane: View {
    let session: Session
    let thread: Session.OpenThread
    let isPage: Bool

    private var parent: Channel? { session.parentID(ofThread: thread.id).flatMap { session.channels[$0] } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if isPage { StatusBar(session: session) }
            if let root = session.rootMessage(of: thread) {
                ThreadRoot(session: session, message: root).id(root.id)
                Divider()
            }
            if let count { replies(count) }
            ConversationBody(session: session, id: thread.id)
        }
    }

    private var count: Int? {
        let loaded = session.windows[thread.id]?.isLoaded == true ? session.items(in: thread.id).count : nil
        return session.threadSummaries[thread.id]?.replyCount ?? loaded
    }

    private func replies(_ count: Int) -> some View {
        Text(count == 1 ? "1 reply" : "\(count) replies")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .opacity(count == 0 ? 0 : 1)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Thread").font(.headline).accessibilityAddTraits(.isHeader)
            if isPage, let parent {
                Text("in " + (parent.isDirectMessage ? "" : "#") + session.title(of: parent))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Menu("Thread Options", systemImage: "ellipsis") {
                if !session.mustJoin(thread.id) { Button("Leave Thread") { session.leave(thread.id) } }
                Button("Open in Browser", action: session.openThreadInBrowser)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .labelStyle(.iconOnly)
            .fixedSize()
            .help("Thread options")
            if !isPage {
                Button("Close Thread", systemImage: "xmark", action: session.closeThread)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Close thread (⌘[)")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: headerHeight)
    }
}

/// The message a thread hangs on, clipped to a few lines until clicked.
struct ThreadRoot: View {
    let session: Session
    let message: Message
    @ViewState private var isExpanded = false

    var body: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(alignment: .top, spacing: 12) {
                AvatarView(
                    user: session.users[message.authorID], name: session.name(of: message.authorID), size: 32,
                    isOnline: session.isOnline(message.authorID), load: session.client.data(at:))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(session.name(of: message.authorID)).fontWeight(.semibold).lineLimit(1)
                        Text(session.shortTime(message.createdAt)).font(.caption).foregroundStyle(.secondary)
                    }
                    if message.filePath != nil {
                        Label(message.plainText.isEmpty ? "Attachment" : message.plainText, systemImage: "paperclip")
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    } else {
                        text
                    }
                }
                Spacer(minLength: 0)
            }
            // The size of the messages below.
            .font(.system(size: 14))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            "First message, from \(session.name(of: message.authorID))\(session.isOnline(message.authorID) ? ", online" : ""): \(message.plainText)")
        .accessibilityHint(isExpanded ? "Shows less" : "Shows all of it")
    }

    @ViewBuilder private var text: some View {
        if isExpanded {
            // Its own height, or a scroll area of at most this much.
            ViewThatFits(in: .vertical) {
                Text(message.plainText).fixedSize(horizontal: false, vertical: true)
                ScrollView { Text(message.plainText).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .frame(maxHeight: 240)
        } else {
            Text(message.plainText).lineLimit(3)
        }
    }
}
