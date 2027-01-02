import AppKit
import OSLog
import UserNotifications

/// Posts notifications and reports clicks on them. In test mode it only writes to the log.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let enabledKey = "notificationsEnabled"

    var onOpenChannel: (String) -> Void = { _ in }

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
        UserDefaults.standard.register(defaults: [Self.enabledKey: true])
    }

    #if DEBUG
    var isDeniedForChecks = false
    #endif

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

    func post(id: String, channelID: String, title: String, body: String) {
        guard UserDefaults.standard.bool(forKey: Self.enabledKey), postedIDs.insert(id).inserted else { return }
        guard let center else {
            return log.notice("Test mode: would post \(id, privacy: .public): \(title, privacy: .public): \(body, privacy: .public)")
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // One of the sounds that come with macOS.
        content.sound = UNNotificationSound(named: UNNotificationSoundName("Morse"))
        content.threadIdentifier = channelID
        content.userInfo = ["channelID": channelID]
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
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let channelID = response.notification.request.content.userInfo["channelID"] as? String {
            Task { @MainActor in onOpenChannel(channelID) }
        }
        completionHandler()
    }
}
