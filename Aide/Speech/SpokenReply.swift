import Foundation

/// What of a reply is read out. Short replies - a done confirmation, a plain answer, a question
/// back - are read in full. A list is shown, not read: only its count line is spoken, as
/// "You have 3 reminders today". An empty reply, or a long one, is not spoken.
///
/// Whatever is read is tidied first: a copied "[Sent: ...]" line, an ISO timestamp, a time zone
/// and the year are never said aloud (`SpokenText.tidy`). The screen keeps the full text.
enum SpokenReply {
    /// Replies longer than this are shown only.
    static let maximumLength = 400

    static func line(for reply: String) -> String? {
        let text = SpokenText.tidy(reply)
        guard !text.isEmpty else { return nil }
        let lines = text.components(separatedBy: "\n")

        if let count = countLine(in: lines) {
            return count
        }

        guard text.count <= maximumLength else { return nil }
        let spoken = lines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.hasPrefix("•") ? String($0.dropFirst()).trimmingCharacters(in: .whitespaces) : $0 }
            .map(endedAsSentence)
            .joined(separator: " ")
        return spoken.isEmpty ? nil : spoken
    }

    /// A list is a line like "3 reminders today:" followed by bullet lines. Returns the spoken
    /// count, or nil when the reply is not a list.
    static func countLine(in lines: [String]) -> String? {
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let first = line.first, first.isNumber, line.hasSuffix(":"),
                  index + 1 < lines.count,
                  lines[index + 1].trimmingCharacters(in: .whitespaces).hasPrefix("•")
            else { continue }
            var count = String(line.dropLast())
            if let open = count.range(of: " (") {
                count = String(count[..<open.lowerBound])
            }
            return "You have \(count)."
        }
        return nil
    }

    private static func endedAsSentence(_ line: String) -> String {
        guard let last = line.last else { return line }
        return ".?!:".contains(last) ? line : line + "."
    }
}

/// Text made fit to be read aloud: no copied send-time line, no ISO timestamp, no time zone, and
/// no year after a date. "Monday, December 14, 2026 at 2:27 AM" is read as "Monday, December 14
/// at 2:27 AM".
enum SpokenText {
    private static let months =
        "(?:January|February|March|April|May|June|July|August|September|October|November|December|Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)"

    private static let removals: [(pattern: String, replacement: String)] = [
        // "December 14, 2026" -> "December 14"
        ("\\b(\(months)\\.? \\d{1,2})(?:st|nd|rd|th)?,? \\d{4}\\b", "$1"),
        // "14 December 2026" -> "14 December"
        ("\\b(\\d{1,2} \(months))\\.?,? \\d{4}\\b", "$1"),
        // "2026-12-14T23:48" or "2026-12-14 23:48"
        ("\\b\\d{4}-\\d{2}-\\d{2}(?:[T ]\\d{2}:\\d{2}(?::\\d{2})?)?(?:Z|[+-]\\d{2}:?\\d{2})?\\b", ""),
        // "UTC+05:30", "GMT-5"
        ("\\b(?:UTC|GMT) ?[+-] ?\\d{1,2}(?::?\\d{2})?\\b", ""),
        // "Asia/Kolkata", "America/Toronto"
        ("\\b(?:Africa|America|Antarctica|Asia|Atlantic|Australia|Europe|Indian|Pacific|Etc)/[A-Za-z_]+(?:/[A-Za-z_]+)?\\b", ""),
    ]

    static func tidy(_ reply: String) -> String {
        var text = ReplyCleanup.withoutSentLine(reply)
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        for removal in removals {
            text = text.replacingOccurrences(of: removal.pattern, with: removal.replacement, options: [.regularExpression, .caseInsensitive])
        }
        // What a removal leaves behind: doubled spaces, a comma before a full stop, an empty bracket.
        text = text
            .replacingOccurrences(of: "\\(\\s*[,;]?\\s*\\)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[ \\t]+([,.;:!?])", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: ",(\\s*[,.])", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// How a reminder is read aloud: the title first, then a short time - "buy medicine, today at
/// 2:27 AM", "call mom, Friday at 6:00 PM", "pay rent, December 28". Never the year, an ISO time
/// or a time zone.
enum SpokenReminder {
    static func title(_ item: ReminderItem) -> String {
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "A reminder with no title" : title
    }

    static func line(_ item: ReminderItem, now: Date, calendar: Calendar, locale: Locale) -> String {
        guard let due = item.due else { return title(item) }
        return "\(title(item)), \(when(due, now: now, calendar: calendar, locale: locale))"
    }

    /// "today at 2:27 AM", "tomorrow", "Friday at 6:00 PM", "December 28 at 9:00 AM".
    static func when(_ due: DueDate, now: Date, calendar: Calendar, locale: Locale) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: due.date)).day ?? 0
        let day: String
        switch days {
        case 0: day = "today"
        case 1: day = "tomorrow"
        case -1: day = "yesterday"
        case 2...6: day = formatted(due.date, template: "EEEE", calendar: calendar, locale: locale)
        default: day = formatted(due.date, template: "MMMMd", calendar: calendar, locale: locale)
        }
        guard due.hasTime else { return day }
        let time = DueDateFormat.timeOfDay(due.date, calendar: calendar, locale: locale)
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        return "\(day) at \(time)"
    }

    private static func formatted(_ date: Date, template: String, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}
