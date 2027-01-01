import Foundation
import Observation
import SwiftUI

/// Says when GitHub has a newer release. It downloads and installs nothing: its button opens the release's page.
@Observable
final class Updates {
    enum Answer: Equatable {
        case newer(String), current, failed
    }

    static let page = URL(string: "https://github.com/harshtandiya/raven_mac/releases/latest")!
    private static let api = URL(string: "https://api.github.com/repos/harshtandiya/raven_mac/releases/latest")!

    static let automaticKey = "checksForUpdates"
    private static let lastCheckKey = "lastUpdateCheck"
    private static let toldKey = "toldAboutVersion"

    /// What the main window's alert says. Nil when there is nothing to say.
    var answer: Answer?
    @ObservationIgnored private var isChecking = false
    @ObservationIgnored private var isAsked = false
    @ObservationIgnored private let installed: String
    @ObservationIgnored private let fetch: () async throws -> String

    init(
        installed: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0",
        fetch: @escaping () async throws -> String = Updates.latestTag
    ) {
        self.installed = installed
        self.fetch = fetch
    }

    /// For each time the app comes to the front. Asks once a day, and tells once about each version.
    func checkIfDue(now: Date = .now) async {
        let store = LocalSettings.store
        guard store.object(forKey: Self.automaticKey) as? Bool ?? true else { return }
        // A date in the future comes from a clock that was wrong.
        if let last = store.object(forKey: Self.lastCheckKey) as? Date, last <= now, now.timeIntervalSince(last) < 86_400 { return }
        await check(isAsked: false, now: now)
    }

    /// `isAsked`: someone chose the menu item, and gets an answer in any case.
    func check(isAsked: Bool, now: Date = .now) async {
        if isAsked { self.isAsked = true }
        guard !isChecking else { return }
        isChecking = true
        defer { (isChecking, self.isAsked) = (false, false) }
        let store = LocalSettings.store
        let found: Answer
        do {
            let tag = try await fetch()
            found = Self.version(tag).map { Self.isNewer($0, than: installed) ? .newer($0) : .current } ?? .failed
            store.set(now, forKey: Self.lastCheckKey)
        } catch {
            found = .failed
            // Without a network, the next time the app comes to the front is soon enough.
            if !(error is URLError) { store.set(now, forKey: Self.lastCheckKey) }
        }
        if case .newer(let version) = found {
            guard self.isAsked || store.string(forKey: Self.toldKey) != version else { return }
            store.set(version, forKey: Self.toldKey)
        } else if !self.isAsked {
            return
        }
        answer = found
    }

    /// "v0.2.0" as "0.2.0". Nil for a tag of another form, which is never shown.
    static func version(_ tag: String) -> String? {
        tag.wholeMatch(of: /v?([0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6})/).map { String($0.1) }
    }

    static func isNewer(_ version: String, than installed: String) -> Bool {
        version.compare(installed, options: .numeric) == .orderedDescending
    }

    private struct Refused: Error {}

    /// The newest release that is not a draft or a pre-release. Sends no cookies and nothing about the login.
    private static func latestTag() async throws -> String {
        struct Release: Decodable { var tag_name: String }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: api)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Refused() }
        return try JSONDecoder().decode(Release.self, from: data).tag_name
    }
}

extension View {
    /// The answer, as an alert on this window.
    func updateAlert(_ updates: Updates) -> some View {
        let title = switch updates.answer {
        case .newer(let version): "Raven \(version) is available."
        case .current: "You have the newest version."
        case .failed, nil: "Couldn't check for updates."
        }
        return alert(title, isPresented: Binding { updates.answer != nil } set: { if !$0 { updates.answer = nil } },
                     presenting: updates.answer) { answer in
            if answer == .current {
                Button("OK") {}
            } else {
                Link("Open Download Page", destination: Updates.page)
                Button("Later", role: .cancel) {}
            }
        } message: { answer in
            switch answer {
            case .newer: Text("Download it, quit Raven, and replace the app in your Applications folder.")
            case .current: EmptyView()
            case .failed: Text("Check your connection, or look at the download page.")
            }
        }
    }
}
