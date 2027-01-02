import AppKit
import OSLog
import UserNotifications

/// Posts notifications and reports clicks on them. In test mode it only writes to the log.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let enabledKey = "notificationsEnabled"
    static let soundKey = "notificationSound"

    /// What the switches in Settings tell apart. The raw value is the defaults key.
    enum Kind: String, CaseIterable {
        case directMessage = "notifyDirectMessages", mention = "notifyMentions"
        case threadReply = "notifyThreadReplies", reaction = "notifyReactions"
    }

    var onOpenChannel: (String) -> Void = { _ in }
    var onOpenReminder: (_ channelID: String, _ messageID: String) -> Void = { _, _ in }

    private let log = Logger(subsystem: "github.harshtandiya.frappe-raven", category: "notifications")
    /// The notification center crashes in a process without a bundle.
    private let center = isTestRun || Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    /// One notification per message, also when two events tell about it.
    private(set) var postedIDs: Set<String> = []

    override init() {
        super.init()
        // The appearance from Settings, before the first window. This is the first thing of ours that runs at launch.
        Appearance.apply()
        center?.delegate = self
        var defaults = [Self.enabledKey: true, Self.soundKey: true]
        for kind in Kind.allCases { defaults[kind.rawValue] = kind != .reaction }
        LocalSettings.store.register(defaults: defaults)
    }

    #if DEBUG
    var isDeniedForChecks = false
    var lastContentForChecks: UNNotificationContent?
    #endif

    /// Whether Settings lets a notification of this kind through.
    func wants(_ kind: Kind) -> Bool {
        LocalSettings.store.bool(forKey: Self.enabledKey) && LocalSettings.store.bool(forKey: kind.rawValue)
    }

    func requestPermission() {
        guard let center else { return log.notice("Test mode: would ask for permission") }
        Task { _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge]) }
    }

    /// False when the user turned Raven off in System Settings.
    func isAllowedBySystem() async -> Bool {
        #if DEBUG
        if isDeniedForChecks { return false }
        #endif
        guard let center else { return true }
        return await center.notificationSettings().authorizationStatus != .denied
    }

    func post(_ kind: Kind, id: String, channelID: String, title: String, body: String) {
        // The kind first: a message that is both a mention and a reply still posts when one of the two is off.
        guard wants(kind), postedIDs.insert(id).inserted else { return }
        deliver(id: id, thread: channelID, info: ["channelID": channelID], title: title, body: body)
    }

    /// A reminder fired. No kind of its own: on with notifications. Its own group, so that reading the channel leaves it.
    func postReminder(id: String, channelID: String, messageID: String, body: String) {
        guard LocalSettings.store.bool(forKey: Self.enabledKey), postedIDs.insert(id).inserted else { return }
        deliver(
            id: id, thread: "reminders", info: ["channelID": channelID, "reminderMessageID": messageID], title: "Reminder",
            body: body)
    }

    private func deliver(id: String, thread: String, info: [String: String], title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // One of the sounds that come with macOS.
        content.sound = LocalSettings.store.bool(forKey: Self.soundKey)
            ? UNNotificationSound(named: UNNotificationSoundName("Morse")) : nil
        content.threadIdentifier = thread
        content.userInfo = info
        #if DEBUG
        lastContentForChecks = content
        #endif
        guard let center else {
            return log.notice("Test mode: would post \(id, privacy: .public): \(title, privacy: .public): \(body, privacy: .public)")
        }
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// Takes the notifications of a channel out of Notification Center once it has been read.
    func clear(channelID: String) {
        guard let center else { return }
        Task {
            let ids = await center.deliveredNotifications()
                .filter { $0.request.content.threadIdentifier == channelID }
                .map(\.request.identifier)
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    func remove(id: String) { center?.removeDeliveredNotifications(withIdentifiers: [id]) }

    func clearAll() {
        postedIDs = []
        center?.removeAllDeliveredNotifications()
        setBadge(0)
    }

    func setBadge(_ count: Int) {
        let label = count > 0 ? String(count) : nil
        if NSApplication.shared.dockTile.badgeLabel != label {
            NSApplication.shared.dockTile.badgeLabel = label
        }
    }

    // The session has already decided that this one should show, even with the app in front.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(Self.presentation(of: notification.request.content))
    }

    nonisolated static func presentation(of content: UNNotificationContent) -> UNNotificationPresentationOptions {
        content.sound == nil ? [.banner, .list] : [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        if let channelID = info["channelID"] as? String {
            let reminderMessageID = info["reminderMessageID"] as? String
            Task { @MainActor in
                if let reminderMessageID { onOpenReminder(channelID, reminderMessageID) } else { onOpenChannel(channelID) }
            }
        }
        completionHandler()
    }
}
