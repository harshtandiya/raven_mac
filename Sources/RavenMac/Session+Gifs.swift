import Observation
import RavenKit

/// A picked GIF that waits in the draft, and the search that found it.
struct StagedGif: Equatable {
    var gif: KlipyGif
    var query: String
}

/// GIFs of one login: whether the site has them on, and what the picker remembers. In memory only.
@Observable
final class GifState {
    /// Nil until the site has named a key. Without one there is no GIF button.
    var klipy: KlipyClient?
    /// The conversation whose composer shows the picker. The menu bar opens it too.
    var pickerID: String?
    /// The site's page came, with a key or without.
    @ObservationIgnored var isAnswered = false
    @ObservationIgnored var fetch: Task<Void, Never>?
    /// The first trending page, shared by every picker.
    @ObservationIgnored var trending: (page: KlipyPage, at: ContinuousClock.Instant)?
}

extension Session {
    /// An edit changes the text of a message and nothing else.
    func offersGifs(in id: String) -> Bool { gifs.klipy != nil && edits[id] == nil && !mustJoin(id) }

    /// The web app's page, for the GIF key and the recap switch. Once per login. A page that did not come is asked for again after a reconnect.
    func fetchGifConfig() {
        guard !isStopped, !gifs.isAnswered, gifs.fetch == nil else { return }
        gifs.fetch = Task(priority: .low) {
            defer { gifs.fetch = nil }
            do {
                let boot = try await client.webBoot()
                guard !isStopped else { return }
                gifs.isAnswered = true
                gifs.klipy = boot?.klipy.map { KlipyClient($0) }
                siteShowsRecap = boot?.showsYearRecap == true
            } catch {
                // Silent: without an answer there are no GIFs, and nothing else changes.
            }
        }
    }

    func stageGif(_ gif: KlipyGif, query: String, in id: String) {
        guard offersGifs(in: id) else { return }
        drafts[id, default: Draft()].gif = StagedGif(gif: gif, query: query)
        focusComposer(id)
    }

    func removeStagedGif(in id: String) {
        drafts[id]?.gif = nil
        if drafts[id]?.hasNoContent == true { drafts[id] = nil }
    }

    /// The text, and below it the GIF, in one message.
    static func messageHTML(_ text: String, mentions: [Mention], gif: StagedGif?) -> String {
        (text.isEmpty ? "" : MessageHTML.compose(text, mentions: mentions)) + (gif?.gif.html ?? "")
    }

    /// What the row says until the server has its own words, which are these.
    static func plainText(_ text: String, gif: StagedGif?) -> String {
        text.isEmpty && gif != nil ? "Sent a GIF" : text
    }

    func registerShare(of staged: StagedGif?) {
        guard let staged, let klipy = gifs.klipy else { return }
        Task(priority: .low) { await klipy.share(staged.gif.slug, query: staged.query) }
    }

    func stopGifs() {
        gifs.fetch?.cancel()
        gifs.klipy = nil
        gifs.trending = nil
        gifs.pickerID = nil
    }
}
