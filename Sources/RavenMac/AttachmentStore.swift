import CryptoKit
import Foundation
import Observation
import RavenKit

/// A sent file, as the parts that can show, open or save it know it.
struct Attachment: Hashable {
    let path: String
    let name: String
    /// The message it is on. A file that was deleted can be uploaded again under the same path.
    let id: String

    var key: String { "\(id)\n\(path)" }
}

extension Attachment {
    /// nil while the message is still on its way out.
    init?(_ message: Message) {
        guard let path = message.filePath, !path.isEmpty, !path.hasPrefix(Session.localThumbnailPrefix) else { return nil }
        self.init(path: path, name: message.safeFileName, id: message.id)
    }
}

/// Gets sent files to disk, into this app's caches: one download at a time for each, reused while it is there.
@Observable
final class AttachmentStore {
    enum State: Equatable {
        /// `isShown` once it has taken longer than a moment.
        case downloading(progress: Double, isShown: Bool)
        case failed(String)
    }

    private(set) var states: [String: State] = [:]
    @ObservationIgnored private let client: RavenClient
    @ObservationIgnored let root: URL
    @ObservationIgnored let maxBytes: Int
    @ObservationIgnored let maxAge: TimeInterval
    @ObservationIgnored private var tasks: [String: (id: UUID, task: Task<URL, any Error>)] = [:]
    /// Logged out. Nothing is written after that.
    @ObservationIgnored private var isClosed = false

    init(
        client: RavenClient, root: URL = .cachesDirectory.appending(path: "raven-attachments"),
        maxBytes: Int = 1 << 30, maxAge: TimeInterval = 7 * 24 * 3600
    ) {
        self.client = client
        self.root = root
        self.maxBytes = maxBytes
        self.maxAge = maxAge
        prune()
    }

    /// Where this file goes. Two files with one name have two folders.
    func destination(_ file: Attachment) -> URL {
        let key = "\(client.credentials.siteURL.absoluteString)\n\(file.key)"
        let folder = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return root.appending(path: folder).appending(path: AttachmentRules.safeName(file.name))
    }

    /// The copy on disk, if it is there.
    func cached(_ file: Attachment) -> URL? {
        let url = destination(file)
        guard !isClosed, FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        // Used again, so it is not the first to go.
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.deletingLastPathComponent().path(percentEncoded: false))
        return url
    }

    /// The one way a sent file gets to disk. Throws `CancellationError` when cancelled or logged out.
    func url(for file: Attachment) async throws -> URL {
        if isClosed { throw CancellationError() }
        if let url = cached(file) {
            states[file.key] = nil
            return url
        }
        if let running = tasks[file.key] { return try await running.task.value }
        let id = UUID()
        let task = Task { try await fetch(file, id: id) }
        tasks[file.key] = (id, task)
        states[file.key] = .downloading(progress: 0, isShown: false)
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            if tasks[file.key]?.id == id, case .downloading(let progress, _) = states[file.key] {
                states[file.key] = .downloading(progress: progress, isShown: true)
            }
        }
        return try await task.value
    }

    private func fetch(_ file: Attachment, id: UUID) async throws -> URL {
        do {
            let temporary = try await client.download(file.path) { fraction in
                Task { @MainActor [weak self] in self?.progress(fraction, of: file.key, id: id) }
            }
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard !isClosed, tasks[file.key]?.id == id, !Task.isCancelled else { throw CancellationError() }
            let url = destination(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: temporary, to: url)
            tasks[file.key] = nil
            states[file.key] = nil
            prune(keeping: url.deletingLastPathComponent().lastPathComponent)
            return url
        } catch {
            // A cancelled or replaced download has nothing to say.
            if tasks[file.key]?.id == id {
                tasks[file.key] = nil
                states[file.key] = error is CancellationError ? nil : .failed(Self.reason(error))
            }
            throw error
        }
    }

    private func progress(_ fraction: Double, of key: String, id: UUID) {
        guard tasks[key]?.id == id, case .downloading(let old, let isShown) = states[key], fraction - old >= 0.01 else { return }
        states[key] = .downloading(progress: fraction, isShown: isShown)
    }

    static func reason(_ error: any Error) -> String {
        switch error as? RavenError {
        case .server(404, _): "This file is no longer on the site."
        // Frappe answers 403, not 404, for a private file that was deleted.
        case .server(403, _): "Deleted, or you don't have access."
        // Short enough for a card.
        case .offline: "Can't reach the site."
        default: error.userText
        }
    }

    #if DEBUG
    func setForChecks(_ state: State, for file: Attachment) { states[file.key] = state }
    #endif

    /// A problem after the download, such as a full disk, shows on the same card.
    func report(_ reason: String, for file: Attachment) { states[file.key] = .failed(reason) }

    func cancel(_ file: Attachment) {
        tasks.removeValue(forKey: file.key)?.task.cancel()
        states[file.key] = nil
    }

    /// Log out: every download stops and every copy goes.
    func clear() {
        isClosed = true
        tasks.values.forEach { $0.task.cancel() }
        tasks = [:]
        states = [:]
        try? FileManager.default.removeItem(at: root)
    }

    /// Removes copies that are old, then the longest unused ones while all of them are too big.
    func prune(keeping kept: String? = nil) {
        let manager = FileManager.default
        guard let folders = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        var entries = folders.map { folder -> (url: URL, date: Date, size: Int) in
            let date = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let files = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            let size = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
            return (folder, date, size)
        }.sorted { $0.date < $1.date }
        var total = entries.reduce(0) { $0 + $1.size }
        entries.removeAll { $0.url.lastPathComponent == kept }
        for entry in entries where entry.date < .now.addingTimeInterval(-maxAge) || total > maxBytes {
            try? manager.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}
