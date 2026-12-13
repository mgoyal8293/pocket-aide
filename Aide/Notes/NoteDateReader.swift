import Foundation

/// What the date words in a note, or in a question about notes, came to.
enum NoteDateReading: Equatable, Sendable {
    /// No date words at all.
    case none
    /// The days the words name, and the words themselves as written.
    case span(NoteSpan, phrase: String)
    /// Words that name a date which cannot be used: one that does not exist ("31 June"), or one
    /// still to come ("tomorrow", "next Friday"). Nothing is guessed in its place.
    case unusable(phrase: String)

    var span: NoteSpan? {
        if case .span(let span, _) = self { return span }
        return nil
    }

    var phrase: String? {
        switch self {
        case .none: return nil
        case .span(_, let phrase), .unusable(let phrase): return phrase
        }
    }
}

/// Reads the day or days a note is about from the owner's own words, always looking back.
///
/// A note records something that already happened, so every date word is resolved backwards
/// from the day it was said: "Tuesday" is the Tuesday just gone, "the 30th" is the most recent
/// 30th that has been, "31st" steps back past months that have no 31st, and "29 February" steps
/// back to a year that had one. This is the only place the direction is decided - nothing
/// corrects its answer afterwards - and it works in whole days, never in moments, so the clock
/// time a note is written at cannot move its date. A date that cannot be used is reported as
/// such, never replaced by a near one.
enum NoteDateReader {
    private static let monthPattern =
        "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"
    private static let weekdayPattern = "sunday|monday|tuesday|wednesday|thursday|friday|saturday"
    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let countWords: [String: Int] = [
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
        "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "a couple of": 2,
    ]
    /// How far back "the 31st" or "29 February" may step to find a day that exists.
    private static let maximumSteps = 12

    /// Reads `text` as said on `today`. `firstWeekday` is the phone's first day of the week
    /// (1 is Sunday), for "last week".
    static func read(_ text: String, today: NoteDay, firstWeekday: Int = 1) -> NoteDateReading {
        locate(text, today: today, firstWeekday: firstWeekday).reading
    }

    /// What `read` finds, and where in `text` its date words are, so they can be told apart from
    /// the rest of the note (an amount, say) by position rather than by searching for them again.
    /// The phrase is the words exactly as written in `text`, commas and capitals included.
    static func locate(_ text: String, today: NoteDay, firstWeekday: Int = 1) -> (reading: NoteDateReading, range: Range<String.Index>?) {
        let lower = text.lowercased()
        // Lowercasing keeps positions for any ordinal text; if it ever did not, the phrase is
        // still given, only without a position.
        let samePositions = lower.utf16.count == text.utf16.count
        for rule in rules {
            guard let match = firstMatch(rule.pattern, in: lower) else { continue }
            let range = samePositions ? Range(match.range, in: text) : nil
            let phrase = range.map { String(text[$0]) } ?? (match.groups[0] ?? "")
            guard let span = rule.resolve(match.groups, today, firstWeekday), span.first <= today else {
                return (.unusable(phrase: phrase), range)
            }
            return (.span(span.ending(atMost: today), phrase: phrase), range)
        }
        return (.none, nil)
    }

    /// `text` without the date words `read` found, for matching what is left.
    static func removing(_ phrase: String?, from text: String) -> String {
        guard let phrase, !phrase.isEmpty, let range = text.range(of: phrase, options: .caseInsensitive) else { return text }
        var result = text
        result.replaceSubrange(range, with: " ")
        return result
    }

    // MARK: Rules, most specific first

    private struct Rule {
        let pattern: String
        /// Nil when the words name a day that cannot be used.
        let resolve: ([String?], NoteDay, Int) -> NoteSpan?
    }

    private static let rules: [Rule] = [
        // 2026-12-03
        Rule(pattern: "\\b(\\d{4})-(\\d{1,2})-(\\d{1,2})\\b") { g, _, _ in
            guard let y = int(g[1]), let m = int(g[2]), let d = int(g[3]), let day = NoteDay(year: y, month: m, day: d) else { return nil }
            return NoteSpan(day: day)
        },
        // 3 December, 3rd of Dec 2026
        Rule(pattern: "\\b(\\d{1,2})(?:st|nd|rd|th)?(?: of)? (\(monthPattern))\\b(?: (\\d{4})\\b)?") { g, today, _ in
            guard let d = int(g[1]), let m = month(g[2]) else { return nil }
            return dayOfMonth(d, month: m, year: int(g[3]), today: today)
        },
        // December 3, Dec 3rd 2026
        Rule(pattern: "\\b(\(monthPattern)) (\\d{1,2})(?:st|nd|rd|th)?\\b(?: (\\d{4})\\b)?") { g, today, _ in
            guard let m = month(g[1]), let d = int(g[2]) else { return nil }
            return dayOfMonth(d, month: m, year: int(g[3]), today: today)
        },
        // in November, last March, November 2025
        Rule(pattern: "\\b(?:in|during|for|last|this past) (\(monthPattern))\\b(?: (\\d{4})\\b)?") { g, today, _ in
            guard let m = month(g[1]) else { return nil }
            return wholeMonth(m, year: int(g[2]), today: today)
        },
        Rule(pattern: "\\b(\(monthPattern)) (\\d{4})\\b") { g, today, _ in
            guard let m = month(g[1]), let y = int(g[2]) else { return nil }
            return wholeMonth(m, year: y, today: today)
        },
        Rule(pattern: "\\bday before yesterday\\b") { _, today, _ in NoteSpan(day: today.adding(days: -2)) },
        Rule(pattern: "\\byesterday\\b") { _, today, _ in NoteSpan(day: today.adding(days: -1)) },
        Rule(pattern: "\\b(?:today|this morning|this afternoon|this evening|tonight)\\b") { _, today, _ in NoteSpan(day: today) },
        // 3 days ago, a week back, two months earlier
        Rule(pattern: "\\b(\\d+|a couple of|an|a|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve) (day|week|month|year)s? (?:ago|back|earlier)\\b") { g, today, _ in
            guard let raw = g[1], let count = Int(raw) ?? countWords[raw], let unit = g[2] else { return nil }
            switch unit {
            case "day": return NoteSpan(day: today.adding(days: -count))
            case "week": return NoteSpan(day: today.adding(days: -7 * count))
            case "month": return NoteSpan.month(of: today.monthsBack(count))
            default: return NoteSpan.year(today.year - count)
            }
        },
        // last week, the previous month, the past year
        Rule(pattern: "\\b(last|previous|past) (week|month|year)\\b") { g, today, firstWeekday in
            let rolling = g[1] == "past"
            switch g[2] ?? "" {
            case "week":
                if rolling { return NoteSpan(first: today.adding(days: -6), last: today) }
                let thisWeekStart = today.adding(days: -((today.weekday - firstWeekday + 7) % 7))
                return NoteSpan(first: thisWeekStart.adding(days: -7), last: thisWeekStart.adding(days: -1))
            case "month":
                if rolling { return NoteSpan(first: today.adding(days: -29), last: today) }
                return NoteSpan.month(of: today.monthsBack(1))
            default:
                if rolling { return NoteSpan(first: today.adding(days: -364), last: today) }
                return NoteSpan.year(today.year - 1)
            }
        },
        Rule(pattern: "\\bthis (week|month|year)\\b") { g, today, firstWeekday in
            switch g[1] ?? "" {
            case "week":
                return NoteSpan(first: today.adding(days: -((today.weekday - firstWeekday + 7) % 7)), last: today)
            case "month":
                return NoteSpan(first: today.firstOfMonth, last: today)
            default:
                return NoteSpan(first: NoteDay(year: today.year, month: 1, day: 1)!, last: today)
            }
        },
        // last Tuesday, on Tuesday, Tuesday
        Rule(pattern: "\\b(?:(last|on|this past|past) )?(\(weekdayPattern))\\b") { g, today, _ in
            guard let name = g[2], let index = weekdays.firstIndex(of: name) else { return nil }
            var back = (today.weekday - (index + 1) + 7) % 7
            if back == 0, g[1] == "last" || g[1] == "this past" || g[1] == "past" {
                back = 7
            }
            return NoteSpan(day: today.adding(days: -back))
        },
        // on the 3rd, the 30th, on 3rd, on the 3
        Rule(pattern: "\\b(?:on (?:the )?|the )(\\d{1,2})(?:st|nd|rd|th)\\b") { g, today, _ in
            guard let d = int(g[1]) else { return nil }
            return mostRecentDayOfMonth(d, today: today)
        },
        Rule(pattern: "\\bon the (\\d{1,2})\\b(?! ?(?:units?|kwh|litres?|liters?|kg|rs|rupees|dollars|am|pm|%))") { g, today, _ in
            guard let d = int(g[1]) else { return nil }
            return mostRecentDayOfMonth(d, today: today)
        },
        // Tried last, so a past date in the same words wins: anything still to come is not a
        // day a note is about.
        Rule(pattern: "\\b(?:tomorrow|day after tomorrow|next (?:week|month|year|\(weekdayPattern)))\\b") { _, _, _ in nil },
    ]

    // MARK: Resolving backwards

    /// The most recent `day` of a month that has been, on or before today. Steps back month by
    /// month - never clamping - so "the 31st" in April is 31 March, not 30 April.
    static func mostRecentDayOfMonth(_ day: Int, today: NoteDay) -> NoteSpan? {
        guard (1...31).contains(day) else { return nil }
        for step in 0..<maximumSteps {
            let month = today.monthsBack(step)
            if let candidate = NoteDay(year: month.year, month: month.month, day: day), candidate <= today {
                return NoteSpan(day: candidate)
            }
        }
        return nil
    }

    /// A named day of a named month. With a year, exactly that day (nil when it does not exist).
    /// Without one, the most recent such day on or before today, stepping back a year at a time
    /// for 29 February.
    static func dayOfMonth(_ day: Int, month: Int, year: Int?, today: NoteDay) -> NoteSpan? {
        if let year {
            return NoteDay(year: year, month: month, day: day).map { NoteSpan(day: $0) }
        }
        for step in 0..<maximumSteps {
            if let candidate = NoteDay(year: today.year - step, month: month, day: day), candidate <= today {
                return NoteSpan(day: candidate)
            }
        }
        return nil
    }

    /// A whole named month: in the given year, or else the most recent one that has begun.
    static func wholeMonth(_ month: Int, year: Int?, today: NoteDay) -> NoteSpan? {
        let resolvedYear = year ?? (month <= today.month ? today.year : today.year - 1)
        guard let first = NoteDay(year: resolvedYear, month: month, day: 1) else { return nil }
        return NoteSpan.month(of: first)
    }

    // MARK: Text

    private static func int(_ text: String?) -> Int? {
        text.flatMap { Int($0) }
    }

    private static func month(_ text: String?) -> Int? {
        guard let text else { return nil }
        let prefixes = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        return prefixes.firstIndex { text.hasPrefix($0) }.map { $0 + 1 }
    }

    private struct Match {
        /// Group 0 is the whole match; a group that took no part is nil.
        let groups: [String?]
        let range: NSRange
    }

    /// Each space in a rule stands for any run of spaces and commas, so "December 3, 2026" and
    /// "3  December" read like "december 3 2026" without the text being rewritten.
    private static func firstMatch(_ pattern: String, in text: String) -> Match? {
        let spaced = pattern.replacingOccurrences(of: " ", with: "[\\s,]+")
        guard let regex = try? NSRegularExpression(pattern: spaced) else { return nil }
        let whole = NSRange(text.startIndex..., in: text)
        guard let result = regex.firstMatch(in: text, range: whole) else { return nil }
        var groups: [String?] = []
        for index in 0..<result.numberOfRanges {
            let range = result.range(at: index)
            if range.location != NSNotFound, let swiftRange = Range(range, in: text) {
                groups.append(String(text[swiftRange]))
            } else {
                groups.append(nil)
            }
        }
        return Match(groups: groups, range: result.range)
    }
}
