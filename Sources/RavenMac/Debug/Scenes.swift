#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// A named state of the app, drawn off screen with made-up data. `scripts/ui.sh` draws them by name,
/// the self-test draws them all.
struct UIScene {
    /// A window with the scene in it, ready to be captured.
    struct Stage {
        var window: NSWindow
        var host: NSView
        var session: Session?
        var end: () -> Void
    }

    let name: String
    let note: String
    var size = CGSize(width: 1180, height: 740)
    let make: (CGSize, NSAppearance.Name) async -> Stage?

    static func named(_ name: String) -> UIScene? { all.first { $0.name == name } }

    static let all: [UIScene] = [
        app("channel", "a channel, no thread") { session, _, _ in session.go(to: "general") },
        app("channel-thread", "a channel with a thread open") { session, root, _ in
            session.go(to: "general")
            session.openThread(root)
        },
        app("narrow-thread", "a thread in a small window", size: CGSize(width: 880, height: 600)) { session, root, _ in
            session.go(to: "general")
            session.openThread(root)
        },
        app("dms", "direct messages") { session, _, _ in session.go(to: "dm1") },
        app("threads", "the threads area with one open") { session, _, threads in
            session.show(.threads)
            session.threadList.seed(threads)
            session.openFromList(threads[0])
        },
        app("notifications", "the notifications area") { session, _, _ in
            session.go(to: "general")
            session.show(.notifications)
            session.notificationList.seed(SelfTest.sampleNotifications())
        },
        app("saved", "saved messages") { session, root, threads in
            session.go(to: "general")
            session.show(.saved)
            session.savedList.seed([SavedItem(message: root), SavedItem(message: threads[1].root)])
        },
        app("empty", "an area with nothing in it") { session, _, _ in
            session.go(to: "general")
            session.show(.notifications)
            session.notificationList.seed([])
        },
        // Nothing answers, so the list fails to load and column 3 stays empty.
        app("failed", "a list that did not load", size: CGSize(width: 880, height: 600)) { session, _, _ in
            session.show(.saved)
        },
        app("long-names", "a very long channel and workspace name") { session, _, _ in
            session.workspaces = [session.workspaces[2], session.workspaces[0]]
            session.channels["general"]?.name = "launch-planning-for-the-very-big-release-of-next-year"
            session.channels["general"]?.workspace = "long"
            session.go(to: "general")
        },
        app("non-latin", "names and text that are not Latin") { session, _, _ in
            session.channels["general"]?.name = "डिज़ाइन-समीक्षा"
            session.channels["general"]?.workspace = "design-hi"
            session.workspaces = [session.workspaces[3], session.workspaces[0]]
            session.go(to: "dm4")
            session.seed([SelfTest.message(1, by: "u4", "प्रिया: ठीक है, भेज दीजिए। 明日また話しましょう 👋")].map {
                var message = $0
                message.channelID = "dm4"
                return message
            }, in: "dm4")
        },
        app("one-workspace", "a person with one workspace") { session, _, _ in
            session.workspaces = [session.workspaces[0]]
            session.joinableWorkspaces = []
            session.go(to: "general")
        },
        app("no-server", "live updates are off") { session, _, _ in
            session.go(to: "general")
            session.handle(.unreachable(address: "raven-mac.localhost:9018"))
        },
        app("focused-list", "the keyboard is in column 2", focus: 2) { session, _, _ in session.go(to: "dm1") },
        app("focused-areas", "the keyboard is in column 1", focus: 1) { session, _, _ in session.go(to: "dm1") },

        view("login", "the login form", width: 640, height: 560) { LoginView(message: nil) { _ in } },
        view("login-error", "login after a rejected key", width: 640, height: 560) {
            LoginView(message: "The site no longer accepts your key. Please log in again.") { _ in }
        },
        view("sidebar", "column 2 alone", width: 252, height: 480) {
            ListColumn(session: SelfTest.syntheticSession(), isUnderTitleBar: true)
        },
        view("switcher", "⌘K", width: 540, height: 480) { AnyView(QuickSwitcher(session: SelfTest.syntheticSession()).padding(40)) },
        view("switcher-query", "⌘K with a search", width: 540, height: 200) {
            AnyView(QuickSwitcher(session: SelfTest.syntheticSession(), query: "des").padding(40))
        },
        view("more-workspaces", "workspaces that can be joined", width: 280, height: 58) {
            JoinableList(session: SelfTest.filledSession().0) {}
        },
        view("composer-empty", "an empty composer", width: 560, height: 70) {
            ComposerView(session: SelfTest.syntheticSession(), channelID: "general")
        },
        view("composer-reply", "a composer with a reply and two lines", width: 560, height: 160) {
            let session = SelfTest.syntheticSession()
            session.drafts["general"] = .init(
                text: "First line\nA second line that is long enough to wrap around when the window is not very wide at all, नमस्ते दुनिया",
                replyTo: SelfTest.message(1, by: "u1", "Which database should we use for the search index?"))
            return ComposerView(session: session, channelID: "general")
        },
        view("status-bar", "an action that failed", width: 560, height: 40) {
            let session = SelfTest.syntheticSession()
            session.show(notice: "Couldn't react. Can't reach the site.")
            return StatusBar(session: session)
        },
        view("status-bar-no-server", "no live server", width: 560, height: 40) {
            let session = SelfTest.syntheticSession()
            session.handle(.unreachable(address: "raven-mac.localhost:9018"))
            return StatusBar(session: session)
        },
    ]

    /// The whole window, over a session with something in every list.
    private static func app(
        _ name: String, _ note: String, size: CGSize = CGSize(width: 1180, height: 740), focus: Int? = nil,
        _ prepare: @escaping (Session, Message, [ThreadItem]) -> Void
    ) -> UIScene {
        UIScene(name: name, note: note, size: size) { size, appearance in
            let (session, root, threads) = SelfTest.filledSession()
            // Into the cache, as if the site had sent it.
            _ = await AvatarCache.image(at: "/files/selftest-logo.png") { _ in SelfTest.logo() }
            prepare(session, root, threads)
            // Nothing stored: a width that was dragged, or that a check left, must not change the picture.
            guard let (window, host) = SelfTest.realWindow(
                session, width: size.width, height: size.height, appearance: appearance,
                store: UserDefaults(suiteName: "local.raven-mac.scenes")!)
            else { return nil }
            SelfTest.lookKey(window)
            try? await Task.sleep(for: .milliseconds(900))
            if let focus { await SelfTest.focus(column: focus, of: window, host) }
            return Stage(window: window, host: host, session: session) {
                window.orderOut(nil)
                window.contentView = nil
                session.stop()
            }
        }
    }

    /// One view on a plain background.
    private static func view<Content: View>(
        _ name: String, _ note: String, width: CGFloat, height: CGFloat, _ content: @escaping @MainActor () -> Content
    ) -> UIScene {
        UIScene(name: name, note: note, size: CGSize(width: width, height: height)) { size, appearance in
            let window = SelfTest.offscreenWindow(content(), width: size.width, height: size.height, appearance: appearance)
            // Lists fill their rows on the next turns of the run loop.
            try? await Task.sleep(for: .milliseconds(150))
            guard let host = window.contentView else { return nil }
            return Stage(window: window, host: host, session: nil) { window.contentView = nil }
        }
    }

    /// The picture of what is on the stage, glass and vibrancy included when the window server may be asked.
    static func picture(_ stage: Stage) async -> NSBitmapImageRep? {
        // The window server can hand out a window it has not finished: still small, or with the sidebar's glass missing.
        // So take pictures until the window is all there and two in a row are the same.
        if stage.window.isVisible {
            let width = Int(stage.window.frame.width * stage.window.backingScaleFactor)
            var last: (bitmap: NSBitmapImageRep, data: Data)?
            for _ in 0..<20 {
                guard let bitmap = SelfTest.capture(stage.window), let data = bitmap.cgImage?.dataProvider?.data as Data? else { break }
                let isWhole = bitmap.pixelsWide == width
                    && (bitmap.colorAt(x: bitmap.pixelsWide / 20, y: bitmap.pixelsHigh / 2)?.alphaComponent ?? 0) > 0.9
                if isWhole, data == last?.data { return bitmap }
                last = isWhole ? (bitmap, data) : nil
                try? await Task.sleep(for: .milliseconds(100))
            }
            // Something on it moves, like a spinner: the last whole picture will do.
            if let last { return last.bitmap }
        }
        guard let view = stage.window.isVisible ? stage.host.superview : stage.host else { return nil }
        return SelfTest.bitmap(of: view)
    }
}
#endif
