import AppKit
import RavenKit

/// Every build of this app takes the redirect address, and macOS gives a login callback to whichever it likes.
/// One that a copy does not wait for goes on to the others that run.
enum OtherCopies {
    struct Running {
        var bundleID: String?
        var bundleURL: URL?
        var processID: pid_t
    }

    /// The app, and what it was called before 0.2, which the dev app still is.
    private static let families = ["github.harshtandiya.frappe-raven", "local.raven-mac"]

    /// Where `url` goes: the copies that run and take it, except this one. Nowhere if it was passed on before, which
    /// is how it comes back when no copy waits for it.
    static func recipients(of url: URL, passedOn: URL?, claiming: [URL], running: [Running], me: pid_t) -> [URL] {
        guard url.scheme?.lowercased() == OAuth.scheme, url != passedOn else { return [] }
        let claiming = Set(claiming.map { $0.resolvingSymlinksInPath().path })
        return running.compactMap { app in
            // Our own identifiers only: any app may claim the scheme.
            guard app.processID != me, let id = app.bundleID,
                  families.contains(where: { id == $0 || id.hasPrefix($0 + ".") }),
                  let bundle = app.bundleURL, claiming.contains(bundle.resolvingSymlinksInPath().path)
            else { return nil }
            return bundle
        }
    }

    static func recipients(of url: URL, passedOn: URL?) -> [URL] {
        recipients(
            of: url, passedOn: passedOn, claiming: NSWorkspace.shared.urlsForApplications(toOpen: url),
            running: NSWorkspace.shared.runningApplications.map {
                Running(bundleID: $0.bundleIdentifier, bundleURL: $0.bundleURL, processID: $0.processIdentifier)
            },
            me: ProcessInfo.processInfo.processIdentifier)
    }
}
