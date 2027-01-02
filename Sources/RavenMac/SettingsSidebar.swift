import Observation
import SwiftUI

extension SettingsPane {
    /// In the sidebar's order. The stored value of the last pane is the raw value.
    enum Kind: String, CaseIterable {
        case profile, general, appearance, channels, notifications, account

        var title: String { rawValue.capitalized }
        var symbol: String {
            switch self {
            case .profile: "person.fill"
            case .general: "gearshape.fill"
            case .appearance: "circle.lefthalf.filled"
            case .channels: "number"
            case .notifications: "bell.fill"
            case .account: "key.fill"
            }
        }
        var tint: Color {
            switch self {
            case .profile: Theme.tileBlue
            case .general: Theme.tileGray
            case .appearance: Theme.tileViolet
            case .channels: Theme.tileGreen
            case .notifications: Theme.tileRose
            case .account: Theme.tileOrange
            }
        }

        /// What search finds in this pane. `checkSettings` looks for each name on the pane itself.
        var settings: [Setting] {
            switch self {
            case .profile: [
                .init("Photo"), .init("Full name"), .init("Phone"), .init("Availability"), .init("Status"), .init("Clear after"),
            ]
            case .general: [
                .init("Return key"), .init("Quick reactions", also: "emoji"),
                .init("Send read receipts", needsLogin: true),
                .init("Open the last channel automatically", needsLogin: true),
                .init("Open the last direct message automatically", needsLogin: true),
                .init("Open Raven at login"), .init("Check for updates automatically"),
            ]
            case .appearance: [
                .init("Appearance", also: "light dark theme"), .init("Time format", also: "12-hour 24-hour clock", needsLogin: true),
            ]
            case .channels: [
                .init("Only channels with recent activity"), .init("Only channels I have joined"), .init("Sort channels by"),
            ]
            case .notifications: [
                .init("Notifications", also: "banner alert"), .init("Direct messages", also: "DM"), .init("Mentions"),
                .init("Thread replies"), .init("Reactions to my messages", also: "emoji"), .init("Play a sound", also: "mute silent"),
            ]
            case .account: [
                .init("Site"), .init("Raven version"), .init("Password"), .init("Other devices"), .init("Log Out"),
                .init("More settings on the web"),
            ]
            }
        }

        /// Logged out, these panes only ask to log in.
        private var needsLogin: Bool { self == .profile || self == .channels || self == .account }

        /// The panes that `query` finds by their title or by a setting in them, with the names of those settings.
        static func found(_ query: String, isLoggedIn: Bool) -> [(kind: Kind, settings: [String])] {
            let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return allCases.map { ($0, []) } }
            return allCases.compactMap { kind in
                let names = kind.settings
                    .filter { isLoggedIn || !(kind.needsLogin || $0.needsLogin) }
                    .filter { "\($0.name) \($0.also)".localizedStandardContains(query) }
                    .map(\.name)
                return names.isEmpty && !kind.title.localizedStandardContains(query) ? nil : (kind, names)
            }
        }
    }

    struct Setting {
        let name: String
        /// Other words that find it. Not shown.
        let also: String
        let needsLogin: Bool

        init(_ name: String, also: String = "", needsLogin: Bool = false) {
            (self.name, self.also, self.needsLogin) = (name, also, needsLogin)
        }
    }
}

/// Back and forward through the panes of the Settings window, and what the menu bar needs to know about it.
@Observable
final class SettingsNavigation {
    private(set) var back: [SettingsPane.Kind] = []
    private(set) var forward: [SettingsPane.Kind] = []
    @ObservationIgnored private var current: SettingsPane.Kind?
    /// Then ⌘[, ⌘] and ⌘F are about this window and not the main one.
    var isInFront = false
    /// Goes up with each "Find…", which puts the keyboard into the search field.
    var findRequests = 0

    /// The pane on screen, however it got there. After a step it is the current one already.
    func visit(_ pane: SettingsPane.Kind) {
        if let current, current != pane {
            back.append(current)
            forward = []
        }
        current = pane
    }

    func goBack() { step(from: \.back, to: \.forward) }
    func goForward() { step(from: \.forward, to: \.back) }

    func reset() {
        (back, forward, current) = ([], [], nil)
        isInFront = false
    }

    private func step(
        from: ReferenceWritableKeyPath<SettingsNavigation, [SettingsPane.Kind]>,
        to: ReferenceWritableKeyPath<SettingsNavigation, [SettingsPane.Kind]>
    ) {
        guard let current, let next = self[keyPath: from].popLast() else { return }
        self[keyPath: to].append(current)
        self.current = next
        LocalSettings.store.set(next.rawValue, forKey: LocalSettings.paneKey)
    }
}

/// The panes, or those that search found, each with the settings it was found by.
struct SettingsSidebar: View {
    @Binding var pane: SettingsPane.Kind
    let query: String
    let found: [(kind: SettingsPane.Kind, settings: [String])]

    /// A setting that search found has a row of its own, which opens its pane.
    private enum Row: Hashable {
        case pane(SettingsPane.Kind)
        case setting(SettingsPane.Kind, String)
    }

    var body: some View {
        List(selection: Binding<Row?> { .pane(pane) } set: { row in
            switch row {
            case .pane(let kind), .setting(let kind, _): pane = kind
            case nil: break
            }
        }) {
            ForEach(found, id: \.kind) { result in
                Label {
                    Text(result.kind.title)
                } icon: {
                    SettingsTile(kind: result.kind)
                }
                .font(.body)
                .frame(minHeight: 24)
                .tag(Row.pane(result.kind))
                ForEach(result.settings, id: \.self) { name in
                    Label {
                        Text(name)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            // Whole names: a sidebar cuts them to one line otherwise.
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        // The place of a square, so the names start where the titles do.
                        Color.clear.frame(width: 20, height: 1)
                    }
                    .tag(Row.setting(result.kind, name))
                }
            }
        }
        // Small rows, so that a setting's name takes only its own height. A pane's row is made as tall as before.
        .environment(\.sidebarRowSize, .small)
        .overlay {
            if found.isEmpty { ContentUnavailableView.search(text: query) }
        }
    }
}

/// The white symbol on a colored square, as in System Settings. Apple has no control for it.
private struct SettingsTile: View {
    let kind: SettingsPane.Kind

    var body: some View {
        Image(systemName: kind.symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(kind.tint.gradient, in: .rect(cornerRadius: 5, style: .continuous))
            .accessibilityHidden(true)
    }
}
