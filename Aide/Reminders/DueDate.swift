import Foundation

/// A due date read in the phone's time zone. `hasTime` is false for a date with no time of day.
struct DueDate: Equatable, Sendable {
    var date: Date
    var hasTime: Bool
}

enum DueDateCheck: Equatable {
    case valid(DueDate)
    case inPast(DueDate)
    case unreadable
}

/// Reads the due date the model passes to a tool and checks it is still to come.
struct DueDateValidator {
    let calendar: Calendar

    private static let timedFormats = [
        "yyyy-MM-dd'T'HH:mm",
        "yyyy-MM-dd'T'HH:mm:ss",
        "yyyy-MM-dd HH:mm",
        "yyyy-MM-dd HH:mm:ss",
    ]

    func check(_ raw: String, now: Date) -> DueDateCheck {
        guard let due = parse(raw) else { return .unreadable }
        if due.hasTime {
            return due.date < now ? .inPast(due) : .valid(due)
        }
        let today = calendar.startOfDay(for: now)
        return calendar.startOfDay(for: due.date) < today ? .inPast(due) : .valid(due)
    }

    func parse(_ raw: String) -> DueDate? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        for format in Self.timedFormats {
            if let date = formatter(format).date(from: text) {
                return DueDate(date: date, hasTime: true)
            }
        }
        if let date = formatter("yyyy-MM-dd").date(from: text) {
            return DueDate(date: calendar.startOfDay(for: date), hasTime: false)
        }
        // A timestamp with an explicit offset ("2026-12-18T18:00:00-05:00" or "...Z") names an
        // exact moment, so it is taken as given.
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) {
            return DueDate(date: date, hasTime: true)
        }
        return nil
    }

    private func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        formatter.isLenient = false
        return formatter
    }
}

/// How due dates are written for the model and for the owner.
enum DueDateFormat {
    /// "Friday, December 18, 2026 at 6:00 PM", or just the date when there is no time.
    static func spelledOut(_ due: DueDate, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .full
        formatter.timeStyle = due.hasTime ? .short : .none
        return formatter.string(from: due.date)
    }

    /// "6:00 PM" - the time of day only, in the phone's time zone and locale.
    static func timeOfDay(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// "Fri, Dec 18" - a short day, in the phone's time zone and locale.
    static func shortDay(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEEMMMd")
        return formatter.string(from: date)
    }

    /// "2026-12-14T09:05" in the given time zone.
    static func localTimestamp(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return formatter.string(from: date)
    }
}
