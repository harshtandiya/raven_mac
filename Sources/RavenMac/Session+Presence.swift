import RavenKit

extension Session {
    func isOnline(_ userID: String?) -> Bool { userID.map(onlineIDs.contains) ?? false }

    func setOnline(_ userID: String, _ isOnline: Bool) {
        presenceDuringLoad[userID] = isOnline
        if isOnline {
            if !onlineIDs.contains(userID) { onlineIDs.insert(userID) }
        } else if onlineIDs.contains(userID) {
            onlineIDs.remove(userID)
        }
    }

    func refreshPresence() {
        lastPresenceLoad = .now
        presenceDuringLoad = [:]
        Task {
            guard let ids = try? await client.activeUserIDs(), !isStopped else { return }
            var online = ids
            // Events that came in meanwhile are newer than the answer.
            for (id, isOnline) in presenceDuringLoad {
                if isOnline { online.insert(id) } else { online.remove(id) }
            }
            if reportedActive { online.insert(me.id) }
            if onlineIDs != online { onlineIDs = online }
        }
    }

    /// When the window comes to the front, for what has no live event or reaches only some users.
    func refreshStale() {
        guard let loaded = lastPresenceLoad, .now - loaded > .seconds(180) else { return }
        refreshPresence()
        refreshNotifications()
        Task { await account.load(isQuiet: true) }
        Task { await loadRecap() }
    }

    /// Called when the window becomes active or inactive.
    func notePresence() {
        if isWindowActive {
            cancelTimer("away")
            reportActiveWhileInUse()
        } else {
            cancelTimer("active")
            // A short look at another app is not being away.
            later("away", after: .seconds(120)) { self.report(false) }
        }
    }

    /// The server forgets an active user after 15 minutes, so say it again before that.
    private func reportActiveWhileInUse() {
        let interval = Duration.seconds(600)
        if !reportedActive || lastReport.map({ .now - $0 >= interval }) != false { report(true) }
        // Only what is left of it: a look at another app must not start the ten minutes again.
        let age = lastReport.map { .now - $0 } ?? .zero
        later("active", after: interval - age) { self.reportActiveWhileInUse() }
    }

    private func report(_ isActive: Bool) {
        guard reportedActive || isActive else { return }
        reportedActive = isActive
        lastReport = .now
        setOnline(me.id, isActive)
        Task {
            // Say it again at the next chance when it did not get through.
            if (try? await client.reportActive(isActive)) == nil { lastReport = nil }
        }
    }

    /// Logging out and quitting.
    func leavePresence() {
        guard reportedActive else { return }
        reportedActive = false
        let client = client
        Task { try? await client.reportActive(false) }
    }

    /// The same for quitting, which has to wait for the request, but not for long.
    func leavePresenceBeforeQuit() async {
        stopTyping()
        // Or "active" could be said again while "away" is on its way.
        cancelTimer("active")
        cancelTimer("away")
        guard reportedActive else { return }
        reportedActive = false
        let client = client
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await client.reportActive(false) }
            group.addTask { try? await Task.sleep(for: .seconds(2)) }
            await group.next()
            group.cancelAll()
        }
    }
}
