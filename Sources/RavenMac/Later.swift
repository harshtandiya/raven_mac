import Foundation

/// The times offered for "later": computed in this Mac's time zone, and sent to the site in its own (`ServerTime.wire`).

/// The site's jobs run every 5 minutes, so a time between would be late. Time zones differ by whole quarter hours.
func roundedUp(_ date: Date) -> Date {
    Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 300).rounded(.up) * 300)
}

private func time(_ hour: Int, daysAfter days: Int, _ now: Date, _ calendar: Calendar) -> Date {
    let day = calendar.date(byAdding: .day, value: days, to: now) ?? now
    return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
}

/// As the web app offers them.
enum ReminderPreset: CaseIterable {
    case twentyMinutes, hour, threeHours, tomorrow, monday

    /// Monday only on a Friday or Saturday: on Sunday that is tomorrow.
    static func offered(at now: Date = .now, calendar: Calendar = .current) -> [ReminderPreset] {
        // Friday is 6, Saturday 7.
        allCases.filter { $0 != .monday || calendar.component(.weekday, from: now) >= 6 }
    }

    func date(from now: Date = .now, calendar: Calendar = .current) -> Date {
        switch self {
        case .twentyMinutes: roundedUp(now + 20 * 60)
        case .hour: roundedUp(now + 3600)
        case .threeHours: roundedUp(now + 3 * 3600)
        case .tomorrow: time(9, daysAfter: 1, now, calendar)
        case .monday: time(9, daysAfter: calendar.component(.weekday, from: now) == 6 ? 3 : 2, now, calendar)
        }
    }

    var title: String {
        let nine = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: .now).map { Clock.shared.time($0) } ?? "9:00"
        return switch self {
        case .twentyMinutes: "In 20 Minutes"
        case .hour: "In 1 Hour"
        case .threeHours: "In 3 Hours"
        case .tomorrow: "Tomorrow at \(nine)"
        case .monday: "Monday at \(nine)"
        }
    }
}

/// The slots of Send Later, by day.
struct ScheduleSection {
    struct Slot {
        var name: String
        var date: Date
        var title: String { "\(name), \(Clock.shared.time(date))" }
    }

    var title: String
    var slots: [Slot]

    /// Today what is still to come, tomorrow, and the site's next working day when that is another one.
    static func list(at now: Date = .now, nextWorkingDay: String? = nil, calendar: Calendar = .current) -> [ScheduleSection] {
        let today = calendar.startOfDay(for: now)
        func section(_ title: String, daysAfter days: Int) -> ScheduleSection {
            ScheduleSection(title: title, slots: [("Morning", 9), ("Afternoon", 13), ("Evening", 18)].compactMap { name, hour in
                let date = time(hour, daysAfter: days, now, calendar)
                return date > now ? Slot(name: name, date: date) : nil
            })
        }
        var sections = [section("Today", daysAfter: 0), section("Tomorrow", daysAfter: 1)]
        // A day on the calendar, "2027-01-04", not a moment: taken as that day here.
        let parts = nextWorkingDay?.split(separator: "-").compactMap { Int($0) } ?? []
        if parts.count == 3,
           let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
           let days = calendar.dateComponents([.day], from: today, to: day).day, days > 1 {
            var style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.abbreviated)
            style.timeZone = calendar.timeZone
            sections.append(section(day.formatted(style), daysAfter: days))
        }
        return sections.filter { !$0.slots.isEmpty }
    }
}

/// "Today, 3:30 PM", "Tomorrow, 9:00 AM", "Fri, 9:00 AM" for the rest of a week, then "3 Feb, 9:00 AM".
func laterText(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
    let day = switch days {
    case 0: "Today"
    case 1: "Tomorrow"
    case -1: "Yesterday"
    case -6...6: date.formatted(.dateTime.weekday(.abbreviated))
    default:
        calendar.isDate(date, equalTo: now, toGranularity: .year)
            ? date.formatted(.dateTime.day().month(.abbreviated)) : date.formatted(.dateTime.day().month(.abbreviated).year())
    }
    return "\(day), \(Clock.shared.time(date))"
}

extension ServerTime {
    /// As the site takes a time: its wall clock, to the second.
    static func wire(_ date: Date, in timeZone: TimeZone) -> String { String(string(from: date, in: timeZone).prefix(19)) }
}
