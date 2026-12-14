import Foundation

/// The commonest commands, recognised by code before the model is asked: a reminder at a time,
/// a note, today's reminders, "when did I last ...", "when was that?" after a note,
/// "export my notes", and news ("news", "news about X", "news sources", "add news from X",
/// "remove X"). Anything it cannot read completely goes to the model as before, so a
/// sentence is never half-understood here.
enum FastCommand: Equatable {
    /// `due` is local time as yyyy-MM-dd'T'HH:mm, or yyyy-MM-dd for a day with no time.
    case remind(title: String, due: String)
    case note(String)
    case todaysReminders
    case lastTime(subject: String)
    case whenWasThat
    case exportNotes
    /// "news", "what's the news", "news about cricket"; `topic` nil for the top stories.
    case news(topic: String?)
    case newsSources
    /// "add news from BBC": a publisher's name or its website, as he said it.
    case addNewsSource(String)
    /// "remove Google News": the source's name as he said it.
    case removeNewsSource(String)
}

enum FastPath {
    static func parse(_ raw: String, now: Date, calendar: Calendar) -> FastCommand? {
        let text = raw
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        let bare = lower.trimmingCharacters(in: CharacterSet(charactersIn: ".!?").union(.whitespaces))

        if let body = noteBody(text) {
            return .note(body)
        }
        if matchesWhole(bare, todaysRemindersPatterns) {
            return .todaysReminders
        }
        if matchesWhole(bare, whenWasThatPatterns) {
            return .whenWasThat
        }
        if matchesWhole(bare, exportPatterns) {
            return .exportNotes
        }
        if let subject = capture(bare, lastTimePatterns), !NoteMatcher.queryWords(subject).isEmpty {
            return .lastTime(subject: subject)
        }
        if let newsCommand = news(text) {
            return newsCommand
        }
        if let reminder = reminder(text, now: now, calendar: calendar) {
            return reminder
        }
        return nil
    }

    // MARK: Notes

    private static let notePrefixes = [
        "note to self:", "note to self -", "note to self",
        "notes:", "note:", "note -", "note down", "note that", "note",
        "please remember that", "remember that", "please remember", "remember",
    ]

    /// What follows "note:", "note", "note down", "note that" or "remember that" at the start of
    /// a message, as he wrote it; nil when the message does not start with one. "Remember to
    /// ..." is a reminder, not a note.
    static func noteBody(_ raw: String) -> String? {
        let text = raw
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        for prefix in notePrefixes where lower.hasPrefix(prefix) {
            let rest = text.dropFirst(prefix.count)
            if !prefix.hasSuffix(":") && !prefix.hasSuffix("-"), let next = rest.first, !next.isWhitespace && next != ":" {
                continue // "notebook", "noted", "notes"
            }
            // "remember to call mom" is a reminder; "remember my car number is ..." is a note.
            if prefix.hasSuffix("remember"), rest.lowercased().trimmingCharacters(in: .whitespaces).hasPrefix("to ") {
                continue
            }
            let body = rest.drop { $0.isWhitespace || $0 == ":" || $0 == "-" }
            let trimmed = String(body).trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    private static let lastTimePatterns = [
        "^when did (?:i|we) last (.+)$",
        "^when was the last time (?:i|we) (.+)$",
        "^when did (?:i|we) (.+) last$",
    ]

    private static let whenWasThatPatterns = [
        "^(?:and )?(?:so )?(?:when|what day|which day|what date) was (?:that|it|this)(?: again)?$",
        "^when did (?:i|we) do (?:that|it)$",
        "^when was that note$",
    ]

    private static let exportPatterns = [
        "^(?:please )?(?:export|back ?up|copy) (?:all )?(?:of )?my notes(?: now)?(?: to files)?$",
        "^export notes$",
    ]

    // MARK: News

    private static let newsPatterns = [
        "^(?:please )?(?:show|give|get|read|tell)(?: me)? (?:the |today's |some )?(?:latest |top |today's )?(?:news|headlines)(?: today| now| please)?$",
        "^(?:the |today's )?(?:latest |top )?(?:news|headlines)(?: today| now| please)?$",
        "^what(?:'s| is| are) (?:the )?(?:latest |top )?(?:news|headlines)(?: today| now)?$",
        "^any (?:news|headlines)(?: today)?$",
    ]

    private static let newsTopicPatterns = [
        "^(?:please )?(?:show|give|get|read|tell)(?: me)? (?:the |some )?(?:latest |top )?(?:news|headlines|stories) (?:about|on|from|regarding|for) (.+)$",
        "^(?:the )?(?:latest |top )?(?:news|headlines|stories) (?:about|on|regarding|for) (.+)$",
        "^what(?:'s| is) the (?:latest )?news (?:about|on|regarding|for) (.+)$",
        "^any news (?:about|on) (.+)$",
        // "cricket news", "stock market news": one to three words before "news".
        "^(?:latest )?((?:[\\p{L}\\p{N}'&-]+ ){0,2}[\\p{L}\\p{N}'&-]+) news$",
    ]

    private static let newsSourcesPatterns = [
        "^(?:show |list |what are |which are |which |what )?(?:my |the )?news sources$",
        "^where (?:do you get|does) (?:my |the )?news come from$",
        "^where do you get (?:my |the )?news(?: from)?$",
    ]

    private static let addSourcePatterns = [
        "^(?:please )?(?:add|include|also get) (?:news|headlines) from (.+)$",
        "^(?:please )?add (.+?) to (?:my |the )?news(?: sources)?$",
        "^(?:please )?add (.+?) as (?:a )?news source$",
        "^(?:please )?add news source (.+)$",
    ]

    private static let removeSourcePatterns = [
        "^(?:please )?(?:remove|drop|delete) (?:news|headlines) from (.+)$",
        "^(?:please )?(?:stop|no more) (?:news|headlines) from (.+)$",
        "^(?:please )?(?:remove|drop|delete) (.+?) from (?:my |the )?news(?: sources)?$",
        "^(?:please )?(?:remove|drop|delete) (?:the )?news source (.+)$",
        "^(?:please )?(?:remove|drop) (.+ news)$",
    ]

    /// Words before "news" that ask for the news rather than name a topic ("the news",
    /// "today's news"), or that make the sentence something else ("delete the news").
    private static let notTopics: Set<String> = [
        "the", "latest", "top", "today's", "any", "some", "my", "more", "the latest", "the top",
        "show", "show me", "give me", "get", "get me", "read", "read me", "tell me", "what's the", "what is the",
        "get the", "show me the", "give me the", "read the", "tell me the", "show the", "breaking",
    ]

    /// First words that make "... news" a sentence about something else, not a topic.
    private static let notTopicStarts: Set<String> = [
        "delete", "remove", "drop", "move", "add", "note", "remind", "when", "what", "did", "do", "is", "are",
        "was", "check", "watch", "stop", "no", "i", "it", "that", "this", "save",
    ]

    /// Words that make "... news" a remark ("great news", "so much bad news"), not a topic.
    private static let remarkWords: Set<String> = [
        "good", "great", "bad", "sad", "big", "fake", "awesome", "amazing", "wonderful", "terrible", "horrible",
        "fantastic", "excellent", "nice", "cool", "brilliant", "happy", "best", "worst", "better", "worse",
        "such", "so", "very", "really", "much", "old", "no", "that", "this", "your", "his", "her", "our",
        "their", "exciting", "shocking", "awful", "lovely", "welcome", "sweet", "fun", "funny", "interesting",
    ]

    /// News commands, matched without regard to case; names and topics keep the owner's own case.
    static func news(_ text: String) -> FastCommand? {
        let bare = text.trimmingCharacters(in: CharacterSet(charactersIn: ".!?").union(.whitespaces))
        if matchesWhole(bare, newsSourcesPatterns, caseInsensitive: true) {
            return .newsSources
        }
        if let name = capture(bare, addSourcePatterns, caseInsensitive: true).flatMap(sourceName) {
            return .addNewsSource(name)
        }
        if let name = capture(bare, removeSourcePatterns, caseInsensitive: true).flatMap(sourceName),
           !["news", "the news"].contains(name.lowercased()) {
            return .removeNewsSource(name)
        }
        if matchesWhole(bare, newsPatterns, caseInsensitive: true) {
            return .news(topic: nil)
        }
        guard let topic = capture(bare, newsTopicPatterns, caseInsensitive: true) else { return nil }
        let cleaned = topic.trimmingCharacters(in: CharacterSet(charactersIn: " .,"))
        let lower = cleaned.lowercased()
        if notTopics.contains(lower) {
            return .news(topic: nil)
        }
        let words = lower.split(separator: " ").map(String.init)
        if let first = words.first, notTopicStarts.contains(first) {
            return nil
        }
        // "That's great news", "good news": a remark about news, left to the model.
        if words.contains(where: { $0.contains("'") || remarkWords.contains($0) }) {
            return nil
        }
        return cleaned.isEmpty ? nil : .news(topic: cleaned)
    }

    /// The name as he said it, without a leading "the" (except where it is part of the name).
    private static func sourceName(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        let lower = name.lowercased()
        if lower.hasPrefix("the "), NewsDirectory.source(named: name) == nil || lower == "the news" {
            name = String(name.dropFirst(4))
        }
        return name.isEmpty ? nil : name
    }

    // MARK: Today's reminders

    private static let todaysRemindersPatterns = [
        "^(?:please )?(?:show|list|read|give|tell)(?: me)? (?:my |all )?today's reminders$",
        "^(?:please )?(?:show|list|read|give|tell)(?: me)? (?:my |all )?reminders (?:for |due )?today$",
        "^(?:my )?today's reminders$",
        "^(?:my )?reminders (?:for )?today$",
        "^what(?:'s| is) due today$",
        "^what reminders do i have today$",
        "^what do i have (?:due )?today$",
        "^any reminders today$",
    ]

    // MARK: Reminders at a time

    /// "remind me to X at Y", "remind me to X tomorrow at Y", "remind me at Y to X". Only when
    /// every word after the title reads as a day and/or a time; otherwise nil.
    static func reminder(_ text: String, now: Date, calendar: Calendar) -> FastCommand? {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let lowered = words.map { $0.lowercased() }
        var start = 0
        if lowered.first == "please" { start = 1 }
        guard lowered.count > start + 3, lowered[start] == "remind", lowered[start + 1] == "me" else { return nil }
        let rest = Array(words[(start + 2)...])
        let restLower = rest.map { $0.lowercased() }

        if restLower.first == "to" {
            // remind me to TITLE WHEN - the longest "when" that reads completely wins.
            let body = Array(rest.dropFirst())
            for split in 1..<max(body.count, 1) {
                let title = body[..<split].joined(separator: " ")
                let when = body[split...].map { $0.lowercased() }
                switch WhenWords.reading(Array(when), now: now, calendar: calendar) {
                case .due(let due):
                    return clean(title).map { .remind(title: $0, due: due) }
                case .uncertain:
                    // Read completely but unclear ("on Monday" on a Monday): a shorter time
                    // clause must not win instead - the model decides.
                    return nil
                case .unreadable:
                    continue
                }
            }
            return nil
        }
        // remind me WHEN to TITLE
        guard let to = restLower.firstIndex(of: "to"), to > 0, to < rest.count - 1,
              case .due(let due) = WhenWords.reading(Array(restLower[..<to]), now: now, calendar: calendar)
        else { return nil }
        return clean(rest[(to + 1)...].joined(separator: " ")).map { .remind(title: $0, due: due) }
    }

    private static func clean(_ title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",")))
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: Text

    private static func matchesWhole(_ text: String, _ patterns: [String], caseInsensitive: Bool = false) -> Bool {
        let options: String.CompareOptions = caseInsensitive ? [.regularExpression, .caseInsensitive] : .regularExpression
        return patterns.contains { text.range(of: $0, options: options) != nil }
    }

    private static func capture(_ text: String, _ patterns: [String], caseInsensitive: Bool = false) -> String? {
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: text)
            else { continue }
            return String(text[range]).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }
}

/// The day and time words at the end of "remind me to ..." - "at 7pm", "tomorrow at 7:30 pm",
/// "on Friday at 18:00", "tonight", "today at noon" - turned into the local due text the
/// reminder tool takes. Anything else, or anything uncertain, is nil and goes to the model.
enum WhenWords {
    enum Reading: Equatable {
        case due(String)
        /// Every word was read, but the day is unclear; the model decides.
        case uncertain
        /// Not day and time words.
        case unreadable
    }

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    static func read(_ raw: [String], now: Date, calendar: Calendar) -> String? {
        if case .due(let due) = reading(raw, now: now, calendar: calendar) { return due }
        return nil
    }

    static func reading(_ raw: [String], now: Date, calendar: Calendar) -> Reading {
        var words = raw.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?")) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return .unreadable }

        var dayOffset: Int?
        var weekday: Int?
        var time: (hour: Int, minute: Int)?
        var tonight = false

        while !words.isEmpty {
            let word = words.removeFirst()
            switch word {
            case "today":
                guard dayOffset == nil, weekday == nil else { return .unreadable }
                dayOffset = 0
            case "tonight":
                guard dayOffset == nil, weekday == nil else { return .unreadable }
                dayOffset = 0
                tonight = true
            case "tomorrow":
                guard dayOffset == nil, weekday == nil else { return .unreadable }
                dayOffset = 1
            case "on":
                guard let next = words.first, let index = weekdays.firstIndex(of: next), weekday == nil, dayOffset == nil else { return .unreadable }
                words.removeFirst()
                weekday = index + 1
            case "at":
                guard time == nil, !words.isEmpty else { return .unreadable }
                var candidate = words.removeFirst()
                if let next = words.first, next == "am" || next == "pm" {
                    candidate += words.removeFirst()
                }
                if candidate == "noon" {
                    time = (12, 0)
                } else if candidate == "midnight" {
                    return .unreadable
                } else {
                    guard let parsed = ReminderMatcher.parseTime(candidate) else { return .unreadable }
                    time = parsed
                }
            default:
                if let index = weekdays.firstIndex(of: word), weekday == nil, dayOffset == nil {
                    weekday = index + 1
                } else {
                    return .unreadable
                }
            }
        }

        if tonight && time == nil {
            time = (20, 0)
        }
        if let chosen = time, tonight, chosen.hour < 12 {
            time = (chosen.hour + 12, chosen.minute) // "tonight at 9:30" is evening, as said
            if chosen.hour == 0 { return .unreadable }
        }

        let today = calendar.startOfDay(for: now)
        let day: Date
        if let dayOffset {
            day = calendar.date(byAdding: .day, value: dayOffset, to: today)!
        } else if let weekday {
            let current = calendar.component(.weekday, from: today)
            let ahead = (weekday - current + 7) % 7
            // Today's own weekday name is unclear (today, or a week on?) - the model decides.
            guard ahead > 0 else { return .uncertain }
            day = calendar.date(byAdding: .day, value: ahead, to: today)!
        } else {
            // A time alone means today, but only while it is still to come.
            guard let time else { return .unreadable }
            guard let at = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: today), at > now else {
                return .uncertain
            }
            day = today
        }

        let ymd = calendar.dateComponents([.year, .month, .day], from: day)
        var due = String(format: "%04d-%02d-%02d", ymd.year ?? 0, ymd.month ?? 0, ymd.day ?? 0)
        if let time {
            due += String(format: "T%02d:%02d", time.hour, time.minute)
        }
        return .due(due)
    }
}
