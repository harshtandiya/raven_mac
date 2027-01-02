import Foundation

public enum RealtimeEvent: Sendable {
    /// Joined the site. `isReconnect` means events were missed: refetch channels, unread counts and the open channel.
    case connected(isReconnect: Bool)
    case disconnected
    /// The server refused the login. The connection stops trying.
    case rejected(reason: String)
    case messageCreated(Message)
    case messageEdited(MessageEdit)
    case messageDeleted(channelID: String, messageID: String)
    case reactionsChanged(channelID: String, messageID: String, reactions: [Reaction])
    /// The user saved or unsaved a message, here or elsewhere. `userIDs` is everybody who has saved it.
    case messageSaved(channelID: String, messageID: String, userIDs: Set<String>)
    case channelActivity(ChannelActivity)
    /// Somebody else reacted to a message of the user's, or took a reaction back. Older servers do not send it.
    case reactionNotification(messageID: String, removed: Bool)
    case mentioned(channelID: String, messageID: String)
    /// A message that mentioned the user was deleted. The server does not say in which channel.
    case mentionRemoved(messageID: String)
    case channelListChanged
    /// One of my reminders fired or was read.
    case remindersUpdated
    /// One of my scheduled messages was made, changed, sent or deleted.
    case scheduledUpdated
    /// Somebody replied to a thread, or a reply was deleted. Sent to every user. `parentID` is the channel the thread
    /// hangs in, when the server says. A `lastReplyAt` of nil means a delete.
    case threadReply(threadID: String, parentID: String?, replyCount: Int?, lastReplyAt: String?)
    /// A thread the user is a member of has something new.
    /// `at` is the time of the new reply.
    case unreadThread(threadID: String, senderID: String?, at: String?)
    case presenceChanged(userID: String, isActive: Bool)
    /// Everybody who is typing in a channel that `view` named, me included. Replaces the last list.
    case typersChanged(channelID: String, userIDs: [String])
    case pollUpdated(channelID: String, messageID: String, pollID: String)
    case linkPreviewsUpdated(channelID: String, previews: [LinkPreview])
    /// There is no socket server at this address ("host:port", or two of them with "or"): a few tries in a row were
    /// refused or answered 404. The connection goes on trying, and `connected` follows when one turns up.
    case unreachable(address: String)
}

/// `message_edited` leaves out id fields and author, so it is a patch and not a `Message`.
public struct MessageEdit: Sendable, Equatable {
    public var channelID: String
    public var messageID: String
    public var html: String
    public var plainText: String
    public var isEdited: Bool
    public var isThread: Bool
    public var reactions: [Reaction]
    /// Nil when absent from the payload; empty string when an edit removed all links.
    public var links: String?
    /// Nil when absent from the payload.
    public var hideLinkPreview: Bool?

    public init(
        channelID: String, messageID: String, html: String, plainText: String, isEdited: Bool, isThread: Bool,
        reactions: [Reaction], links: String? = nil, hideLinkPreview: Bool? = nil
    ) {
        self.channelID = channelID
        self.messageID = messageID
        self.html = html
        self.plainText = plainText
        self.isEdited = isEdited
        self.isThread = isThread
        self.reactions = reactions
        self.links = links
        self.hideLinkPreview = hideLinkPreview
    }
}

/// `raven:unread_channel_count_updated`: something happened in a channel, open or not.
/// Despite its name it has no count.
public struct ChannelActivity: Sendable, Equatable {
    public enum Kind: Sendable { case newMessage, edited, deleted, other }
    public var channelID: String
    public var kind: Kind
    public var senderID: String?
    public var isDirectMessage: Bool
    /// Raw server timestamp. Absent on edits.
    public var at: String?
    /// Only sent for DMs.
    public var preview: String?
    /// The channel is a thread. Its id is a message id, and it is not in the channel list.
    public var isThread: Bool

    public init(
        channelID: String, kind: Kind, senderID: String?, isDirectMessage: Bool, at: String?, preview: String?,
        isThread: Bool = false
    ) {
        self.channelID = channelID
        self.kind = kind
        self.senderID = senderID
        self.isDirectMessage = isDirectMessage
        self.at = at
        self.preview = preview
        self.isThread = isThread
    }
}

/// Live connection to Frappe's Socket.IO server. Reconnects by itself until `stop()`.
public actor RealtimeConnection {
    /// One consumer. Finishes after `stop()`.
    public nonisolated let events: AsyncStream<RealtimeEvent>

    /// `absent`: nothing is listening there, or what is there is not a socket server.
    private enum Outcome { case dropped, absent, refused(String), rejected(String) }

    /// Covers the upgrade, the join and the server's own login check, which may take 20 s.
    private static let joinTimeout = Duration.seconds(30)
    private static let probeTimeout = Duration.seconds(5)
    /// A site that is being restarted can answer 404 for a moment.
    private static let triesBeforeUnreachable = 3

    private let continuation: AsyncStream<RealtimeEvent>.Continuation
    private let http: SiteHTTP
    private let client: RavenClient
    private let siteName: String
    /// Where to try, the next one first. Two when nobody typed a socket address and this is a local bench.
    private var socketURLs: [URL]
    private let socketNames: String

    private var channelIDs: Set<String> = []
    private var viewedIDs: Set<String> = []
    private var runner: Task<Void, Never>?
    private var sleeper: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    /// The browser login's token this socket was opened with.
    private var socketToken: String?
    /// The socket was closed on purpose, to open the next one at once.
    private var isRenewing = false
    /// How long the server may stay silent. From its handshake.
    private var patience = Duration.seconds(45)
    private var failures = 0
    /// Tries in a row that found no socket server.
    private var absences = 0
    private var isJoined = false
    private var wasJoined = false
    private var isStopped = false

    public init(credentials: Credentials, siteName: String) {
        self.init(credentials: credentials, siteName: siteName, session: SiteHTTP.sharedSession)
    }

    init(credentials: Credentials, siteName: String, session: URLSession) {
        (events, continuation) = AsyncStream.makeStream()
        client = RavenClient(credentials: credentials, session: session)
        http = SiteHTTP(siteURL: credentials.siteURL, credentials: credentials, session: session)
        self.siteName = siteName
        let socketURLs = Self.socketURLs(for: credentials)
        self.socketURLs = socketURLs
        socketNames = socketURLs.compactMap { url in
            url.host(percentEncoded: false).map { host in url.port.map { "\(host):\($0)" } ?? host }
        }.joined(separator: " or ")
        // The run loop keeps this actor alive, so a consumer that goes away has to end it.
        continuation.onTermination = { [weak self] _ in
            Task { await self?.stop() }
        }
    }

    public func start() {
        guard !isStopped, runner == nil else { return }
        failures = 0
        absences = 0
        runner = Task { await run() }
    }

    public func stop() {
        guard !isStopped else { return }
        isStopped = true
        runner?.cancel()
        sleeper?.cancel()
        watchdog?.cancel()
        socket?.cancel()
        continuation.finish()
    }

    /// Call on wake from sleep and when the network returns: checks the socket now instead of waiting for backoff.
    public func reconnectNow() {
        guard !isStopped else { return }
        failures = 0
        absences = 0
        sleeper?.cancel()
        guard let socket else { return }
        // The socket may be fine, and a reconnect makes the app refetch. So ask it first.
        expect(answerWithin: Self.probeTimeout, on: socket)
        socket.sendPing { [weak self] error in
            guard error == nil else { return socket.cancel() }
            Task { await self?.probeAnswered(on: socket) }
        }
    }

    #if DEBUG
    var roomsForChecks: Set<String> { channelIDs.union(viewedIDs) }
    #endif

    /// Receive live messages of this channel. Kept across reconnects.
    public func subscribe(to channelID: String) {
        guard channelIDs.insert(channelID).inserted, isJoined, !renewIfSpent() else { return }
        emit("doc_subscribe", "Raven Channel", channelID)
    }

    /// The server checks each new room with the token of the handshake, and says nothing when it refuses.
    /// Once that token is spent, only a new connection gets the room. It joins all rooms again.
    private func renewIfSpent() -> Bool {
        guard let oauth = client.credentials.oauth, let socketToken, !oauth.isCurrent(socketToken) else { return false }
        isRenewing = true
        socket?.cancel()
        return true
    }

    public func unsubscribe(from channelID: String) {
        guard channelIDs.remove(channelID) != nil, isJoined else { return }
        emit("doc_unsubscribe", "Raven Channel", channelID)
    }

    /// The channels on screen. Only those who look at a channel hear who is typing in it. Kept across reconnects.
    public func view(_ channelIDs: Set<String>) {
        let new = channelIDs.subtracting(viewedIDs), old = viewedIDs.subtracting(channelIDs)
        viewedIDs = channelIDs
        guard isJoined else { return }
        for id in old { emit("doc_close", "Raven Channel", id) }
        guard !new.isEmpty, !renewIfSpent() else { return }
        for id in new { openRoom(id) }
    }

    /// The answer is a `typersChanged`. Nobody says so when a typing person's connection breaks, so ask now and then.
    public func askForTypers(in channelID: String) {
        guard isJoined else { return }
        emit("raven_channel_get_typers", channelID)
    }

    /// The server tells the others once, and keeps it until the opposite or the end of this connection.
    public func setTyping(_ isTyping: Bool, in channelID: String) {
        guard isJoined else { return }
        emit(isTyping ? "raven_channel_typing" : "raven_channel_typing_stopped", channelID)
    }

    private func openRoom(_ channelID: String) {
        emit("doc_open", "Raven Channel", channelID)
        emit("raven_channel_get_typers", channelID)
    }

    // MARK: Run loop

    private func run() async {
        defer { runner = nil }
        while !Task.isCancelled {
            let outcome = await connect()
            if isJoined {
                isJoined = false
                continuation.yield(.disconnected)
            }
            if let reason = await finalReason(outcome) {
                if !Task.isCancelled { continuation.yield(.rejected(reason: http.redacted(reason))) }
                return
            }
            guard !Task.isCancelled else { return }
            if isRenewing {
                isRenewing = false
                continue
            }
            if case .absent = outcome { absences += 1 } else { absences = 0 }
            if absences == Self.triesBeforeUnreachable { continuation.yield(.unreachable(address: socketNames)) }
            // Take turns until one has let us in, then stay with that one.
            if !wasJoined, socketURLs.count > 1 { socketURLs.append(socketURLs.removeFirst()) }
            await backOff()
        }
    }

    private func finalReason(_ outcome: Outcome) async -> String? {
        switch outcome {
        case .dropped, .absent: nil
        case .rejected(let reason): reason
        // "Unauthorized" can also mean that the socket server could not reach its web server.
        // The Python server uses the same text for both, so the site itself has to say.
        case .refused(let reason): await client.isKeyRefused() ? reason : nil
        }
    }

    private func backOff() async {
        let seconds = min(30, pow(2, Double(min(failures, 5)))) * Double.random(in: 0.75...1)
        failures += 1
        let sleeper = Task { _ = try? await Task.sleep(for: .seconds(max(1, seconds))) }
        self.sleeper = sleeper
        await sleeper.value
        self.sleeper = nil
    }

    // MARK: One connection

    private func connect() async -> Outcome {
        var bearer: String?
        if let oauth = client.credentials.oauth {
            do {
                bearer = try await oauth.accessToken(replacing: nil, over: http.session)
            } catch RavenError.notAuthorized {
                return .rejected("Your login has ended.")
            } catch {
                return .dropped
            }
            guard !Task.isCancelled else { return .dropped }
        }
        socketToken = bearer
        guard let request = upgradeRequest(bearer: bearer) else { return .rejected("The socket address is not secure.") }
        let socket = http.session.webSocketTask(with: request)
        socket.maximumMessageSize = 16 << 20
        self.socket = socket
        defer {
            self.socket = nil
            watchdog?.cancel()
            socket.cancel()
        }
        expect(answerWithin: Self.joinTimeout, on: socket)
        socket.resume()
        do {
            while true {
                guard case .string(let text) = try await socket.receive() else { continue }
                if let outcome = handle(SocketFrame(text, site: siteName), on: socket) { return outcome }
            }
        } catch {
            let status = (socket.response as? HTTPURLResponse)?.statusCode
            if status == 404 || (error as? URLError)?.code == .cannotConnectToHost { return .absent }
            guard status == 401 || status == 403 else { return .dropped }
            // A token can be renewed, so the site itself has to say whether this login is over.
            let reason = "The server refused the login."
            return bearer == nil ? .rejected(reason) : .refused(reason)
        }
    }

    /// Returns an outcome when the connection is over. Synchronous, so no call can slip in between.
    private func handle(_ frame: SocketFrame, on socket: URLSessionWebSocketTask) -> Outcome? {
        switch frame {
        case .open(let interval, let timeout):
            patience = interval + timeout
            send(SocketFrame.join(site: siteName), on: socket)
        case .ping:
            send(SocketFrame.pong, on: socket)
            if isJoined { expect(answerWithin: patience, on: socket) }
        case .joined:
            joined(on: socket)
        case .refused(let reason):
            return Self.isFinal(reason) ? .rejected(reason) : .refused(reason)
        case .closed:
            return .dropped
        case .event(let name, let payload):
            if let event = RealtimeEvent(name: name, payload: payload) { continuation.yield(event) }
        case .ignored:
            break
        }
        return nil
    }

    private func joined(on socket: URLSessionWebSocketTask) {
        guard !isJoined else { return }
        isJoined = true
        failures = 0
        absences = 0
        expect(answerWithin: patience, on: socket)
        // Every Raven user may read this doctype. Its room gets the activity of all normal channels.
        emit("doctype_subscribe", "Raven User")
        for channelID in channelIDs { emit("doc_subscribe", "Raven Channel", channelID) }
        for channelID in viewedIDs { openRoom(channelID) }
        continuation.yield(.connected(isReconnect: wasJoined))
        wasJoined = true
    }

    /// Both servers check these before they look at the key.
    private static func isFinal(_ reason: String) -> Bool {
        ["Invalid namespace", "Invalid origin", "Missing cookie", "No authentication method"]
            .contains { reason.hasPrefix($0) }
    }

    // MARK: Watchdog

    /// Kills the socket unless this is called again in time. The clock also runs while the Mac sleeps.
    private func expect(answerWithin limit: Duration, on socket: URLSessionWebSocketTask) {
        watchdog?.cancel()
        watchdog = Task {
            do { try await Task.sleep(for: limit) } catch { return }
            // Not cancel(with:), which waits for a dead server to say goodbye.
            socket.cancel()
        }
    }

    private func probeAnswered(on socket: URLSessionWebSocketTask) {
        guard self.socket === socket, !isStopped else { return }
        expect(answerWithin: isJoined ? patience : Self.joinTimeout, on: socket)
    }

    // MARK: Sending

    private func emit(_ event: String...) {
        guard let socket else { return }
        send(SocketFrame.emit(event, site: siteName), on: socket)
    }

    /// Does not wait, so frames leave in the order of the calls. A failed send also fails `receive`.
    private func send(_ text: String, on socket: URLSessionWebSocketTask) {
        socket.send(.string(text)) { _ in }
    }

    private func upgradeRequest(bearer: String?) -> URLRequest? {
        guard let socketURL = socketURLs.first, let origin = http.siteURL.origin else { return nil }
        // The watchdog decides when a quiet socket is dead, not URLSession.
        var request = URLRequest(url: socketURL, timeoutInterval: 86_400)
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(siteName, forHTTPHeaderField: "X-Frappe-Site-Name")
        http.authorize(&request, bearer: bearer)
        return request
    }

    private static func socketURLs(for credentials: Credentials) -> [URL] {
        var bases = [credentials.liveURL]
        // A guessed address can be wrong: a bench behind a proxy serves Socket.IO on the site's own port.
        if credentials.socketURL == nil, credentials.liveURL != credentials.siteURL { bases.append(credentials.siteURL) }
        return bases.compactMap { base in
            guard base.isSafeForSecrets, let origin = base.origin else { return nil }
            // "https://…" becomes "wss://…", and "http://…" becomes "ws://…".
            return URL(string: "ws" + origin.dropFirst(4) + "/socket.io/?EIO=4&transport=websocket")
        }
    }
}
