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
                Button {
                    session.showDetails(of: channel.id, tab: .members)
                } label: {
                    AvatarStack(users: members.map(session.face), size: 24, load: session.client.data(at:))
                }
                .buttonStyle(PressStyle())
                .help(members.count == 1 ? "1 member" : "\(members.count) members")
                .accessibilityLabel(members.count == 1 ? "1 member" : "\(members.count) members")
            }
            PinnedButton(session: session, channel: channel).id(channel.id)
            Button {
                session.openSearch(in: channel.id)
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Search in \(session.title(of: channel))")
            .help("Search in this conversation (⇧⌘F)")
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
        FileDropZone(isDisabled: !session.takesFiles(in: id), onDropFiles: { session.stageFiles($0, in: id) }) {
            VStack(spacing: 0) {
                transcript.frame(maxWidth: .infinity, maxHeight: .infinity)
                ComposerView(session: session, channelID: id)
            }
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
                isLoadingOlder: window?.isLoadingOlder ?? false, hasNewer: window?.hasNewer ?? false,
                isLoadingNewer: window?.isLoadingNewer ?? false, firstUnreadID: session.firstUnreadIDs[id],
                threads: session.threadSummaries, polls: session.polls, pollNotices: session.pollNotices,
                busyPollIDs: session.busyPollIDs, canVoteOnPolls: session.canVoteOnPoll(in: id),
                onlineIDs: session.onlineIDs,
                canCreateThread: session.canCreateThread(in: id), canModifyMessages: session.canModifyMessages(in: id),
                rules: session.messageRules(in: id),
                editingMessageID: session.edits[id]?.messageID,
                openThreadID: session.thread?.id, reveal: session.reveal,
                jumpToLatestCount: session.jumpToLatestCounts[id] ?? 0,
                linkPreviews: session.linkPreviews, siteURL: session.credentials.siteURL,
                actions: TranscriptActions(
                    loadOlder: { session.loadOlder(in: id) },
                    loadNewer: { session.loadNewer(in: id) },
                    jumpToLatest: { session.jumpToLatest(in: id) },
                    didSee: session.didSee,
                    retry: session.retry,
                    discard: session.discard,
                    reply: { session.reply(to: $0) },
                    react: { session.react(to: $0, with: $1) },
                    openThread: session.openThread,
                    openChannel: session.openMentionedChannel,
                    openInBrowser: { session.openInBrowser($0) },
                    loadData: session.client.data(at:),
                    replyInThread: session.replyInThread(on:),
                    threadAppeared: session.threadAppeared,
                    edit: session.beginEdit,
                    delete: session.requestDelete,
                    openQuote: session.openQuote,
                    pollAppeared: session.pollAppeared,
                    votePoll: { message, optionIDs in session.vote(onPoll: message.id, optionIDs: optionIDs) },
                    retryPoll: { message in session.retryPoll(message.id) },
                    dismissPollNotice: { message in session.dismissPollNotice(message.id) },
                    retractVote: { message in session.retractVote(onPoll: message.id) },
                    closePoll: session.confirmClosePoll,
                    canRetractVote: session.canRetractVote(on:),
                    canClosePoll: session.canClosePoll,
                    loadPreviewImage: session.client.previewImageData(at:),
                    setLinkPreviewHidden: { session.setLinkPreviewHidden($0, on: $1) },
                    perform: { session.perform($0, on: $1) },
                    remind: { session.remind($0, $1) },
                    readers: { try await session.client.readers(of: $0.id) },
                    files: session.attachments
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
        // Not the waiting sends of a thread that is still to be made.
        if session.unmadeThreads[thread.id] != nil { return 0 }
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
            GlassEffectContainer {
                HStack(spacing: 8) {
                    Menu {
                        if session.canLeaveThread { Button("Leave Thread") { session.leave(thread.id) } }
                        Button("Open in Browser", action: session.openThreadInBrowser)
                    } label: {
                        Image(nsImage: menuEllipsis)
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Thread Options")
                    .help("Thread options")
                    if !isPage {
                        Button(action: session.closeThread) {
                            Label { Text("Close Thread") } icon: { Image(systemName: "xmark").frame(width: 14, height: 14) }
                                .labelStyle(.iconOnly)
                        }
                            .help("Close thread (⌘[)")
                    }
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: headerHeight)
    }
}

/// A menu's circle is AppKit's, as big as its image and no bigger: the symbol alone is a few points high. In a
/// square of the close symbol's size, both circles come out the same.
private let menuEllipsis: NSImage = {
    let image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { box in
        guard let symbol = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil) else { return false }
        let size = symbol.size
        symbol.draw(in: NSRect(x: (box.width - size.width) / 2, y: (box.height - size.height) / 2, width: size.width, height: size.height))
        return true
    }
    image.isTemplate = true
    return image
}()

/// The message a thread hangs on, clipped to a few lines until clicked.
struct ThreadRoot: View {
    let session: Session
    let message: Message
    @ViewState private var isExpanded = false
    /// The heights of the clipped text and of all of it.
    @ViewState private var clippedHeight: CGFloat = 0
    @ViewState private var fullHeight: CGFloat = 0

    /// Only then is there something to show. The half point is for rounding.
    static func isCut(clipped: CGFloat, full: CGFloat) -> Bool { clipped > 0 && full > clipped + 0.5 }

    private var isCut: Bool { message.kind != .poll && !message.hasPayloadCard && message.filePath == nil && Self.isCut(clipped: clippedHeight, full: fullHeight) }

    var body: some View {
        let preview: (raw: String, data: LinkPreview)? = {
            guard let raw = message.previewLink(siteURL: session.credentials.siteURL),
                  let entry = session.linkPreviews[raw], let data = entry, data.isDisplayable
            else { return nil }
            return (raw, data)
        }()
        VStack(alignment: .leading, spacing: 0) {
            // A poll's options are controls of their own: no button around them.
            if message.kind == .poll || message.hasPayloadCard {
                rowContent(bottom: preview == nil ? 10 : 6)
                    .onAppear { if message.kind == .poll { session.pollAppeared(message.id) } }
            } else {
                Button {
                    isExpanded.toggle()
                } label: {
                    rowContent(bottom: preview == nil ? 10 : 6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    "First message, from \(session.name(of: message.authorID))\(session.isOnline(message.authorID) ? ", online" : ""): \(message.plainText)")
                .accessibilityHint(isCut ? (isExpanded ? "Shows less" : "Shows all of it") : "")
            }

            if let preview {
                LinkPreviewCard(
                    messageLink: preview.raw, preview: preview.data, siteURL: session.credentials.siteURL,
                    showsImage: false, loadImage: nil)
                    .padding(.leading, 60)
                    .padding(.trailing, 16)
                    .padding(.bottom, 10)
            }
        }
    }

    private func rowContent(bottom: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(
                user: session.users[message.authorID], name: session.name(of: message.authorID), size: 32,
                isOnline: session.isOnline(message.authorID), load: session.client.data(at:))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(session.name(of: message.authorID)).fontWeight(.semibold).lineLimit(1)
                    Text(session.shortTime(message.createdAt)).font(.caption).foregroundStyle(.secondary)
                }
                if message.kind == .poll {
                    PollCard(
                        message: message,
                        state: session.polls[message.id],
                        notice: session.pollNotices[message.id],
                        isBusy: session.busyPollIDs.contains(message.id),
                        canVote: session.canVoteOnPoll(in: message.channelID),
                        users: session.users,
                        timeZone: session.site.timeZone,
                        load: session.client.data(at:),
                        onVote: { session.vote(onPoll: message.id, optionIDs: $0) },
                        onRetry: { session.retryPoll(message.id) },
                        onDismissNotice: { session.dismissPollNotice(message.id) }
                    )
                    .contextMenu {
                        if session.canRetractVote(on: message) {
                            Button("Retract Vote", systemImage: "arrow.uturn.backward") { session.retractVote(onPoll: message.id) }
                        }
                        if session.canClosePoll(message) {
                            Button("Close Poll…", systemImage: "xmark.circle") { session.confirmClosePoll(message) }
                        }
                    }
                } else if message.hasPayloadCard {
                    if let voice = message.voice { VoiceCard(message: message, note: voice, source: CardSource(message, session)) }
                    if let location = message.location { LocationCard(message: message, location: location, source: CardSource(message, session)) }
                    if let contact = message.contact { ContactCard(message: message, contact: contact, source: CardSource(message, session)) }
                } else if message.filePath != nil {
                    ThreadRootFile(session: session, message: message)
                    if message.hasText { Text(message.plainText).lineLimit(2) }
                } else {
                    text
                }
                if isCut {
                    Text(isExpanded ? "Show less" : "Show more")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        // The size of the messages below.
        .font(.system(size: 14))
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, bottom)
        .contentShape(.rect)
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
            Text(message.plainText)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { clippedHeight = $0 }
                // All of it at the same width, unseen, to tell whether the three lines cut anything.
                .background(alignment: .top) {
                    Text(message.plainText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
        }
    }
}
