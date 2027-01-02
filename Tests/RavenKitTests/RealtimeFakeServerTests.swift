import Foundation
import Network
import Synchronization
import Testing
@testable import RavenKit

/// A small Socket.IO server on a random loopback port. Holds no tests of its own.
final class FakeSocketServer: Sendable {
    struct Behavior: Sendable {
        /// Set to answer the upgrade with this HTTP status instead of a websocket.
        var httpStatus: Int?
        /// Set to refuse the join with this text.
        var refusal: String?
        var pingInterval = 25_000
        var pingTimeout = 20_000
        var sendsPings = false
    }

    private struct State {
        var behavior: Behavior
        var connections: [NWConnection] = []
        var frames: [[String]] = []
    }

    private final class Headers: Sendable {
        let values = Mutex<[String: String]>([:])
    }

    static let site = "site.test"
    private let queue = DispatchQueue(label: "fake-socket-server")
    private let listener: NWListener
    private let state: Mutex<State>
    private let upgrade: Headers
    private let listening = Listening()

    private final class Listening: Sendable {
        let state = Mutex<NWListener.State>(.setup)
    }

    init(_ behavior: Behavior = Behavior(), port: UInt16? = nil) async throws {
        state = Mutex(State(behavior: behavior))
        let parameters = NWParameters.tcp
        // Loopback only, so macOS has no reason to ask about incoming connections.
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port.flatMap(NWEndpoint.Port.init) ?? .any)
        parameters.allowLocalEndpointReuse = port != nil
        let upgrade = Headers()
        self.upgrade = upgrade
        if behavior.httpStatus == nil {
            let options = NWProtocolWebSocket.Options()
            options.autoReplyPing = true
            options.setClientRequestHandler(queue) { _, headers in
                upgrade.values.withLock { $0 = Dictionary(headers.map { ($0.name.lowercased(), $0.value) }) { $1 } }
                return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
            }
            parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        }
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        let listening = listening
        listener.stateUpdateHandler = { new in listening.state.withLock { $0 = new } }
        listener.start(queue: queue)
        try await eventually { listening.state.withLock { $0 == .ready } }
    }

    deinit {
        listener.cancel()
        state.withLock { $0.connections.forEach { $0.forceCancel() } }
    }

    /// The socket address is said outright: without it a local port means "the socket server is 1000 above".
    var credentials: Credentials {
        let url = URL(string: "http://127.0.0.1:\(port)")!
        return Credentials(siteURL: url, apiKey: "key", apiSecret: "secret", socketURL: url)
    }
    /// Text frames per connection, oldest connection first.
    var frames: [[String]] { state.withLock { $0.frames } }
    var headers: [String: String] { upgrade.values.withLock { $0 } }

    var port: UInt16 { listener.port!.rawValue }
    /// Returns when the port is free again.
    func close() async throws {
        listener.cancel()
        dropAll()
        try await eventually { self.listening.state.withLock { $0 == .cancelled } }
    }
    func change(_ edit: (inout Behavior) -> Void) { state.withLock { edit(&$0.behavior) } }
    func dropAll() { state.withLock { $0.connections }.forEach { $0.forceCancel() } }

    func push(_ text: String) {
        guard let connection = state.withLock({ $0.connections.last }) else { return }
        send(text, on: connection)
    }

    private func accept(_ connection: NWConnection) {
        let (index, behavior) = state.withLock { state in
            state.connections.append(connection)
            state.frames.append([])
            return (state.frames.count - 1, state.behavior)
        }
        connection.start(queue: queue)
        if let status = behavior.httpStatus {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                let reply = "HTTP/1.1 \(status) No\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
            return
        }
        send(#"0{"sid":"a","upgrades":[],"pingInterval":\#(behavior.pingInterval),"pingTimeout":\#(behavior.pingTimeout)}"#, on: connection)
        if behavior.sendsPings { ping(connection, every: behavior.pingInterval) }
        receive(on: connection, index: index)
    }

    private func receive(on connection: NWConnection, index: Int) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, error == nil, context != nil else { return }
            if let data, !data.isEmpty {
                let text = String(decoding: data, as: UTF8.self)
                self.state.withLock { $0.frames[index].append(text) }
                if text == "40/\(Self.site)," { self.answerJoin(on: connection) }
            }
            self.receive(on: connection, index: index)
        }
    }

    private func answerJoin(on connection: NWConnection) {
        if let refusal = state.withLock({ $0.behavior.refusal }) {
            send(#"44/\#(Self.site),{"message":"\#(refusal)"}"#, on: connection)
        } else {
            send(#"40/\#(Self.site),{"sid":"b"}"#, on: connection)
        }
    }

    private func ping(_ connection: NWConnection, every milliseconds: Int) {
        queue.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { [weak self] in
            guard let self, connection.state == .ready || connection.state == .preparing else { return }
            self.send("2", on: connection)
            self.ping(connection, every: milliseconds)
        }
    }

    private func send(_ text: String, on connection: NWConnection) {
        let context = NWConnection.ContentContext(
            identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connection.send(content: Data(text.utf8), contentContext: context, completion: .idempotent)
    }
}

/// Collects events as short words, so tests can compare them.
final class EventLog: Sendable {
    private let words = Mutex<[String]>([])
    private let finished = Mutex(false)

    init(_ connection: RealtimeConnection) {
        let events = connection.events
        Task {
            for await event in events { words.withLock { $0.append(Self.word(event)) } }
            finished.withLock { $0 = true }
        }
    }

    var all: [String] { words.withLock { $0 } }
    var isFinished: Bool { finished.withLock { $0 } }

    private static func word(_ event: RealtimeEvent) -> String {
        switch event {
        case .connected(let isReconnect): isReconnect ? "reconnected" : "connected"
        case .disconnected: "disconnected"
        case .rejected(let reason): "rejected: \(reason)"
        case .messageCreated(let message): "message \(message.channelID): \(message.plainText)"
        case .messageEdited(let edit): "edit \(edit.messageID)\(edit.isThread ? " in thread" : "")"
        case .messageDeleted(_, let id): "delete \(id)"
        case .reactionsChanged(_, let id, let reactions): "reactions \(id): \(reactions.map(\.key).joined())"
        case .messageSaved(_, let id, let users): "saved \(id): \(users.sorted().joined(separator: " "))"
        case .channelActivity(let activity): "activity \(activity.channelID)"
        case .mentioned(_, let id): "mention \(id)"
        case .reactionNotification(let id, let removed): "reaction notice \(id)\(removed ? " removed" : "")"
        case .mentionRemoved(let id): "mention removed \(id)"
        case .channelListChanged: "channels"
        case .remindersUpdated: "reminders"
        case .scheduledUpdated: "scheduled"
        case .threadReply(let id, _, let count, let at): "thread reply \(id): \(count ?? -1)\(at == nil ? " after delete" : "")"
        case .unreadThread(let id, _, _): "unread thread \(id)"
        case .presenceChanged(let id, let isActive): "presence \(id): \(isActive)"
        case .typersChanged(let id, let users): "typers \(id): \(users.joined(separator: " "))"
        case .pollUpdated(let channelID, let messageID, let pollID): "poll \(channelID) \(messageID) \(pollID)"
        case .linkPreviewsUpdated(let id, let previews): "link previews \(id): \(previews.count)"
        case .unreachable(let address): "unreachable \(address)"
        }
    }
}

struct TimedOut: Error {}

/// Waits until `condition` holds. Tests never sleep for a fixed time.
func eventually(within seconds: Double = 20, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while !condition() {
        guard ContinuousClock.now < deadline else { throw TimedOut() }
        try await Task.sleep(for: .milliseconds(10))
    }
}
