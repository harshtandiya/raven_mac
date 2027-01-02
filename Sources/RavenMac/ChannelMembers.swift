import Observation
import RavenKit
import SwiftUI

/// Add People: who is chosen, and how the adding goes.
@Observable
final class AddPeopleForm: Identifiable {
    var query = ""
    /// In the order they were chosen.
    var chosen: [User] = []
    /// People of the workspace who are not members. Nil while it loads.
    var people: [User]?
    var loadError: String?
    var failure: String?
    private(set) var isAdding = false

    var canAdd: Bool { !chosen.isEmpty && !isAdding }

    var matches: [User] {
        (people ?? []).filter { query.isEmpty || $0.fullName.localizedStandardContains(query) }
    }

    func toggle(_ user: User) {
        if let index = chosen.firstIndex(where: { $0.id == user.id }) { chosen.remove(at: index) } else { chosen.append(user) }
    }

    func load(for details: ChannelDetailsForm, in session: Session) async {
        guard let workspace = session.channels[details.channelID]?.workspace else { return }
        loadError = nil
        do {
            async let all = session.client.workspaceMemberIDs(workspace)
            async let inChannel = session.client.members(of: details.channelID)
            let (ids, members) = try await (all, inChannel)
            let taken = Set(members.map(\.userID))
            people = ids.filter { !taken.contains($0) }.compactMap { session.users[$0] }.filter(\.isEnabled)
                .sorted { ($0.fullName.localizedLowercase, $0.id) < ($1.fullName.localizedLowercase, $1.id) }
        } catch {
            loadError = error.userText
        }
    }

    func add(for details: ChannelDetailsForm, in session: Session) async {
        guard canAdd else { return }
        isAdding = true
        failure = nil
        defer { isAdding = false }
        do {
            try await session.client.addChannelMembers(chosen.map(\.id), to: details.channelID)
            guard !session.isStopped else { return }
            if details.adding === self { details.adding = nil }
            await details.loadMembers(in: session)
        } catch {
            failure = error.userText
            if details.adding !== self { session.show(notice: "Couldn't add people. \(error.userText)") }
        }
    }
}

extension ChannelDetailsForm {
    /// Also what the faces in the channel's header show.
    func loadMembers(in session: Session) async {
        membersLoad += 1
        let load = membersLoad
        membersError = nil
        do {
            let found = try await session.client.members(of: channelID)
            guard load == membersLoad, !session.isStopped else { return }
            members = found.sorted {
                (session.name(of: $0.userID).localizedLowercase, $0.userID) < (session.name(of: $1.userID).localizedLowercase, $1.userID)
            }
            session.memberIDs[channelID] = found.map(\.userID).sorted()
        } catch {
            if load == membersLoad { membersError = error.userText }
        }
    }

    func setAdmin(_ isAdmin: Bool, _ member: ChannelMember, in session: Session) async {
        guard let memberID = member.memberID else { return }
        await change(member.userID, isAdmin ? "Couldn't make them an admin." : "Couldn't remove them as admin.", in: session) {
            try await session.client.setChannelAdmin(isAdmin, memberID: memberID)
        }
    }

    func remove(_ userID: String, in session: Session) async {
        await change(userID, "Couldn't remove them.", in: session) {
            try await session.client.removeChannelMember(userID, from: self.channelID)
        }
    }

    /// Not optimistic: the row shows that it works, then the list is loaded again.
    private func change(_ userID: String, _ refused: String, in session: Session, _ request: () async throws -> Void) async {
        guard busyIDs.insert(userID).inserted else { return }
        failure = nil
        defer { busyIDs.remove(userID) }
        do {
            try await request()
            guard !session.isStopped else { return }
            await loadMembers(in: session)
        } catch {
            if session.channelDetails === self {
                failure = "\(refused) \(error.userText)"
            } else {
                session.show(notice: "\(refused) \(error.userText)")
            }
        }
    }

    /// What I may do to a member, as menu commands. Only a channel admin may remove: the server asks for that.
    func canChange(_ member: ChannelMember, of channel: Channel, me: String) -> (admin: Bool, remove: Bool) {
        guard member.userID != me, canManage(channel) else { return (false, false) }
        return (member.memberID != nil, channel.isAdmin && channel.kind != .open)
    }
}

struct ChannelMembersTab: View {
    let session: Session
    let form: ChannelDetailsForm
    let channel: Channel

    var body: some View {
        @Bindable var form = form
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("Filter members", text: $form.memberQuery).textFieldStyle(.roundedBorder)
                // Everybody is in an open channel already.
                if channel.isMember, channel.kind != .open {
                    Button("Add People…") { form.adding = AddPeopleForm() }
                }
            }
            list
        }
        .padding(.horizontal, 20)
        .task { if form.members == nil { await form.loadMembers(in: session) } }
        .sheet(item: $form.adding) { adding in AddPeopleView(session: session, details: form, form: adding) }
    }

    private var shown: [ChannelMember] {
        let query = form.memberQuery
        return (form.members ?? []).filter { query.isEmpty || session.name(of: $0.userID).localizedStandardContains(query) }
    }

    private var list: some View {
        let shown = shown
        return List(shown) { member in row(member) }
            .listStyle(.bordered)
            .overlay {
                if let error = form.membersError, form.members == nil {
                    ContentUnavailableView {
                        Label("Can't Load", systemImage: "exclamationmark.bubble")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") { Task { await form.loadMembers(in: session) } }
                    }
                } else if form.members == nil {
                    ProgressView().controlSize(.small)
                } else if shown.isEmpty {
                    if form.memberQuery.isEmpty {
                        ContentUnavailableView("No Members", systemImage: "person.2")
                    } else {
                        ContentUnavailableView.search(text: form.memberQuery)
                    }
                }
            }
    }

    private func row(_ member: ChannelMember) -> some View {
        let name = session.name(of: member.userID)
        let may = form.canChange(member, of: channel, me: session.me.id)
        let isBusy = form.busyIDs.contains(member.userID)
        return HStack(spacing: 8) {
            Button {
                session.channelDetails = nil
                session.startDirectMessage(with: member.userID)
            } label: {
                HStack(spacing: 8) {
                    AvatarView(
                        user: session.users[member.userID], name: name, size: 26, isOnline: session.isOnline(member.userID),
                        load: session.client.data(at:))
                    Text(verbatim: name).lineLimit(1).help(name)
                    if member.userID == session.me.id { Text("You").foregroundStyle(.secondary).fixedSize() }
                    Spacer(minLength: 0)
                    if member.isAdmin { Text("Admin").foregroundStyle(.secondary).fixedSize() }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(session.isOnline(member.userID) ? "online" : "")
            .accessibilityHint("Sends a direct message")
            if may.admin || may.remove {
                // One width, so "Admin" lines up.
                ZStack {
                    if isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Menu {
                            commands(member, may)
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("Options for \(name)")
                    }
                }
                .frame(width: 24)
            } else if form.canManage(channel) {
                Color.clear.frame(width: 24, height: 1)
            }
        }
        .padding(.vertical, 2)
        .contextMenu { if !isBusy { commands(member, may) } }
    }

    @ViewBuilder private func commands(_ member: ChannelMember, _ may: (admin: Bool, remove: Bool)) -> some View {
        if may.admin {
            Button(member.isAdmin ? "Remove as Admin" : "Make Admin") {
                Task { await form.setAdmin(!member.isAdmin, member, in: session) }
            }
        }
        if may.remove { Button("Remove from Channel…", role: .destructive) { form.confirm = .remove(member.userID) } }
    }
}

struct AddPeopleView: View {
    let session: Session
    let details: ChannelDetailsForm
    let form: AddPeopleForm
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        @Bindable var form = form
        VStack(alignment: .leading, spacing: 12) {
            Text("Add People").font(.headline).accessibilityAddTraits(.isHeader)
            TextField("Search people", text: $form.query)
                .textFieldStyle(.roundedBorder)
                .focused($isSearchFocused)
                .disabled(form.isAdding)
            if !form.chosen.isEmpty {
                PickTokens(items: form.chosen, name: \.fullName, remove: form.toggle).disabled(form.isAdding)
            }
            people
            FormFoot(
                failure: form.failure, isCreating: form.isAdding, canCreate: form.canAdd,
                cancel: { details.adding = nil }, title: "Add", working: "Adding", canCancel: !form.isAdding
            ) {
                Task { await form.add(for: details, in: session) }
            }
        }
        .padding(20)
        .frame(width: 400)
        .interactiveDismissDisabled(form.isAdding)
        .onAppear { isSearchFocused = true }
        .task { if form.people == nil { await form.load(for: details, in: session) } }
    }

    private var people: some View {
        let matches = form.matches
        let chosen = Set(form.chosen.map(\.id))
        return PickList(items: matches, isChosen: { chosen.contains($0.id) }, toggle: form.toggle) { user in
            AvatarView(user: user, name: user.fullName, size: 20, load: session.client.data(at:))
            Text(verbatim: user.fullName).lineLimit(1)
        }
        .frame(height: 260)
        .overlay {
            if let error = form.loadError {
                ContentUnavailableView {
                    Label("Can't Load", systemImage: "exclamationmark.bubble")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await form.load(for: details, in: session) } }
                }
            } else if form.people == nil {
                ProgressView().controlSize(.small)
            } else if form.people?.isEmpty == true {
                ContentUnavailableView(
                    "No One to Add", systemImage: "person.2", description: Text("Everyone in the workspace is a member."))
            } else if matches.isEmpty {
                ContentUnavailableView.search(text: form.query)
            }
        }
        .disabled(form.isAdding)
    }
}
