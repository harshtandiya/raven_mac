import AppKit
import RavenKit
import SwiftUI

// The Files, Links and Threads tabs of Channel Details.

/// So that a name written from right to left does not reorder what stands beside it.
private func isolated(_ name: String) -> String { "\u{2068}\(name)\u{2069}" }

extension ChannelDetailsForm {
    func fileList(in session: Session) -> PagedList<SearchResult> {
        if let files { return files }
        let list = contentList(.files, in: session)
        files = list
        return list
    }

    func linkList(in session: Session) -> PagedList<SearchResult> {
        if let links { return links }
        let list = contentList(.links, in: session)
        links = list
        return list
    }

    func threadList(in session: Session) -> PagedList<ThreadItem> {
        if let threads { return threads }
        let (client, id) = (session.client, channelID)
        let list = PagedList<ThreadItem>(after: { last, _, limit in
            try await client.channelThreads(id, after: last, limit: limit)
        })
        threads = list
        list.reload()
        return list
    }

    /// As the search area asks, limited to this channel.
    private func contentList(_ kind: SearchKind, in session: Session) -> PagedList<SearchResult> {
        let (client, query) = (session.client, SearchQuery(kind: kind, channelID: channelID))
        let list = PagedList<SearchResult>(after: { last, offset, limit in
            // Files go on from the last row, links count rows.
            let cursor = last.map { SearchCursor(creation: $0.createdAt, id: $0.cursorID, offset: offset) }
            return try await client.search(query, after: cursor, limit: limit).results
        })
        list.reload()
        return list
    }
}

struct ChannelFiles: View {
    let session: Session
    let form: ChannelDetailsForm
    @ViewState private var selection: String?

    var body: some View {
        let list = form.fileList(in: session)
        List(selection: $selection) {
            ForEach(list.items) { result in row(result).tag(result.id) }
            MoreRow(list: list)
        }
        .listStyle(.bordered)
        .overlay { ListStatus(list: list, title: "No Files", icon: "doc", hint: "Files sent here show up here.") }
        // The mouse has its click on the row. These are the keys.
        .onKeyPress(keys: [.return, .space]) { _ in
            guard let result = list.items.first(where: { $0.id == selection }), let target = target(result, in: list)
            else { return .ignored }
            target.activate(in: NSApp.keyWindow)
            return .handled
        }
        .padding(.horizontal, 20)
    }

    private func target(_ result: SearchResult, in list: PagedList<SearchResult>) -> AttachmentTarget? {
        guard let file = Attachment(result) else { return nil }
        return AttachmentTarget(
            file: file, store: session.attachments,
            group: { list.items.compactMap(Attachment.init).filter { AttachmentRules.canQuickLook($0.name) } },
            isShown: { [session, form] in session.channelDetails === form },
            more: ("Show in Conversation", "text.bubble", { session.showInConversation(result.messageID, in: form.channelID) }))
    }

    private func row(_ result: SearchResult) -> some View {
        let target = target(result, in: form.fileList(in: session))
        let name = target?.file.name ?? "Attachment"
        let size = result.fileSize.flatMap { $0 > 0 ? Session.formatFileSize(Int64($0)) : nil }
        let detail = [isolated(session.name(of: result.authorID)), session.shortTime(result.createdAt), size ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let state = target.flatMap { $0.store.states[$0.file.key] }
        return HStack(spacing: 10) {
            Image(nsImage: FileIcon.image(for: name)).resizable().frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle).help(name)
                AttachmentStatus(state: state, otherwise: detail)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .contentShape(.rect)
        .overlay { if let target { AttachmentSource(target: target) { target.activate(in: $0) } } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(detail)")
        .attachmentActions(target)
        .accessibilityAction(named: "Show in Conversation") {
            session.showInConversation(result.messageID, in: form.channelID)
        }
    }
}

extension Attachment {
    /// A file of the Files tab. Its name is the sender's, so it is made safe for the disk.
    init?(_ result: SearchResult) {
        guard let path = result.filePath, !path.isEmpty else { return nil }
        self.init(path: path, name: AttachmentRules.safeName(result.fileName ?? "File"), id: result.messageID)
    }
}

struct ChannelLinks: View {
    let session: Session
    let form: ChannelDetailsForm
    @ViewState private var selection: String?

    var body: some View {
        let list = form.linkList(in: session)
        List(selection: $selection) {
            ForEach(list.items) { result in
                row(result).tag(result.id)
            }
            MoreRow(list: list)
        }
        .listStyle(.bordered)
        .overlay { ListStatus(list: list, title: "No Links", icon: "link", hint: "Links sent here show up here.") }
        .onKeyPress(.return) {
            guard let result = list.items.first(where: { $0.id == selection }) else { return .ignored }
            session.openLink(result)
            return .handled
        }
        .padding(.horizontal, 20)
    }

    private func row(_ result: SearchResult) -> some View {
        let address = result.linkURL ?? ""
        let title = result.linkTitle?.isEmpty == false ? result.linkTitle! : address
        let detail = [isolated(session.name(of: result.authorID)), session.shortTime(result.createdAt)].joined(separator: " · ")
        return Button {
            session.openLink(result)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "link").foregroundStyle(.secondary).frame(width: 28).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                    // Where it goes, not what the page says it is.
                    Text(verbatim: address).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 3)
        .help(address)
        .contextMenu {
            Button("Copy Link") { session.copyLink(result) }.disabled(MessageHTML.safeLink(address) == nil)
            Button("Show in Conversation") { session.showInConversation(result.messageID, in: form.channelID) }
        }
    }
}

extension Session {
    /// Only an address that is safe to hand to the system.
    func openLink(_ result: SearchResult) {
        guard let url = result.linkURL.flatMap(MessageHTML.safeLink) else { return show(notice: "Couldn't open that link.") }
        _ = AttachmentScreen.open(url)
    }

    func copyLink(_ result: SearchResult) {
        guard let url = result.linkURL.flatMap(MessageHTML.safeLink) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    /// Closes the sheet and opens the thread beside its channel.
    func openThreadFromDetails(_ item: ThreadItem) {
        channelDetails = nil
        go(to: item.root.channelID)
        openThread(item.root)
    }
}

struct ChannelThreads: View {
    let session: Session
    let form: ChannelDetailsForm
    @ViewState private var selection: String?

    var body: some View {
        let list = form.threadList(in: session)
        List(selection: $selection) {
            ForEach(list.items) { item in
                Button {
                    session.openThreadFromDetails(item)
                } label: {
                    ThreadRow(session: session, item: item)
                }
                .buttonStyle(.plain)
                .tag(item.id)
                .onAppear { session.threadAppeared(item.id) }
            }
            MoreRow(list: list)
        }
        .listStyle(.bordered)
        .overlay { ListStatus(list: list, title: "No Threads", icon: "text.bubble", hint: "Threads started here show up here.") }
        .onKeyPress(.return) {
            guard let item = list.items.first(where: { $0.id == selection }) else { return .ignored }
            session.openThreadFromDetails(item)
            return .handled
        }
        .padding(.horizontal, 20)
    }
}
