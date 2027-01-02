import Foundation
import RavenKit

/// When a written status goes away, as the web app offers it.
enum ClearAfter: CaseIterable {
    case never, halfHour, hour, fourHours, today, week

    var title: String {
        switch self {
        case .never: "Don’t clear"
        case .halfHour: "30 minutes"
        case .hour: "1 hour"
        case .fourHours: "4 hours"
        case .today: "Today"
        case .week: "This week"
        }
    }

    /// nil never ends. A week ends on Sunday night, also on a Sunday.
    func end(from now: Date, calendar: Calendar = .current) -> Date? {
        func night(of date: Date) -> Date? { calendar.date(bySettingHour: 23, minute: 59, second: 59, of: date) }
        switch self {
        case .never: return nil
        case .halfHour: return now.addingTimeInterval(30 * 60)
        case .hour: return now.addingTimeInterval(3600)
        case .fourHours: return now.addingTimeInterval(4 * 3600)
        case .today: return night(of: now)
        case .week:
            // Sunday is 1.
            let left = (8 - calendar.component(.weekday, from: now)) % 7
            return calendar.date(byAdding: .day, value: left, to: now).flatMap(night)
        }
    }
}

extension Session {
    /// The end of the status, while that is still to come.
    private var statusEnd: Date? {
        account.profile.statusExpiresAt.flatMap { ServerDate.parse($0, in: site.timeZone) }.flatMap { $0 > .now ? $0 : nil }
    }

    private var isStatusOver: Bool { account.profile.statusExpiresAt != nil && statusEnd == nil }

    /// An expired status is gone, also while the server has not swept it yet.
    var shownStatus: String { isStatusOver ? "" : account.profile.status }

    /// "Until 3:30 PM", "Until Fri", "Until 3 Dec".
    var statusUntil: String? {
        guard !shownStatus.isEmpty, let end = statusEnd else { return nil }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: .now), to: calendar.startOfDay(for: end)).day ?? 0
        let text = switch days {
        case 0: Clock.shared.time(end)
        case 1...6: end.formatted(.dateTime.weekday(.abbreviated))
        default: end.formatted(.dateTime.day().month(.abbreviated))
        }
        return "Until \(text)"
    }

    /// nil: the status ends at a time that was not chosen here.
    var shownClearAfter: ClearAfter? {
        if !shownStatus.isEmpty {
            guard statusEnd != nil else { return .never }
            return account.clearAfter
        }
        return account.clearAfter ?? .never
    }

    /// The chosen "Clear after" counts from now.
    private func written(_ text: String) -> Profile.Written {
        let end = text.isEmpty ? nil : account.clearAfter?.end(from: .now)
        return .init(text, expiresAt: end.map { ServerTime.string(from: $0, in: site.timeZone) })
    }

    func saveStatus(_ typed: String) {
        let text = AccountStore.limited(typed.trimmingCharacters(in: .whitespacesAndNewlines))
        account.save(.status, written(text))
    }

    /// With no status yet, the choice waits for one.
    func clearStatus(after choice: ClearAfter) {
        let status = shownStatus
        account.clearAfter = choice
        if !status.isEmpty { account.save(.status, written(status)) }
    }
}
