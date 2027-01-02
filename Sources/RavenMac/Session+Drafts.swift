import Foundation
import RavenKit

/// What is typed and not sent, kept on this Mac by account so that quitting does not lose it. Text, mentions, the
/// message replied to and a GIF; staged files are not kept.
private struct StoredDraft: Codable {
    struct Reply: Codable {
        var id, channelID, authorID, kind, text, createdAt: String
    }

    var text: String
    var mentions: [Mention]
    var reply: Reply?
    var gif: KlipyGif?
    var gifQuery: String?

    init(_ draft: Session.Draft) {
        text = draft.text
        mentions = draft.mentions
        reply = draft.replyTo.map {
            Reply(id: $0.id, channelID: $0.channelID, authorID: $0.authorID, kind: $0.kind.rawValue,
                  text: $0.plainText, createdAt: $0.createdAt)
        }
        gif = draft.gif?.gif
        gifQuery = draft.gif?.query
    }

    var draft: Session.Draft {
        let length = (text as NSString).length
        return Session.Draft(
            text: text,
            replyTo: reply.map {
                Message(id: $0.id, channelID: $0.channelID, authorID: $0.authorID, kind: Message.Kind(rawValue: $0.kind) ?? .unknown,
                        plainText: $0.text, createdAt: $0.createdAt)
            },
            // One that does not fit the text would break the composer.
            mentions: mentions.filter {
                $0.range.location >= 0 && $0.range.length >= 0 && $0.range.location <= length - $0.range.length
                    && (text as NSString).substring(with: $0.range) == $0.displayText
            },
            gif: gif.map { StagedGif(gif: $0, query: gifQuery ?? "") })
    }
}

extension Session {
    static let draftsKey = "drafts"

    private static var storedDrafts: [String: Data] {
        LocalSettings.store.dictionary(forKey: draftsKey) as? [String: Data] ?? [:]
    }

    /// Before the first conversation shows. What cannot be read gives no drafts.
    func restoreDrafts() {
        if let data = Self.storedDrafts[accountKey],
           let stored = try? JSONDecoder().decode([String: StoredDraft].self, from: data) {
            drafts = stored.mapValues(\.draft)
        }
        keepsDrafts = true
    }

    /// After a pause, not with each key.
    func saveDraftsSoon() {
        if keepsDrafts { later("drafts", after: .seconds(1)) { self.saveDrafts() } }
    }

    func saveDrafts() {
        guard keepsDrafts, !isStopped else { return }
        cancelTimer("drafts")
        // While a message is edited this is the draft under it.
        let kept = unsentDrafts.compactMapValues { draft in
            draft.text.allSatisfy(\.isWhitespace) && draft.replyTo == nil && draft.gif == nil ? nil : StoredDraft(draft)
        }
        var all = Self.storedDrafts
        all[accountKey] = kept.isEmpty ? nil : try? JSONEncoder().encode(kept)
        if all != Self.storedDrafts { LocalSettings.store.set(all, forKey: Self.draftsKey) }
    }
}
