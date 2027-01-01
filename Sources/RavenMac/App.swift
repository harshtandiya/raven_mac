import RavenKit
import SwiftUI

/// Set in a test run, which only a debug build has. It leaves the Keychain, preferences and notifications alone.
var isTestRun = false
var testLogin: Credentials?

@main
enum Main {
    static func main() {
        #if DEBUG
        DebugRun.start()
        #endif
        RavenMacApp.main()
    }
}

struct RavenMacApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Raven", id: "main") {
            RootView(model: delegate.model)
        }
        // No title and no bar of its own, only the toolbar strip. The cards start under that.
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 1180, height: 740)
        .defaultLaunchBehavior(.presented)
        .commands { AppCommands(model: delegate.model) }

        Settings { SettingsView(model: delegate.model) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) { model.start() }

    func application(_ application: NSApplication, open urls: [URL]) { urls.forEach(model.openURL) }

    func applicationDidBecomeActive(_ notification: Notification) {
        #if !DEBUG
        Task { await model.updates.checkIfDue() }
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { model.openMainWindow() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let count = model.session?.unsentCount, count > 0 else { return quit(sender) }
        let alert = NSAlert()
        alert.messageText = count == 1 ? "A message has not been sent yet." : "\(count) messages have not been sent yet."
        alert.informativeText = "If you quit now, you lose what has not been sent."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : quit(sender)
    }

    /// Tells the site that I left, if it thinks I am here, and waits a moment for that.
    private func quit(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let session = model.session, session.reportedActive else { return .terminateNow }
        Task {
            await session.leavePresenceBeforeQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                model.openMainWindow()
                Task { await model.updates.check(isAsked: true) }
            }
        }
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .help) {}
        CommandGroup(after: .textEditing) {
            Group {
                Button("Find…") {
                    model.openMainWindow()
                    model.session?.focusSearchField()
                }
                .keyboardShortcut("f")
                Button("Find in Conversation…") {
                    model.openMainWindow()
                    model.session?.searchInCurrentConversation()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            }
            .disabled(model.session == nil)
        }
        CommandMenu("Go") {
            Group {
                Button("Search or Go To…") {
                    model.openMainWindow()
                    model.session?.focusSearchField()
                }
                .keyboardShortcut("k")
                Divider()
                area(.directMessages, "DMs", "1")
                area(.threads, "Threads", "2")
                area(.notifications, "Notifications", "3")
                area(.saved, "Saved", "4")
                let workspaces = model.session?.workspaceList ?? []
                ForEach(Array(workspaces.prefix(5).enumerated()), id: \.element.id) { index, workspace in
                    area(.workspace(workspace.id), workspace.name, Character("\(index + 5)"))
                }
                Divider()
                Button("Previous Conversation") { model.session?.selectNeighbor(-1) }
                    .keyboardShortcut(.upArrow, modifiers: .option)
                Button("Next Conversation") { model.session?.selectNeighbor(1) }
                    .keyboardShortcut(.downArrow, modifiers: .option)
                Divider()
                Button("Open in Browser") { model.session?.openInBrowser() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
            }
            .disabled(model.session == nil)
            Button("Close Thread") { model.session?.closeThread() }
                .keyboardShortcut("[")
                .disabled(model.session?.thread == nil || model.session?.selectedID == nil)
        }
    }

    private func area(_ area: Area, _ title: String, _ key: Character) -> some View {
        Button(title) {
            model.openMainWindow()
            model.session?.show(area)
        }
        .keyboardShortcut(KeyEquivalent(key))
    }
}

/// The main window.
struct RootView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        content
            .frame(minWidth: MainView.minimumWidth, minHeight: 420)
            .updateAlert(model.updates)
            .onAppear { model.openMainWindow = { openWindow(id: "main") } }
            .onChange(of: appearsActive && model.session != nil, initial: true) { model.session?.isWindowActive = appearsActive }
            .onDisappear { model.session?.isWindowActive = false }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .connecting:
            ProgressView("Connecting…").controlSize(.small)
        case .loggedOut(let message):
            LoginView(
                message: message, previous: model.rejectedLogin, logIn: model.logIn, step: model.browserStep,
                continueInBrowser: model.logInInBrowser, openAgain: model.openLoginPage, cancel: model.cancelBrowserLogin)
        case .failed(let message, let credentials):
            ContentUnavailableView {
                Label("Can't Connect", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { Task { await model.connect(credentials) } }
                    .buttonStyle(.borderedProminent)
                Button("Log Out") { model.logOut() }
            }
        case .ready(let session):
            MainView(session: session)
        }
    }
}

/// `@State` for view files. In the macOS 27 SDK `@State` is a macro whose plugin comes only with Xcode;
/// this name reaches the property wrapper, which the Command Line Tools can build.
typealias ViewState = SwiftUI.State
