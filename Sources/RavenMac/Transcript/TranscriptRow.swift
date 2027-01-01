import Foundation
import RavenKit

/// One table row.
struct TranscriptRow: Identifiable, Equatable {
    enum Content: Equatable {
        case day(Date)
        case unread
        /// `isFirst` is false for a message that continues the one above it.
        case message(TranscriptItem, date: Date, isFirst: Bool)
    }

    var id: String
    var content: Content

    var item: TranscriptItem? {
        if case .message(let item, _, _) = content { item } else { nil }
    }

    /// Raven's rule for messages by one author that share a header: each soon after the one above it,
    /// and none long after the first. A message with a thread stands alone.
    private static let gapLimit: TimeInterval = 2 * 60, spanLimit: TimeInterval = 10 * 60

    static func rows(
        for items: [TranscriptItem], in timeZone: TimeZone, firstUnreadID: String?, calendar: Calendar = .current
    ) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        rows.reserveCapacity(items.count + 16)
        var previous: (message: Message, date: Date)?
        var groupStart = Date.distantPast
        var dayEnd = Date.distantPast, dayStart = Date.distantFuture
        var known: Set<String> = []
        // The table needs unique ids, so a repeated one is skipped instead of trusted.
        for item in items where known.insert(item.id).inserted {
            let message = item.message
            let date = ServerDate.parse(message.createdAt, in: timeZone) ?? previous?.date ?? .distantPast
            var isFirst = true
            if date < dayStart || date >= dayEnd {
                let day = calendar.dateInterval(of: .day, for: date)
                dayStart = day?.start ?? date
                dayEnd = day?.end ?? date
                // Named after the message below it. A page that starts on the same day gives it a new name.
                rows.append(TranscriptRow(id: "day \(item.id)", content: .day(date)))
            } else if let previous, previous.message.authorID == message.authorID, previous.message.kind != .system,
                      !previous.message.isThread, !message.isThread {
                isFirst = date.timeIntervalSince(previous.date) > gapLimit || date.timeIntervalSince(groupStart) > spanLimit
            }
            if item.id == firstUnreadID || message.id == firstUnreadID {
                rows.append(TranscriptRow(id: "unread", content: .unread))
                isFirst = true
            }
            if isFirst { groupStart = date }
            rows.append(TranscriptRow(id: "message \(item.id)", content: .message(item, date: date, isFirst: isFirst)))
            previous = (message, date)
        }
        return rows
    }
}

/// Frappe's timestamps ("2026-12-31 19:13:05.123456", fraction optional) have no offset. Parsed once each.
enum ServerDate {
    private struct Key: Hashable {
        var text: String
        var zone: TimeZone
    }
    private static var cache: [Key: Date] = [:]
    private static var calendars: [TimeZone: Calendar] = [:]

    static func parse(_ text: String, in zone: TimeZone) -> Date? {
        let key = Key(text: text, zone: zone)
        if let date = cache[key] { return date }
        guard let date = read(text, in: zone) else { return nil }
        if cache.count > 20_000 { cache = [:] }
        cache[key] = date
        return date
    }

    static func clear() { cache = [:] }

    private static func read(_ text: String, in zone: TimeZone) -> Date? {
        let parts = text.split(whereSeparator: { !$0.isASCII || !$0.isNumber }).map { Int($0) }
        guard parts.count >= 5, let year = parts[0], let month = parts[1], let day = parts[2],
              let hour = parts[3], let minute = parts[4],
              (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60
        else { return nil }
        let second = parts.count > 5 ? min(parts[5] ?? 0, 59) : 0
        let calendar = calendars[zone] ?? {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            calendars[zone] = calendar
            return calendar
        }()
        return calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second))
    }
}
