import AppKit
import ImageIO
import Observation
import RavenKit
import UniformTypeIdentifiers

// MARK: - This Mac only

/// What Settings keeps on this Mac and not on the site.
enum LocalSettings {
    static let appearanceKey = "appearance"
    static let paneKey = "settingsPane"
    static let returnKey = "returnAddsLine"
    static let formatBarKey = "formatBar"
    static let reactionsKey = "quickReactions"
    static let defaultReactions = "👍 ✅ 👀 🎉"
    /// A test run has a place of its own, so that it cannot change what someone chose. One per process, in the
    /// temporary folder: runs side by side must not see each other's choices, or the ones of the run before.
    static let store: UserDefaults = isTestRun
        ? UserDefaults(suiteName: NSTemporaryDirectory() + "raven-test-\(ProcessInfo.processInfo.processIdentifier)")! : .standard

    static var returnAddsLine: Bool { store.bool(forKey: returnKey) }

    /// `stored` is the emoji with spaces between them. Anything that is not four of them is the default.
    static func reactions(_ stored: String) -> [String] {
        let list = stored.split(separator: " ").map(String.init)
        return list.count == 4 ? list : defaultReactions.split(separator: " ").map(String.init)
    }

    /// The emoji that was typed goes into the slot. One that another slot has changes places with it,
    /// so the four stay different. Nil when no emoji was typed.
    static func reactions(_ current: [String], typing text: String, into slot: Int) -> [String]? {
        let typed = text.filter(isEmoji).map(String.init)
        // The new one, wherever the caret was.
        guard let emoji = typed.last(where: { $0 != current[slot] }) ?? typed.last else { return nil }
        var list = current
        if let other = list.firstIndex(of: emoji) { list[other] = list[slot] }
        list[slot] = emoji
        return list
    }

    /// "1" and "#" count as emoji to Unicode, and are none without the marks after them.
    private static func isEmoji(_ character: Character) -> Bool {
        guard let first = character.unicodeScalars.first?.properties else { return false }
        return first.isEmojiPresentation || first.isEmoji && character.unicodeScalars.count > 1
    }
}

enum Appearance: String, CaseIterable {
    case automatic, light, dark

    var title: String { rawValue.capitalized }

    static func apply() {
        let chosen = LocalSettings.store.string(forKey: LocalSettings.appearanceKey).flatMap(Appearance.init) ?? .automatic
        NSApplication.shared.appearance = switch chosen {
        case .automatic: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// How times of day are written. The account says 12 or 24 hours, and everything that shows a time reads this.
@Observable
final class Clock {
    static let shared = Clock()

    private(set) var locale = Locale.autoupdatingCurrent

    /// nil follows this Mac.
    func use(is24Hour: Bool?) {
        var next = Locale.autoupdatingCurrent
        if let is24Hour {
            var parts = Locale.Components(locale: .autoupdatingCurrent)
            parts.hourCycle = is24Hour ? .zeroToTwentyThree : .oneToTwelve
            next = Locale(components: parts)
        }
        if next != locale { locale = next }
    }

    /// "13:05" or "1:05 PM".
    func time(_ date: Date) -> String { date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)) }
}

// MARK: - The account

/// My `Raven User`, and the saving of it. A change shows at once and goes back if the server says no.
@Observable
final class AccountStore {
    var profile: Profile {
        didSet {
            guard profile != oldValue else { return }
            Clock.shared.use(is24Hour: profile.is24Hour)
            onChange(profile)
        }
    }
    /// Why the last save of a value failed, by the name of the Raven User field.
    private(set) var errors: [String: String] = [:]
    private(set) var loadError: String?
    private(set) var isSavingPhoto = false
    /// "Clear after" as chosen in this run. The server keeps only when the status ends.
    var clearAfter: ClearAfter?
    @ObservationIgnored var onChange: (Profile) -> Void = { _ in }
    @ObservationIgnored private let client: RavenClient
    /// Saves on their way, by field.
    @ObservationIgnored private var pending: [String: Int] = [:]
    /// What the server has for a field with a save on its way.
    @ObservationIgnored private var saved: [String: any Sendable] = [:]
    /// Goes up with every save, so a profile fetched before one is thrown away.
    @ObservationIgnored private var changes = 0
    /// One request at a time: two saves of one document at once collide on the server.
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var isLoading = false

    static let photoKey = "user_image"

    init(profile: Profile, client: RavenClient) {
        self.profile = profile
        self.client = client
        Clock.shared.use(is24Hour: profile.is24Hour)
    }

    /// For when the Settings window opens: the web app may have changed something. A quiet load was asked for
    /// by nobody, so its failure (offline) is not shown.
    func load(isQuiet: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        await queue?.value
        let before = changes
        do {
            let fetched = try await client.profile()
            guard before == changes else { return }
            loadError = nil
            errors = [:]
            profile = fetched
        } catch {
            guard !isQuiet else { return }
            loadError = "Couldn't get your settings from the site. \(error.userText)"
        }
    }

    /// What was typed into a text field: trimmed, and no longer than Raven's fields are. A name cannot be empty.
    @discardableResult
    func save(_ field: ProfileField<String>, typed: String) -> Task<Void, Never>? {
        let text = Self.limited(typed.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !text.isEmpty || field.path != \Profile.fullName else {
            errors[field.name] = "Your name can't be empty."
            return nil
        }
        return save(field, text)
    }

    /// 140 characters as Python counts them, never a half of one.
    static func limited(_ text: String) -> String {
        var text = text
        while text.unicodeScalars.count > 140 { text.removeLast() }
        return text
    }

    /// Ends the app's logins elsewhere. With a browser login, this one too.
    func logOutOtherDevices() async throws { try await client.logOutOtherDevices() }

    /// Returns the running save, or nil when there is nothing to change.
    @discardableResult
    func save<Value>(_ field: ProfileField<Value>, _ value: Value) -> Task<Void, Never>? {
        let name = field.name, path = field.path
        errors[name] = nil
        guard profile[keyPath: path] != value else { return nil }
        if pending[name, default: 0] == 0 { saved[name] = profile[keyPath: path] }
        pending[name, default: 0] += 1
        changes += 1
        profile[keyPath: path] = value
        let id = profile.id
        return enqueue { [self] in
            do {
                let stored = try await client.update(field, to: value, of: id)[keyPath: path]
                saved[name] = stored
                pending[name, default: 1] -= 1
                // The server may have tidied it.
                if pending[name] == 0 { profile[keyPath: path] = stored }
            } catch {
                pending[name, default: 1] -= 1
                // A later save of the same field is what the person wants now.
                guard pending[name] == 0, let old = saved[name] as? Value else { return }
                profile[keyPath: path] = old
                errors[name] = error.userText
            }
        }
    }

    @discardableResult
    func setPhoto(from file: URL) -> Task<Void, Never> {
        savePhoto { client, id in
            let (data, name) = try await Self.photo(from: file)
            return try await client.setPhoto(data, named: name, of: id)
        }
    }

    @discardableResult
    func removePhoto() -> Task<Void, Never> {
        savePhoto { client, id in try await client.removePhoto(of: id) }
    }

    #if DEBUG
    func setErrorsForChecks(_ errors: [String: String], loadError: String?) { (self.errors, self.loadError) = (errors, loadError) }
    #endif

    func report(photoError: any Error) { errors[Self.photoKey] = photoError.userText }

    private func savePhoto(_ send: @escaping (RavenClient, String) async throws -> Profile) -> Task<Void, Never> {
        errors[Self.photoKey] = nil
        isSavingPhoto = true
        changes += 1
        let id = profile.id
        return enqueue { [self] in
            defer { isSavingPhoto = false }
            do {
                profile.imagePath = try await send(client, id).imagePath
            } catch {
                errors[Self.photoKey] = error.userText
            }
        }
    }

    private func enqueue(_ work: @escaping () async -> Void) -> Task<Void, Never> {
        let previous = queue
        let task = Task {
            await previous?.value
            await work()
        }
        queue = task
        return task
    }

    struct UnreadablePhoto: LocalizedError {
        var errorDescription: String? { "That file isn't a picture this Mac can read." }
    }

    /// At most 512 pixels, turned upright, and without what the camera wrote into the file, such as the place.
    @concurrent nonisolated static func photo(from file: URL) async throws -> (data: Data, name: String) {
        let isScoped = file.startAccessingSecurityScopedResource()
        defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 512,
              ] as CFDictionary)
        else { throw UnreadablePhoto() }
        let isOpaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let type = isOpaque ? UTType.jpeg : UTType.png
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw UnreadablePhoto()
        }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw UnreadablePhoto() }
        return (data as Data, "avatar.\(isOpaque ? "jpg" : "png")")
    }
}

extension Session {
    /// A name or photo changed in Settings shows everywhere at once.
    func noteProfile(_ profile: Profile) {
        // The list may be in another order now.
        keepPlace()
        var user = me
        user.fullName = profile.fullName
        user.imagePath = profile.imagePath
        guard user != me else { return }
        me = user
        users[user.id] = user
        // The names of DMs.
        setChannels(Array(channels.values))
    }
}
