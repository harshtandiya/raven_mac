import AppKit
import RavenKit

extension Message {
    /// The single raw link eligible for a preview card (matching web `MessageLinkPreview`).
    /// Falls back to parsing `<a href>` outside code when an endpoint omitted `links` (e.g. `get_all_threads`).
    func previewLink(siteURL: URL? = nil) -> String? {
        guard !hideLinkPreview, kind != .system, kind != .location else { return nil }
        return firstPreviewableLink(siteURL: siteURL)
    }

    /// The first previewable link even when `hideLinkPreview` is set (for Show/Remove Preview and Copy Link).
    func firstPreviewableLink(siteURL: URL? = nil) -> String? {
        guard kind != .system, kind != .location else { return nil }
        let source = links ?? LinkPreview.extractLinks(from: html)
        guard let first = LinkPreview.firstLink(in: source),
              LinkPreview.isSafePreviewLink(first, siteURL: siteURL)
        else { return nil }
        return first
    }
}

extension Session {
    /// Debounce before sending one batched `get_previews` call. Matches the web app's 80 ms window.
    static let previewBatchDelay: Duration = .milliseconds(80)

    /// Seeds previews from a `MessagePage` side-car (`get_messages`, `get_older_messages`).
    /// Never lets `nil` overwrite a fetched preview already in memory.
    func seedPreviews(_ entries: [String: LinkPreview?]) {
        guard !entries.isEmpty else { return }
        var next = linkPreviews
        var changed = false
        for (raw, preview) in entries {
            if let existing = next[raw], existing != nil, preview == nil { continue }
            pendingPreviewURLs.remove(raw)
            if let preview {
                failedPreviewURLs.remove(raw)
                previewByNormalized[preview.url, default: []].insert(raw)
            }
            if next[raw] != .some(preview) {
                next[raw] = .some(preview)
                changed = true
            }
        }
        if changed { linkPreviews = next }
    }

    /// Queues preview lookups for any previewable raw links not yet known, queued, in flight, or failed.
    func requestPreviews(for messages: [Message]) {
        guard !isStopped else { return }
        var added = false
        for message in messages {
            guard let raw = message.previewLink(siteURL: credentials.siteURL) else { continue }
            if linkPreviews.keys.contains(raw) || pendingPreviewURLs.contains(raw)
                || inFlightPreviewURLs.contains(raw) || failedPreviewURLs.contains(raw) {
                continue
            }
            pendingPreviewURLs.insert(raw)
            added = true
        }
        if added { schedulePreviewFlush() }
    }

    /// Handles `link_previews_updated`: patches known raw URLs matched by normalized address,
    /// and re-asks `get_previews` once for raw links in this channel that have no fetched preview yet.
    func applyPreviewsUpdated(channelID: String, previews: [LinkPreview]) {
        var next = linkPreviews
        var changed = false
        for preview in previews where preview.isDisplayable {
            guard let raws = previewByNormalized[preview.url] else { continue }
            for raw in raws {
                if next[raw] != .some(preview) {
                    next[raw] = .some(preview)
                    changed = true
                }
            }
        }
        if changed { linkPreviews = next }

        var candidates = windows[channelID]?.items.map(\.message) ?? []
        if let root = thread?.root, root.channelID == channelID {
            candidates.append(root)
        }
        var requeued = false
        for message in candidates {
            guard let raw = message.previewLink(siteURL: credentials.siteURL) else { continue }
            if let existing = linkPreviews[raw], existing?.isDisplayable == true { continue }
            if inFlightPreviewURLs.contains(raw) {
                staleInFlightPreviewURLs.insert(raw)
                continue
            }
            failedPreviewURLs.remove(raw)
            linkPreviews.removeValue(forKey: raw)
            pendingPreviewURLs.insert(raw)
            requeued = true
        }
        if requeued { schedulePreviewFlush() }
    }

    /// Sender-only toggle for hiding/showing a message's link preview for everyone.
    /// If another toggle arrives while one is in flight, it runs right after instead of being dropped.
    func setLinkPreviewHidden(_ hidden: Bool, on message: Message) {
        guard message.authorID == me.id else { return }
        let key = "preview:\(message.id)"
        let previous = message.hideLinkPreview
        updateHideLinkPreview(hidden, on: message.id, in: message.channelID)
        pendingPreviewHide[message.id] = hidden
        guard busyIDs.insert(key).inserted else { return }
        Task {
            defer { busyIDs.remove(key) }
            var lastKnown = previous
            while let next = pendingPreviewHide.removeValue(forKey: message.id) {
                do {
                    try await client.setLinkPreviewHidden(next, on: message.id)
                    guard !isStopped else { return }
                    lastKnown = next
                    if !next { requestPreviews(for: [message]) }
                } catch {
                    guard !isStopped else { return }
                    if pendingPreviewHide[message.id] == nil {
                        updateHideLinkPreview(lastKnown, on: message.id, in: message.channelID)
                    }
                    show(notice: "Couldn't update the link preview. \(error.userText)")
                }
            }
        }
    }

    private func updateHideLinkPreview(_ hidden: Bool, on messageID: String, in channelID: String) {
        setWindowLinkPreviewHidden(hidden, on: messageID, in: channelID)
        if thread?.root?.id == messageID {
            thread?.root?.hideLinkPreview = hidden
        }
    }

    private func schedulePreviewFlush() {
        guard !isStopped, !hasTimer("previews"), !pendingPreviewURLs.isEmpty else { return }
        later("previews", after: Self.previewBatchDelay) { self.flushPreviews() }
    }

    func flushPreviews() {
        guard !isStopped, !pendingPreviewURLs.isEmpty else { return }
        let batch = Array(pendingPreviewURLs.prefix(RavenClient.maxPreviewBatch))
        for url in batch {
            pendingPreviewURLs.remove(url)
            inFlightPreviewURLs.insert(url)
        }
        Task {
            defer {
                for url in batch { inFlightPreviewURLs.remove(url) }
                if !pendingPreviewURLs.isEmpty { schedulePreviewFlush() }
            }
            do {
                let result = try await client.linkPreviews(for: batch)
                guard !isStopped else { return }
                var next = linkPreviews
                var changed = false
                for url in batch {
                    let preview = result[url] ?? nil
                    let wasStale = staleInFlightPreviewURLs.remove(url) != nil
                    if wasStale, preview?.isDisplayable != true {
                        // Event arrived while this older request was running; ask once more.
                        failedPreviewURLs.remove(url)
                        next.removeValue(forKey: url)
                        pendingPreviewURLs.insert(url)
                        changed = true
                        continue
                    }
                    if let preview {
                        failedPreviewURLs.remove(url)
                        previewByNormalized[preview.url, default: []].insert(url)
                    }
                    if next[url] != .some(preview) {
                        next[url] = .some(preview)
                        changed = true
                    }
                }
                if changed { linkPreviews = next }
            } catch {
                // Do not retry a failing batch in a tight loop; cleared on reconnect or link_previews_updated.
                guard !isStopped else { return }
                for url in batch {
                    if staleInFlightPreviewURLs.remove(url) != nil {
                        pendingPreviewURLs.insert(url)
                    } else {
                        failedPreviewURLs.insert(url)
                    }
                }
            }
        }
    }

    #if DEBUG
    func setPreviewForChecks(_ preview: LinkPreview?, for rawURL: String) {
        if let preview { previewByNormalized[preview.url, default: []].insert(rawURL) }
        linkPreviews[rawURL] = .some(preview)
    }
    var pendingPreviewCountForChecks: Int { pendingPreviewURLs.count }
    var failedPreviewURLsForChecks: Set<String> { failedPreviewURLs }
    #endif
}
