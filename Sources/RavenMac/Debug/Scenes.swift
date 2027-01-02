#if DEBUG
import AppKit
import RavenKit
import ServiceManagement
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
        app("unread", "the Unread group, with the open channel read and still in it") { session, _, _ in
            for (name, isMuted) in [("bugs", false), ("marketing", false), ("releases", false), ("support", true)] {
                session.channels[name] = Channel(
                    id: name, name: name, workspace: "Acme", isMuted: isMuted, lastMessageAt: "2026-12-31 09:30:00")
            }
            session.pinnedIDs = ["general", "bugs"]
            session.unread["releases"] = 4
            session.mentions["support"] = ["y"]
            var news = SelfTest.message(1, by: "u1", "Version 2.4 is out.")
            news.channelID = "releases"
            session.seed([news], in: "releases")
            session.go(to: "releases")
            session.markAsRead("releases")
        },
        app("channel-thread", "a channel with a thread open") { session, root, _ in
            session.go(to: "general")
            session.openThread(root)
        },
        app("new-thread", "a thread still to be made, with a few typed words") { session, _, _ in
            session.go(to: "general")
            guard let root = session.items(in: "general").last?.message else { return }
            session.replyInThread(on: root)
            session.drafts[root.id] = .init(text: "Which numbers do you mean? ")
        },
        app("typing", "people type in a channel and in its thread") { session, root, _ in
            session.go(to: "general")
            session.openThread(root)
            session.handle(.typersChanged(channelID: "general", userIDs: ["u1", "u2", "u3", "u4"]))
            session.handle(.typersChanged(channelID: root.id, userIDs: ["u0", "u1"]))
        },
        app("narrow-thread", "a thread in a small window", size: CGSize(width: MainView.minimumWidth, height: 600)) { session, root, _ in
            session.go(to: "general")
            session.openThread(root)
        },
        app("toolbar-theirs", "the hover toolbar over another's message", hovering: ["general-1"]) { session, _, _ in
            session.go(to: "general")
        },
        app("toolbar-mine", "the hover toolbar over my message", hovering: ["general-3"]) { session, _, _ in
            session.go(to: "general")
        },
        app("toolbar-narrow", "both toolbars in the narrowest window", size: CGSize(width: MainView.minimumWidth, height: 600),
            hovering: ["general-3", "general-2-10"]
        ) { session, root, _ in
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
        app("notifications-unread-none", "Notifications filtered to unread mentions, and there are none") { session, _, _ in
            session.go(to: "general")
            session.show(.notifications)
            session.notificationFilter = .mention
            session.notificationUnreadOnly = true
            session.filteredNotificationList.seed([])
        },
        app("later-saved", "Later: saved messages") { session, root, threads in
            session.go(to: "general")
            session.show(.saved)
            session.savedList.seed([SavedItem(message: root), SavedItem(message: threads[1].root)])
        },
        app("search-hint", "search with empty field hint") { session, _, _ in
            session.go(to: "general")
            session.show(.search)
        },
        app("search-results", "search results with marked hits") { session, _, _ in
            session.go(to: "general")
            session.show(.search)
            session.searchText = "index"
            session.searchLoader.setForChecks(query: SearchQuery(text: "index"), rows: [
                SearchResult(id: "sr1", messageID: "m1", channelID: "general", authorID: "u1", createdAt: "2026-12-31 10:15:00.000000", snippet: "Should we rebuild the search <mark>index</mark> after the migration runs tonight?", isHighlighted: true),
                SearchResult(id: "sr2", messageID: "m2", channelID: "dm1", isDirectMessage: true, authorID: "u1", createdAt: "2026-12-31 09:40:00.000000", snippet: "The <mark>index</mark> latency looks great in testing, <b>x</b> &lt; <mark>fast</mark>.", isHighlighted: true),
                SearchResult(id: "sr3", messageID: "m3", channelID: "t1", parentChannelID: "general", isThreadMessage: true, authorID: "u2", createdAt: "2026-12-30 18:20:00.000000", snippet: "Confirmed: <mark>index</mark> queue runs every 5 minutes on Frappe 17.", isHighlighted: true),
            ])
            session.openedRow = "sr1"
        },
        app("search-non-latin", "search with Hindi, Japanese, emoji and long text") { session, _, _ in
            session.go(to: "general")
            session.show(.search)
            session.searchText = "डिज़ाइन"
            session.searchLoader.setForChecks(query: SearchQuery(text: "डिज़ाइन"), rows: [
                SearchResult(id: "sn1", messageID: "m1", channelID: "general", authorID: "u4", createdAt: "2026-12-31 10:15:00.000000", snippet: "प्रिया: नया <mark>डिज़ाइन</mark> तैयार है, कृपया देखकर बताइए। 明日また話しましょう 👋", isHighlighted: true),
                SearchResult(id: "sn2", messageID: "m2", channelID: "design", authorID: "u1", createdAt: "2026-12-30 14:00:00.000000", snippet: "Very long message about <mark>डिज़ाइन</mark> tokens and typography across narrow columns that wraps onto two lines neatly.", isHighlighted: true),
            ])
        },
        app("search-narrow", "search in a narrow window", size: CGSize(width: MainView.minimumWidth, height: 600)) { session, _, _ in
            session.go(to: "general")
            session.show(.search)
            session.searchText = "index"
            session.searchAuthorID = "u4"
            session.searchChannelID = "general"
            session.searchLoader.setForChecks(query: SearchQuery(text: "index", authorID: "u4", channelID: "general"), rows: [
                SearchResult(id: "snw1", messageID: "m1", channelID: "general", authorID: "u1", createdAt: "2026-12-31 10:15:00.000000", snippet: "The <mark>index</mark> is updated right away on edits and queued on new messages.", isHighlighted: true),
            ])
        },
        app("search-filters", "search with active filter tokens") { session, _, _ in
            session.go(to: "general")
            session.show(.search)
            session.searchText = "spec"
            session.searchKind = .files
            session.searchAuthorID = "u1"
            session.searchChannelID = "general"
            session.searchLoader.setForChecks(query: SearchQuery(text: "spec", kind: .files, authorID: "u1", channelID: "general"), rows: [
                SearchResult(id: "sf1", messageID: "f1", channelID: "general", authorID: "u1", createdAt: "2026-12-31 10:00:00.000000", kind: .files, messageType: .file, fileName: "search-spec-v2.pdf", fileType: "PDF", fileSize: 245_760),
                SearchResult(id: "sf2", messageID: "f2", channelID: "general", authorID: "u1", createdAt: "2026-12-30 16:00:00.000000", kind: .files, messageType: .image, fileName: "mockup-dark.png", fileType: "PNG", fileSize: 812_000),
            ])
        },
        app("search-empty", "search with no hits") { session, _, _ in
            session.go(to: "general")
            session.show(.search)
            session.searchText = "zzzznonexistent"
            session.searchLoader.setForChecks(query: SearchQuery(text: "zzzznonexistent"), rows: [])
        },
        app("search-error", "search that failed") { session, _, _ in
            session.go(to: "general")
            session.show(.search)
            session.searchText = "index"
            session.searchLoader.setForChecks(query: SearchQuery(text: "index"), rows: [], error: "Search is still being set up on this site. Try again in a few minutes.")
        },
        app("empty", "an area with nothing in it") { session, _, _ in
            session.go(to: "general")
            session.show(.notifications)
            session.notificationList.seed([])
        },
        // Nothing answers, so the list fails to load and column 3 stays empty.
        app("failed", "a list that did not load", size: CGSize(width: MainView.minimumWidth, height: 600)) { session, _, _ in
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
        app("rail-many", "more workspaces than the rail holds, scrolled halfway",
            size: CGSize(width: MainView.minimumWidth, height: 420), scrolledTo: 8
        ) { session, _, _ in
            session.workspaces += (1...5).map { Workspace(id: "w\($0)", name: "Quality Assurance and Release \($0)") }
            session.channels["general"]?.workspace = "Side Project"
            session.mentions = ["general": Set((1...120).map { "x\($0)" })]
            session.go(to: "general")
        },
        app("focused-list", "the keyboard is in column 2", focus: 2) { session, _, _ in session.go(to: "dm1") },
        app("focused-areas", "the keyboard is in column 1", focus: 1) { session, _, _ in session.go(to: "dm1") },

        app("readme-channel", "for the README: a channel and a thread", size: CGSize(width: 1180, height: 760)) { session, _, _ in
            let root = SelfTest.fillForReadme(session)
            session.go(to: "launch")
            session.openThread(root)
        },
        app("readme-poll", "for the README: a poll and a link preview", size: CGSize(width: 960, height: 680)) { session, _, _ in
            SelfTest.fillPollForReadme(session)
            session.go(to: "general")
        },
        app("readme-search", "for the README: search", size: CGSize(width: 960, height: 680)) { session, _, _ in
            SelfTest.fillSearchForReadme(session)
            session.go(to: "launch")
            session.show(.search)
        },

        SelfTest.gifScene("gif-picker", "the GIF picker with trending", width: 320, height: 420),
        SelfTest.gifScene("gif-composer", "a composer with a staged GIF and a few words", width: 560, height: 180),
        view("gif", "GIFs in messages: a GIF, a WebP and one that failed", width: 560, height: 600) { SelfTest.gifScene() },
        view("login", "login, before the site is known", width: 640, height: 560) { LoginView(message: nil) { _ in } },
        login("login-checking", "asking the site", .checking),
        login("login-waiting", "the browser has the login", .waiting),
        login("login-finishing", "the browser is back", .finishing),
        login("login-failed", "a site that cannot be reached", .failed("Can't reach the site. Check the address and your connection.")),
        login("login-ended", "the site ended the login", message: "Your login on chat.example.com has ended. Please log in again."),
        login("login-unsupported", "a site without browser login", .unsupported),
        view("login-key", "the API key form", width: 640, height: 560) {
            LoginView(message: nil, previous: Credentials(siteURL: URL(string: "https://chat.example.com")!, apiKey: "", apiSecret: "")) { _ in }
        },
        view("login-error", "login after a rejected key", width: 640, height: 560) {
            LoginView(
                message: "The site no longer accepts your key. Please log in again.",
                previous: Credentials(siteURL: URL(string: "http://raven-mac.localhost:8018")!, apiKey: "", apiSecret: "")) { _ in }
        },
        view("sidebar", "column 2 alone", width: 252, height: 480) {
            ListColumn(session: SelfTest.syntheticSession())
        },
        view("new-channel", "the form for a new channel", width: 320, height: 260) { SelfTest.newChannelView() },
        view("new-channel-filled", "a name that changes, private", width: 320, height: 280) {
            SelfTest.newChannelView(name: "Design Review", kind: .private, about: "Weekly crit")
        },
        view("new-channel-taken", "a name that is taken", width: 320, height: 320) {
            SelfTest.newChannelView(name: "general", failure: "A channel with this name already exists in this workspace.")
        },
        view("new-channel-long", "a name that is too long", width: 320, height: 300) {
            SelfTest.newChannelView(
                name: "डिज़ाइन समीक्षा and the very long planning of everything for the release of next year", kind: .open,
                about: "A description that goes on for much longer than the field can show at once")
        },
        view("new-workspace", "the form for a new workspace", width: 320, height: 250) { SelfTest.newWorkspaceView() },
        view("new-workspace-refused", "a workspace the server refused", width: 320, height: 300) {
            SelfTest.newWorkspaceView(
                name: "Design Guild", kind: .private, about: "Crits and reviews", failure: "Only Raven admins can create workspaces.")
        },
        searchField("search-field", "the search field clicked, empty", typed: ""),
        searchField("search-field-typed", "the search field with text", typed: "de"),
        searchField("search-field-narrow", "the search field with long text in the smallest window", typed: "de", size: CGSize(width: MainView.minimumWidth, height: 600)),
        view("more-workspaces", "workspaces that can be joined", width: 280, height: 58) {
            JoinableList(session: SelfTest.filledSession().0) {}
        },
        view("reaction-one", "who reacted: me alone", width: 260, height: 100) { SelfTest.reactionCard(["Alice Tester"]) },
        view("reaction-many", "who reacted: many, long and not Latin", width: 260, height: 240) {
            SelfTest.reactionCard(
                ["Alice Tester", "प्रिया शर्मा", "佐藤 明日香", "Bartholomew Maximilian Featherstonehaugh-Worthington", "محمد العبدالله",
                 "Bob Builder", "Αλεξάνδρα Παπαδοπούλου", "Carol", "박지민", "Дмитрий Константинопольский", "Erin", "Frank", "Grace"])
        },
        view("reaction-custom", "who reacted with a custom emoji", width: 260, height: 100) {
            SelfTest.reactionCard(["Alice Tester", "Bob Builder", "Carol"], custom: true)
        },
        view("read-by", "who read a message: many, long and not Latin", width: 260, height: 290) { SelfTest.readersCard(.people) },
        view("read-by-empty", "nobody read it yet", width: 260, height: 90) { SelfTest.readersCard(.empty) },
        view("read-by-failed", "the readers did not load", width: 260, height: 140) { SelfTest.readersCard(.failed) },
        view("forward", "Forward Message, with channels and people chosen", width: 440, height: 560) { SelfTest.forwardScene(failed: false) },
        view("forward-failed", "the site refused the forward", width: 440, height: 610) { SelfTest.forwardScene(failed: true) },
        view("pinned", "a channel's pinned messages", width: 340, height: 360) { SelfTest.pinnedScene(empty: false) },
        view("pinned-empty", "all were unpinned meanwhile", width: 340, height: 90) { SelfTest.pinnedScene(empty: true) },
        sheet("channel-about", "Channel Details, About, for an admin", width: 560, height: 560) { SelfTest.channelDetailsScene(.about) },
        sheet("channel-about-member", "About without rights", width: 560, height: 560) { SelfTest.channelDetailsScene(.about, admin: false) },
        sheet("channel-members", "Channel Details, Members", width: 560, height: 560) { SelfTest.channelDetailsScene(.members) },
        sheet("channel-add-people", "Add People with some chosen", width: 400, height: 460) { SelfTest.addPeopleScene() },
        sheet("channel-files", "Channel Details, Files", width: 560, height: 560) { SelfTest.channelDetailsScene(.files) },
        sheet("channel-links", "Channel Details, Links", width: 560, height: 560) { SelfTest.channelDetailsScene(.links) },
        sheet("channel-threads", "Channel Details, Threads", width: 560, height: 560) { SelfTest.channelDetailsScene(.threads) },
        sheet("channel-details-empty", "a tab with nothing in it", width: 560, height: 560) { SelfTest.channelDetailsScene(.links, empty: true) },
        app("channel-pinned", "a channel with pinned messages: the pin button in its header") { session, _, _ in
            session.channels["general"]?.pinnedMessageIDs = ["general-1", "general-4"]
            session.go(to: "general")
        },
        app("reminders", "Later: one fired, upcoming with and without a note, completed open") { session, _, _ in
            session.go(to: "general")
            session.laterState.reminders = SelfTest.laterSession().laterState.reminders
            session.laterState.remindersLoaded = true
            session.laterState.isCompletedOpen = true
            session.showLater(.reminders)
        },
        app("reminders-empty", "Later: no reminders") { session, _, _ in
            session.go(to: "general")
            session.laterState.remindersLoaded = true
            session.showLater(.reminders)
        },
        view("time-sheet", "Remind Me, choosing a time", width: 380, height: 260) {
            let session = SelfTest.syntheticSession()
            let form = TimeForm(.remind(SelfTest.message(1, by: "u1")))
            form.note = "Check the numbers before the call"
            return TimeSheet(session: session, form: form)
        },
        app("scheduled", "Later: scheduled messages, one failed") { session, _, _ in
            session.go(to: "general")
            session.laterState.scheduled = SelfTest.laterSession().laterState.scheduled
            session.laterState.scheduledLoaded = true
            session.showLater(.scheduled)
        },
        app("composer-scheduled", "the line over the composer, and Send with words to send") { session, _, _ in
            session.laterState.scheduled = SelfTest.laterSession().laterState.scheduled
            session.go(to: "general")
            session.drafts["general"] = .init(text: "One more thing before I go")
        },
        view("time-sheet-send", "Send Later, choosing a time", width: 380, height: 220) {
            let session = SelfTest.syntheticSession()
            let form = TimeForm(.schedule(channelID: "general"))
            form.isSilent = true
            return TimeSheet(session: session, form: form)
        },
        view("message-menu", "right-click menus: another's message with a link, mine, in a DM", width: 620, height: 300) {
            SelfTest.messageMenuScene()
        },
        app("marked-unread", "a channel marked as unread from its second message") { session, _, _ in
            session.go(to: "general")
            // As the site's answer leaves it. Here nothing answers, so the mark itself would move back.
            session.firstUnreadIDs["general"] = session.items(in: "general")[1].id
            session.unread["general"] = 2
        },
        view("composer-empty", "an empty composer", width: 560, height: 70) {
            VoiceControl.canRecord = { _, _ in true }
            return ComposerView(session: SelfTest.syntheticSession(), channelID: "general")
        },
        view("composer-reply", "a composer with a reply and two lines", width: 560, height: 160) {
            let session = SelfTest.syntheticSession()
            session.drafts["general"] = .init(
                text: "First line\nA second line that is long enough to wrap around when the window is not very wide at all, नमस्ते दुनिया",
                replyTo: SelfTest.message(1, by: "u1", "Which database should we use for the search index?"))
            return ComposerView(session: session, channelID: "general")
        },
        composerKey(),
        view("composer-voice-recording", "the composer while a voice note is recorded", width: 560, height: 100) {
            SelfTest.voiceComposerScene(.recording)
        },
        view("composer-voice-requesting", "waiting for the microphone", width: 560, height: 100) {
            SelfTest.voiceComposerScene(.requesting)
        },
        view("composer-voice-review", "a recorded voice note before it is sent", width: 560, height: 100) {
            SelfTest.voiceComposerScene(.review)
        },
        view("composer-voice-played", "the recorded voice note, half played", width: 560, height: 100) {
            SelfTest.voiceComposerScene(.played)
        },
        view("composer-voice-blocked", "no permission for the microphone", width: 560, height: 130) {
            SelfTest.voiceComposerScene(.blocked)
        },
        app("composer-voice-thread", "a voice note in a narrow thread beside a channel", size: CGSize(width: MainView.minimumWidth, height: 600)) { session, root, _ in
            session.go(to: "general")
            session.openThread(root)
            VoiceControl.canRecord = { _, _ in true }
            SelfTest.record(session, in: root.id)
        },
        view("files-uploading", "composer with a file uploading", width: 560, height: 160) { SelfTest.filesComposerScene(.uploading) },
        view("files-done", "composer with uploaded image and PDF", width: 560, height: 160) { SelfTest.filesComposerScene(.done) },
        view("files-failed", "composer with a failed upload and Try Again", width: 560, height: 170) { SelfTest.filesComposerScene(.failed) },
        view("files-too-large", "composer with a file over the limit", width: 560, height: 170) { SelfTest.filesComposerScene(.tooLarge) },
        view("files-ten", "composer with ten staged files", width: 560, height: 240) { SelfTest.filesComposerScene(.ten) },
        view("files-narrow", "staged files in a narrow thread column", width: 320, height: 240) { SelfTest.filesComposerScene(.ten) },
        view("files-drop", "drop target over a conversation", width: 560, height: 300) { SelfTest.filesDropScene() },
        view("files-cards", "transcript file cards with sizes", width: 560, height: 430) { SelfTest.filesCardsScene() },
        view("attachments-cards", "sent files with Finder's icons", width: 420, height: 720) { SelfTest.attachmentCardsScene() },
        view("attachments-states", "downloading and failed, on cards and pictures", width: 420, height: 600) { SelfTest.attachmentStatesScene() },
        view("attachments-narrow", "files in a narrow thread", width: 280, height: 560) { SelfTest.attachmentNarrowScene() },
        stagedAttachments(),
        hoverParts(),
        view("files-mention", "composer with two files and a mention", width: 560, height: 170) { SelfTest.filesComposerScene(.mention) },
        view("mention-people", "mention list for people", width: 320, height: 220) {
            SelfTest.mentionPopupView(kind: .user, selectedIndex: 1)
        },
        view("mention-channels", "mention list for channels", width: 320, height: 220) {
            SelfTest.mentionPopupView(kind: .channel, selectedIndex: 0)
        },
        view("mention-empty", "mention list with no match", width: 320, height: 90) {
            SelfTest.mentionPopupView(kind: .user, query: "zzzz")
        },
        view("mention-long", "mention list with long and non-Latin names", width: 320, height: 220) {
            let users = [
                User(id: "u0", fullName: "Alice Tester"),
                User(id: "u1", fullName: "प्रिया शर्मा"),
                User(id: "u2", fullName: "محمد العبدالله"),
                User(id: "u3", fullName: "Maximiliane Featherstonehaugh-Cholmondeley"),
                User(id: "dup1@example.com", fullName: "Alex Smith"),
                User(id: "dup2@example.com", fullName: "Alex Smith"),
            ]
            return SelfTest.mentionPopupView(kind: .user, selectedIndex: 3, users: users, onlineIDs: ["u1", "u2"])
        },
        view("mention-draft", "composer with picked mentions in text", width: 560, height: 90) {
            SelfTest.mentionComposerScene(warning: false)
        },
        view("mention-warning", "composer with non-member warning line", width: 560, height: 130) {
            SelfTest.mentionComposerScene(warning: true)
        },
        app("mention-narrow-thread", "narrow thread with mention draft and non-member line", size: CGSize(width: MainView.minimumWidth, height: 600)) { session, root, _ in
            session.go(to: "general")
            session.openThread(root)
            session.memberIDs["general"] = ["u0"]
            let text = "Looping in @Bob Builder and @Carol Danvers"
            session.drafts[root.id] = Session.Draft(text: text, mentions: [
                Mention(kind: .user, id: "u1", label: "Bob Builder", range: (text as NSString).range(of: "@Bob Builder")),
                Mention(kind: .user, id: "u2", label: "Carol Danvers", range: (text as NSString).range(of: "@Carol Danvers")),
            ])
        },
        view("composer-formatted", "every format in the composer, with the format bar", width: 560, height: 250) {
            SelfTest.formattedComposerScene(showsBar: true)
        },
        view("composer-format-bar-hidden", "the same text without the format bar", width: 560, height: 210) {
            SelfTest.formattedComposerScene(showsBar: false)
        },
        view("message-formatted", "the same as a sent message", width: 560, height: 210) { SelfTest.formattedMessageScene() },
        view("link-form", "what Link… shows on a link that is there", width: 300, height: 130) { SelfTest.linkFormScene() },
        view("edit-bar", "composer editing a message", width: 560, height: 150) {
            SelfTest.editingScene()
        },
        view("edit-error", "composer editing with conflict warning and save error", width: 560, height: 190) {
            SelfTest.editingScene(error: "You don't have permission to edit this message.", changedRemotely: true)
        },
        view("edit-error-narrow", "narrow column: long non-Latin edit, changed elsewhere, long refusal", width: 300, height: 300) {
            SelfTest.editingScene(
                error: "Couldn't reach the site to save this change, check the connection and try again.", changedRemotely: true,
                text: "नमस्ते दोस्तों, आज की बैठक शाम पाँच बजे होगी। مرحبا بالجميع، الاجتماع غدا. Donaudampfschifffahrtsgesellschaftskapitänsmützenhalterung")
        },
        view("edit-menus", "right-click menu: my plain message, my formatted one, another person's", width: 560, height: 240) {
            SelfTest.editMenusScene()
        },
        view("edit-rows", "edited message and row marked as being edited", width: 560, height: 160) {
            SelfTest.editedRowScene()
        },
        view("edit-toolbar-own", "hover toolbar on own editable message", width: 420, height: 70) {
            SelfTest.editToolbarScene(kind: "own")
        },
        view("edit-toolbar-other", "hover toolbar on another person's message", width: 420, height: 70) {
            SelfTest.editToolbarScene(kind: "other")
        },
        view("edit-toolbar-web", "hover toolbar on own formatted message", width: 420, height: 70) {
            SelfTest.editToolbarScene(kind: "web")
        },
        app("edit-narrow", "narrow window editing a message with non-Latin text", size: CGSize(width: MainView.minimumWidth, height: 560)) { session, _, _ in
            let own = Message(
                id: "edit-m1", channelID: "general", authorID: "u0",
                html: "<p>नमस्ते — release notes updated for next Monday.</p>",
                plainText: "नमस्ते — release notes updated for next Monday.",
                createdAt: "2026-12-31 11:00:00.000000"
            )
            let edited = Message(
                id: "edit-m2", channelID: "general", authorID: "u0",
                html: "<p>This line was already edited earlier.</p>",
                plainText: "This line was already edited earlier.",
                createdAt: "2026-12-31 11:01:00.000000",
                isEdited: true
            )
            session.seed([own, edited], in: "general")
            session.go(to: "general")
            session.beginEdit(own)
            session.drafts["general"]?.text = "नमस्ते — release notes updated for next Tuesday, with a long line that wraps cleanly in a narrow column."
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

        settings("settings-profile", "Settings, Profile", .profile),
        settings("settings-profile-clear", "Settings, Profile, a status that clears in 4 hours", .profile, clearAfter: .fourHours),
        settings("settings-general", "Settings, General", .general),
        settings("settings-appearance", "Settings, Appearance", .appearance),
        settings("settings-channels", "Settings, Channels", .channels),
        settings("settings-notifications", "Settings, Notifications", .notifications),
        settings("settings-notifications-off", "Settings, Notifications turned off", .notifications, isOff: true),
        settings("settings-account", "Settings, Account", .account),
        settings("settings-search", "Settings, panes found by their settings", .appearance, search: "re"),
        settings("settings-search-none", "Settings, a search that finds nothing", .general, search: "printer"),
        settings("settings-failed", "saves that failed, and a very long name", .profile, isFailing: true),
        settings("settings-logged-out", "Settings, General, not logged in", .general, isLoggedOut: true),
        settings("settings-account-logged-out", "Settings, Account, not logged in", .account, isLoggedOut: true),
        settings("settings-login-approval", "Open at login waits for approval, not logged in", .general, isLoggedOut: true,
                 loginItem: .requiresApproval),
        settings("settings-smallest", "Settings at its smallest", .general, size: CGSize(width: 700, height: 460)),

        view("poll-single", "unvoted single-choice poll", width: 440, height: 220) {
            SelfTest.pollSceneView(state: .loaded(SelfTest.samplePoll(totalVotes: 0, myVoteIDs: [], votesByOption: [:])))
        },
        view("poll-multi", "unvoted multi-choice poll with max_choices", width: 440, height: 240) {
            SelfTest.pollSceneView(state: .loaded(SelfTest.samplePoll(
                options: [
                    PollOption(id: "o1", text: "Goa", votes: 0, index: 1),
                    PollOption(id: "o2", text: "Coorg", votes: 0, index: 2),
                    PollOption(id: "o3", text: "Stay in office", votes: 0, index: 3),
                ],
                isMultiChoice: true, maxChoices: 2, totalVotes: 0, myVoteIDs: [], votesByOption: [:]
            )))
        },
        view("poll-voted", "voted poll with results and avatars", width: 440, height: 220) {
            SelfTest.pollSceneView(state: .loaded(SelfTest.samplePoll()))
        },
        view("poll-closed", "closed poll", width: 440, height: 220) {
            SelfTest.pollSceneView(state: .loaded(SelfTest.samplePoll(isClosed: true, myVoteIDs: [])))
        },
        view("poll-anonymous", "voted anonymous poll", width: 440, height: 220) {
            SelfTest.pollSceneView(state: .loaded(SelfTest.samplePoll(isAnonymous: true, votesByOption: [:])))
        },
        view("poll-long", "long question, Hindi, emoji, 1000 votes", width: 440, height: 320) {
            SelfTest.pollSceneView(
                message: SelfTest.samplePollMessage(
                    question: "अगली टीम आउटिंग कहाँ रखी जाए? Please pick the destination that works best for everyone across offices 🌍",
                    options: ["गोवा समुद्र तट और होटल बुकिंग 🏖️", "कूर्ग कॉफ़ी एस्टेट यात्रा और ट्रेकिंग ☕️", "Stay in office with biryani lunch"]
                ),
                state: .loaded(SelfTest.samplePoll(
                    question: "अगली टीम आउटिंग कहाँ रखी जाए? Please pick the destination that works best for everyone across offices 🌍",
                    options: [
                        PollOption(id: "o1", text: "गोवा समुद्र तट और होटल बुकिंग 🏖️", votes: 670, index: 1),
                        PollOption(id: "o2", text: "कूर्ग कॉफ़ी एस्टेट यात्रा और ट्रेकिंग ☕️", votes: 330, index: 2),
                        PollOption(id: "o3", text: "Stay in office with biryani lunch", votes: 420, index: 3),
                    ],
                    isMultiChoice: true, totalVotes: 1000, myVoteIDs: ["o1"],
                    votesByOption: ["o1": ["u0", "u1", "u2", "u3", "u4"], "o2": ["u1"], "o3": ["u2"]]
                ))
            )
        },
        view("poll-narrow", "poll inside a narrow thread column", width: 280, height: 250) {
            SelfTest.pollSceneView(state: .loaded(SelfTest.samplePoll(
                options: [
                    PollOption(id: "o1", text: "Goa beach retreat", votes: 1, index: 1),
                    PollOption(id: "o2", text: "Coorg hills", votes: 1, index: 2),
                    PollOption(id: "o3", text: "Stay in office", votes: 0, index: 3),
                ],
                isMultiChoice: true, endDate: "2027-02-01 18:00:00", totalVotes: 2
            )))
        },
        view("poll-loading", "poll loading skeleton", width: 440, height: 220) {
            SelfTest.pollSceneView(state: .loading)
        },
        view("poll-failed", "poll fetch failed", width: 440, height: 170) {
            SelfTest.pollSceneView(state: .failed("Can't reach the site. Check the address and your connection."))
        },
        view("poll-refused", "voted poll with refused-vote notice", width: 440, height: 250) {
            SelfTest.pollSceneView(
                state: .loaded(SelfTest.samplePoll()),
                notice: "You have already voted in this poll."
            )
        },
        view("poll-form-empty", "Create Poll form empty", width: 340, height: 340) {
            SelfTest.createPollSceneView()
        },
        view("poll-form-filled", "Create Poll form filled", width: 340, height: 380) {
            SelfTest.createPollSceneView(
                question: "Where should we have lunch?",
                options: ["Pizza", "Tacos", "Sushi"],
                isMultiChoice: true, isAnonymous: true
            )
        },
        view("poll-form-refused", "Create Poll form refused", width: 340, height: 400) {
            SelfTest.createPollSceneView(
                question: "Lunch?",
                options: ["Pizza", "Tacos"],
                failure: "You do not have permission to access this channel"
            )
        },
        view("poll-form-12", "Create Poll form with 12 options", width: 340, height: 500) {
            SelfTest.createPollSceneView(
                question: "Pick a sprint retro topic",
                options: (1...12).map { "Option \($0)" },
                isMultiChoice: true
            )
        },
        app("poll-window", "a poll in the transcript and at the head of a narrow thread", size: CGSize(width: MainView.minimumWidth, height: 640)) { session, _, _ in
            let msg = SelfTest.samplePollMessage(isThread: true)
            session.polls[msg.id] = .loaded(SelfTest.samplePoll())
            session.seed([msg], in: "general")
            session.seed([SelfTest.reply(1, in: msg.id, by: "u2")], in: msg.id)
            session.go(to: "general")
            session.openThread(msg)
        },
        app("message-voice", "voice notes: new, playing half way, failed, and a format this Mac cannot play") { session, _, _ in
            let notes = [
                SelfTest.voiceMessage("scene-idle"), SelfTest.voiceMessage("scene-playing", duration: 95),
                SelfTest.voiceMessage("scene-failed", duration: 7), SelfTest.voiceMessage("scene-webm", duration: 600, name: "note.weba"),
            ]
            VoicePlayer.shared.setForChecks(.init(phase: .playing, position: 47.5), "scene-playing")
            VoicePlayer.shared.setForChecks(.init(phase: .failed("Can't reach the site.")), "scene-failed")
            session.seed(notes, in: "design")
            session.go(to: "design")
        },
        app("message-location", "a location with the server's picture of the map, and one without") { session, _, _ in
            session.seed(
                [SelfTest.locationMessage("scene-map", picture: SelfTest.sampleMapPath), SelfTest.locationMessage("scene-bare")],
                in: "design")
            session.go(to: "design")
        },
        locationAppleMap(),
        app("message-contact", "contacts: one row, many rows, long and Hindi names", size: CGSize(width: 1000, height: 760)) { session, _, _ in
            session.seed(
                [
                    SelfTest.contactMessage("scene-one", "Asha Rao", phones: 1, emails: 0),
                    SelfTest.contactMessage("scene-many", "Maximiliane Featherstonehaugh-Cholmondeley of the Very Long Name", phones: 40, emails: 12),
                    SelfTest.contactMessage("scene-hindi", "प्रिया शर्मा", phones: 2, emails: 2),
                ], in: "design")
            session.go(to: "design")
        },
        view("thread-head-media", "the three cards at the head of a narrow thread", width: 320, height: 560) {
            SelfTest.mediaThreadHeads()
        },
        view("link-preview-picture", "link preview card with banner picture", width: 540, height: 390) {
            AnyView(LinkPreviewCard(
                messageLink: "https://frappe.io",
                preview: SelfTest.sampleFrappePreview(image: "https://frappe.io/files/selftest-banner.png"),
                siteURL: nil, loadImage: { _ in SelfTest.sampleBannerPNG() })
                .padding(14))
        },
        view("link-preview-plain", "link preview card without picture", width: 540, height: 140) {
            AnyView(LinkPreviewCard(
                messageLink: "https://frappe.io",
                preview: SelfTest.sampleFrappePreview(image: nil),
                siteURL: nil, loadImage: nil)
                .padding(14))
        },
        view("link-preview-tall", "link preview with 1x100000 tall picture clamped", width: 540, height: 150) {
            AnyView(LinkPreviewCard(
                messageLink: "https://tall.example/photo",
                preview: LinkPreview(
                    url: "https://tall.example/photo", provider: "Other", status: .fetched,
                    title: "Very tall portrait photo",
                    description: "A picture reported as 1 × 100000 stays clamped as a clean thumbnail.",
                    image: "https://tall.example/pic.png", imageWidth: 1, imageHeight: 100_000, siteName: "tall.example"),
                siteURL: nil, loadImage: { _ in SelfTest.sampleBannerPNG(width: 100, height: 200) })
                .padding(14))
        },
        view("link-preview-long", "link preview with long and non-Latin text", width: 540, height: 150) {
            AnyView(LinkPreviewCard(
                messageLink: "https://example.org/article",
                preview: LinkPreview(
                    url: "https://example.org/article", provider: "Other", status: .fetched,
                    title: "डिज़ाइन समीक्षा और अगला बड़ा रिलीज़: " + String(repeating: "बहुत लंबा शीर्षक ", count: 12),
                    description: "مرحبا بالعالم — " + String(repeating: "تفاصيل إضافية طويلة جداً ", count: 12),
                    image: nil, siteName: "example.org"),
                siteURL: nil, loadImage: nil)
                .padding(14))
        },
        view("link-preview-narrow", "link preview in narrow thread column", width: 260, height: 280) {
            AnyView(LinkPreviewCard(
                messageLink: "https://frappe.io",
                preview: SelfTest.sampleFrappePreview(image: "https://frappe.io/files/selftest-banner.png"),
                siteURL: nil, loadImage: { _ in SelfTest.sampleBannerPNG() })
                .padding(12))
        },
        app("link-preview-thread", "link previews in transcript and thread head") { session, _, _ in
            let rawBanner = "https://frappe.io"
            let rawPlain = "https://docs.example.org/guide"
            let msg1 = Message(
                id: "lp1", channelID: "general", authorID: "u1",
                html: #"<p>Check out <a href="\#(rawBanner)">frappe.io</a></p>"#,
                plainText: "Check out frappe.io", createdAt: "2026-12-31 10:01:00",
                isThread: true, links: "\(rawBanner)\n")
            let msg2 = Message(
                id: "lp2", channelID: "general", authorID: "u0",
                html: #"<p>And the docs: <a href="\#(rawPlain)">docs.example.org/guide</a></p>"#,
                plainText: "And the docs: docs.example.org/guide", createdAt: "2026-12-31 10:02:00",
                links: "\(rawPlain)\n")
            session.setPreviewForChecks(SelfTest.sampleFrappePreview(image: "https://frappe.io/files/selftest-banner.png"), for: rawBanner)
            session.setPreviewForChecks(LinkPreview(
                url: rawPlain, provider: "Other", status: .fetched,
                title: "Getting Started Guide",
                description: "Everything you need to know about setting up a workspace.",
                image: nil, siteName: "docs.example.org"), for: rawPlain)
            session.seed([msg1, msg2], in: "general")
            session.seed([SelfTest.reply(1, in: "lp1", by: "u2")], in: "lp1")
            session.go(to: "general")
            session.openThread(msg1)
        },
    ]

    /// The one scene that asks Apple, for a made-up place. Offline it shows the card without a map.
    private static func locationAppleMap() -> UIScene {
        let base = app("location-apple-map", "a location with Apple's map, asked for over the network") { session, _, _ in
            session.seed([SelfTest.locationMessage("scene-apple")], in: "design")
            session.go(to: "design")
        }
        return UIScene(name: base.name, note: base.note, size: base.size) { size, appearance in
            let fake = AppleMap.answerForChecks
            AppleMap.answerForChecks = nil
            AppleMap.clear()
            let place = SelfTest.locationMessage("scene-apple").location!
            if await AppleMap.image(of: place, dark: appearance == .darkAqua) == nil { print("location-apple-map: no map from Apple") }
            let stage = await base.make(size, appearance)
            AppleMap.answerForChecks = fake
            guard let stage else { return nil }
            return Stage(window: stage.window, host: stage.host, session: stage.session) {
                stage.end()
                AppleMap.clear()
            }
        }
    }

    /// The whole window, over a session with something in every list.
    private static func app(
        _ name: String, _ note: String, size: CGSize = CGSize(width: 1180, height: 740), focus: Int? = nil,
        hovering: [String] = [], scrolledTo: Int? = nil, _ prepare: @escaping (Session, Message, [ThreadItem]) -> Void
    ) -> UIScene {
        UIScene(name: name, note: note, size: size) { size, appearance in
            let (session, root, threads) = SelfTest.filledSession()
            // Into the cache, as if the site had sent it.
            _ = await AvatarCache.image(at: "/files/selftest-logo.png") { _ in SelfTest.logo() }
            _ = await ImageStore.image("https://frappe.io/files/selftest-banner.png", maxPixels: 1024) { _ in SelfTest.sampleBannerPNG() }
            _ = await ImageStore.image(SelfTest.sampleMapPath, maxPixels: 480) { _ in SelfTest.sampleMapPNG() }
            prepare(session, root, threads)
            // Nothing stored: a width that was dragged, or that a check left, must not change the picture.
            guard let (window, host) = SelfTest.realWindow(
                session, width: size.width, height: size.height, appearance: appearance,
                store: UserDefaults(suiteName: "local.raven-mac.scenes")!)
            else { return nil }
            SelfTest.lookKey(window)
            try? await Task.sleep(for: .milliseconds(900))
            if let focus { await SelfTest.focus(column: focus, of: window, host) }
            if let scrolledTo { SelfTest.table(1, in: host)?.scrollRowToVisible(scrolledTo) }
            for id in hovering { await SelfTest.showToolbar(on: id, in: window, host) }
            return Stage(window: window, host: host, session: session) {
                window.orderOut(nil)
                window.contentView = nil
                session.stop()
            }
        }
    }

    /// The whole Settings window, as the front window, with `search` typed into its field.
    private static func settings(
        _ name: String, _ note: String, _ pane: SettingsPane.Kind, search: String = "", isFailing: Bool = false,
        isLoggedOut: Bool = false, loginItem: SMAppService.Status = .notRegistered,
        size: CGSize = CGSize(width: 860, height: 640), isOff: Bool = false, clearAfter: ClearAfter? = nil
    ) -> UIScene {
        UIScene(name: name, note: note, size: size) { size, appearance in
            guard let (window, host) = SelfTest.settingsWindow(
                pane, isFailing: isFailing, isLoggedOut: isLoggedOut, loginItem: loginItem, size: size, appearance: appearance,
                notificationsOff: isOff, clearAfter: clearAfter)
            else { return nil }
            SelfTest.lookKey(window)
            try? await Task.sleep(for: .milliseconds(200))
            if !search.isEmpty {
                guard await SelfTest.typeInSettings(search, into: window) else { return nil }
                try? await Task.sleep(for: .milliseconds(150))
            }
            return Stage(window: window, host: host, session: nil) {
                window.orderOut(nil)
                window.contentView = nil
            }
        }
    }

    /// The field with its list. Off screen the list is put into the window.
    private static func searchField(
        _ name: String, _ note: String, typed: String, size: CGSize = CGSize(width: 1180, height: 740)
    ) -> UIScene {
        let base = app(name, note, size: size) { session, _, _ in
            session.go(to: "design")
            session.go(to: "dm1")
            session.go(to: "general")
        }
        return UIScene(name: name, note: note, size: size) { size, appearance in
            LocalSettings.store.removeObject(forKey: QuickSearch.recentsKey)
            guard let stage = await base.make(size, appearance), let session = stage.session,
                  let field = SelfTest.searchTextField(in: stage.window)
            else { return nil }
            let search = session.quickSearch
            for query in ["release notes", "डिज़ाइन समीक्षा"] {
                search.text = query
                search.seeAll()
            }
            session.go(to: "general")
            SelfTest.embedSuggestions(of: field)
            session.focusSearchField()
            await SelfTest.wait(until: { search.isFocused })
            if !typed.isEmpty {
                search.text = typed
                search.loader.setForChecks(query: SearchQuery(text: typed), rows: [
                    SearchResult(id: "q1", messageID: "m1", channelID: "general", authorID: "u1", createdAt: "2026-12-31 10:15:00.000000", snippet: "The new <mark>de</mark>sign is ready for review, tell me what you think of the spacing", isHighlighted: true),
                    SearchResult(id: "q2", messageID: "m2", channelID: "dm1", isDirectMessage: true, authorID: "u1", createdAt: "2026-12-30 09:40:00.000000", snippet: "Can you <mark>de</mark>ploy it today?", isHighlighted: true),
                    SearchResult(id: "q3", messageID: "m3", channelID: "t1", parentChannelID: "design", isThreadMessage: true, authorID: "u4", createdAt: "2026-12-29 18:20:00.000000", snippet: "Maximum length: the <mark>de</mark>adline moved to Friday because the build from last night did not pass", isHighlighted: true),
                ])
            }
            try? await Task.sleep(for: .milliseconds(400))
            return Stage(window: stage.window, host: stage.host, session: session) {
                stage.end()
                LocalSettings.store.removeObject(forKey: QuickSearch.recentsKey)
            }
        }
    }

    /// A pointer is on one part at a time. Here all of the lower message's are hovered at once, the upper one's rest.
    private static func hoverParts() -> UIScene {
        UIScene(name: "hover-parts", note: "every clickable part at rest, and hovered", size: CGSize(width: 560, height: 760)) {
            size, appearance in
            let window = SelfTest.offscreenWindow(SelfTest.hoverTranscript(), width: size.width, height: size.height, appearance: appearance)
            try? await Task.sleep(for: .milliseconds(400))
            guard let host = window.contentView,
                  let controller = SelfTest.views(TranscriptNSTableView.self, in: host).first?.delegate as? TranscriptController
            else { return nil }
            let parts = SelfTest.views(PartAnchorView.self, in: host).map(\.part).filter { $0.hasPrefix("h2\n") }
            controller.modelForChecks.hoveredID = "message h2"
            controller.modelForChecks.hoveredParts = Set(parts)
            try? await Task.sleep(for: .milliseconds(150))
            return Stage(window: window, host: host, session: nil) { window.contentView = nil }
        }
    }

    /// The login screen with the address filled in, as a browser login has it.
    private static func login(
        _ name: String, _ note: String, _ step: AppModel.BrowserStep = .idle, message: String? = nil
    ) -> UIScene {
        view(name, note, width: 640, height: 560) {
            let tokens = OAuthTokens(
                siteURL: URL(string: "https://chat.example.com")!, clientID: "", accessToken: "", refreshToken: nil,
                expiresAt: .now)
            return LoginView(message: message, previous: Credentials(tokens: tokens), logIn: { _ in }, step: step)
        }
    }

    /// One view on a plain background.
    private static func stagedAttachments() -> UIScene {
        UIScene(name: "attachments-staged", note: "staged files with first pages and icons", size: CGSize(width: 560, height: 190)) {
            size, appearance in
            let content = await SelfTest.attachmentStagedScene()
            let window = SelfTest.offscreenWindow(content, width: size.width, height: size.height, appearance: appearance)
            try? await Task.sleep(for: .milliseconds(150))
            guard let host = window.contentView else { return nil }
            return UIScene.Stage(window: window, host: host, session: nil) { @MainActor in window.contentView = nil }
        }
    }

    /// A sheet's content in a window of its own, ordered in off screen: glass only shows when the window server draws it.
    private static func sheet<Content: View>(
        _ name: String, _ note: String, width: CGFloat, height: CGFloat, _ content: @escaping @MainActor () -> Content
    ) -> UIScene {
        UIScene(name: name, note: note, size: CGSize(width: width, height: height)) { size, appearance in
            let window = SelfTest.OffscreenWindow(
                contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height),
                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: content().frame(width: size.width, height: size.height).ignoresSafeArea())
            window.contentView = host
            window.setContentSize(size)
            window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
            window.orderFrontRegardless()
            guard window.screen == nil else {
                window.orderOut(nil)
                return nil
            }
            SelfTest.lookKey(window)
            try? await Task.sleep(for: .milliseconds(400))
            return Stage(window: window, host: host, session: nil) {
                window.orderOut(nil)
                window.contentView = nil
            }
        }
    }

    /// Send and its options as the front window draws them: with words to send, and with nothing.
    private static func composerKey() -> UIScene {
        UIScene(name: "composer-key", note: "Send ready and disabled, in an active window", size: CGSize(width: 560, height: 170)) {
            size, appearance in
            let session = SelfTest.syntheticSession()
            session.seed([], in: "general")
            session.drafts["general"] = .init(text: "Ready to send")
            VoiceControl.canRecord = { _, _ in true }
            SelfTest.record(session, in: "design")
            let window = SelfTest.AccentWindow(
                contentRect: NSRect(origin: CGPoint(x: -30000, y: -30000), size: size), styleMask: .borderless,
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: VStack {
                ComposerView(session: session, channelID: "general")
                ComposerView(session: session, channelID: "design")
            }.frame(width: size.width, height: size.height).background(Theme.card))
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
            window.orderFrontRegardless()
            SelfTest.lookKey(window)
            try? await Task.sleep(for: .milliseconds(400))
            return Stage(window: window, host: host, session: nil) {
                window.orderOut(nil)
                window.contentView = nil
            }
        }
    }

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
