import RavenKit

/// Leaving a workspace.
extension Session {
    /// The workspace whose channels are listed, if I am in it.
    var shownWorkspace: Workspace? {
        guard case .workspace(let id) = area else { return nil }
        return workspaces.first { $0.id == id }
    }

    static func leaveWarning(_ workspace: Workspace) -> String {
        workspace.canRejoin ? "You can join it again at any time." : "An admin has to add you again."
    }

    /// Its channels go with it. The server refuses its last admin.
    func leave(_ workspace: Workspace) {
        guard busyIDs.insert(workspace.id).inserted else { return }
        Task {
            defer { busyIDs.remove(workspace.id) }
            do {
                try await client.leaveWorkspace(workspace.id)
            } catch {
                guard !isStopped else { return }
                return show(notice: "Couldn't leave \(workspace.name). \(error.userText)")
            }
            guard !isStopped else { return }
            forget(workspace)
            await loadWorkspaces()
            await refreshChannels()
            reloadNotifications()
            if savedList.isLoaded { savedList.reload() }
            if threadList.isLoaded { threadList.reload() }
        }
    }

    /// Said here too, so that it goes even if the reloads fail.
    private func forget(_ workspace: Workspace) {
        workspaceRevision += 1
        let isIn = { (channel: Channel) in !channel.isDirectMessage && channel.workspace == workspace.id }
        let gone = Set(channels.values.filter(isIn).map(\.id))
        let isOpen = selectedID.map(gone.contains) == true
            || thread.flatMap { parentID(ofThread: $0.id) }.map(gone.contains) == true
        if isOpen { closeConversation() }
        for id in gone {
            forgetUnread(id)
            memberIDs[id] = nil
        }
        pinnedRevision += 1
        pinnedIDs.subtract(gone)
        lastSelected[.workspace(workspace.id)] = nil
        setChannels(channels.values.filter { !isIn($0) })
        workspaces.removeAll { $0.id == workspace.id }
        if area == .workspace(workspace.id) { show(workspaceList.first.map { .workspace($0.id) } ?? .directMessages) }
    }
}
