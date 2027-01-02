import Observation
import RavenKit

enum ChannelDetailsTab: String, CaseIterable {
    case about = "About", members = "Members", files = "Files", links = "Links", threads = "Threads"
}

/// What the sheet asks before doing.
enum ChannelConfirm: Equatable {
    case type(Channel.Kind), archive, delete, leave, remove(String)
}

/// The Channel Details sheet of one channel: what it has loaded, and what it is about to change.
@Observable
final class ChannelDetailsForm: Identifiable {
    let channelID: String
    var tab: ChannelDetailsTab
    /// The server's word on whether I may change the channel. Until it is there, the channel list's.
    var mayManage: Bool?
    var confirm: ChannelConfirm?
    /// Why the server refused, on the tab that asked.
    var failure: String?
    /// Archive or Delete is on its way.
    var isClosing = false

    // Members. See `ChannelMembers.swift`.
    var members: [ChannelMember]?
    var membersError: String?
    var memberQuery = ""
    /// Members with a change on its way.
    var busyIDs: Set<String> = []
    var adding: AddPeopleForm?
    @ObservationIgnored var membersLoad = 0

    // Files, links and threads, each made when its tab is first shown. See `ChannelContents.swift`.
    @ObservationIgnored var files: PagedList<SearchResult>?
    @ObservationIgnored var links: PagedList<SearchResult>?
    @ObservationIgnored var threads: PagedList<ThreadItem>?

    init(_ channelID: String, tab: ChannelDetailsTab = .about) {
        self.channelID = channelID
        self.tab = tab
    }

    func canManage(_ channel: Channel) -> Bool { mayManage ?? channel.isAdmin }

    /// Asks again what may have changed since.
    func refresh(in session: Session) async {
        if session.channels[channelID]?.isMember == true, let may = try? await session.client.canManageChannel(channelID) {
            mayManage = may
        } else if session.channels[channelID]?.isMember == false {
            mayManage = false
        }
        if members != nil || membersError != nil { await loadMembers(in: session) }
    }

    /// Shown at once, and put back when the server says no.
    func rename(_ typed: String, in session: Session) async {
        let name = Channel.serverName(typed)
        guard Channel.isAllowedName(name) else {
            return refuse("Use letters, numbers and hyphens, up to 50 characters.", in: session)
        }
        await save(\.name, name, in: session) { try await session.client.renameChannel(self.channelID, to: name) }
    }

    func describe(_ text: String, in session: Session) async {
        await save(\.about, text, in: session) { try await session.client.setChannelDescription(self.channelID, text) }
    }

    func setKind(_ kind: Channel.Kind, in session: Session) async {
        await save(\.kind, kind, in: session) { try await session.client.setChannelKind(self.channelID, kind) }
        // An open channel has everybody, so who is in it changed with the type.
        guard session.channels[channelID]?.kind == kind else { return }
        session.memberIDs[channelID] = nil
        session.loadMembers(channelID)
        if members != nil { await loadMembers(in: session) }
    }

    private func save<Value: Equatable>(
        _ field: WritableKeyPath<Channel, Value>, _ value: Value, in session: Session, _ request: () async throws -> Void
    ) async {
        guard let old = session.channels[channelID]?[keyPath: field], old != value else { return }
        failure = nil
        session.channels[channelID]?[keyPath: field] = value
        do {
            try await request()
            guard !session.isStopped else { return }
            session.refetchChannels(after: .milliseconds(100))
        } catch {
            if session.channels[channelID]?[keyPath: field] == value { session.channels[channelID]?[keyPath: field] = old }
            refuse(error.userText, in: session)
        }
    }

    /// On the sheet, or as a notice when it is gone.
    private func refuse(_ text: String, in session: Session) {
        if session.channelDetails === self { failure = text } else { session.show(notice: "Couldn't save. \(text)") }
    }

    /// Does what was asked about.
    func perform(_ confirm: ChannelConfirm, in session: Session) async {
        switch confirm {
        case .type(let kind): await setKind(kind, in: session)
        case .remove(let userID): await remove(userID, in: session)
        case .leave:
            session.channelDetails = nil
            session.leave(channelID)
        case .archive: await close("Couldn't archive.", in: session) { try await session.client.archiveChannel(self.channelID) }
        case .delete: await close("Couldn't delete.", in: session) { try await session.client.deleteChannel(self.channelID) }
        }
    }

    /// Archive or Delete: the channel leaves the app, and the sheet with it.
    private func close(_ refused: String, in session: Session, _ request: () async throws -> Void) async {
        guard !isClosing else { return }
        isClosing = true
        failure = nil
        defer { isClosing = false }
        do {
            try await request()
            guard !session.isStopped else { return }
            session.forgetUnread(channelID)
            session.pinnedRevision += 1
            session.pinnedIDs.remove(channelID)
            session.memberIDs[channelID] = nil
            session.setChannels(session.channels.values.filter { $0.id != channelID })
            await session.refreshChannels()
        } catch {
            if session.channelDetails === self {
                failure = "\(refused) \(error.userText)"
            } else {
                session.show(notice: "\(refused) \(error.userText)")
            }
        }
    }
}

extension Session {
    func showDetails(of channelID: String, tab: ChannelDetailsTab = .about) {
        guard channels[channelID]?.isDirectMessage == false else { return }
        let form = ChannelDetailsForm(channelID, tab: tab)
        channelDetails = form
        // The list may not know that my admin right changed: the server sends no event for that.
        refetchChannels(after: .zero)
    }

    /// The channel list is new: the sheet follows it, and closes with its channel.
    func followDetails() {
        guard let form = channelDetails else { return }
        guard channels[form.channelID] != nil else { return channelDetails = nil }
        Task { await form.refresh(in: self) }
    }

    /// Closes the sheet and goes to the message.
    func showInConversation(_ messageID: String, in channelID: String) {
        channelDetails = nil
        go(to: channelID)
        scroll(to: messageID, in: channelID)
    }
}
