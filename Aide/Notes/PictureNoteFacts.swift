import Foundation

/// A code or amount found in text, exactly as written there.
struct FoundText: Equatable, Hashable, Sendable {
    let text: String
    let source: FactSource
}

/// A date found in text: the day it means, what kind of date it is, and its words exactly as
/// written ("31 Dec", "31/12/2026").
struct FoundDate: Equatable, Hashable, Sendable {
    let day: NoteDay
    let kind: ItemDateKind
    let phrase: String
    let source: FactSource
}

/// What code found in a picture's text and the owner's words.
struct ItemFacts: Equatable, Hashable, Sendable {
    var code: FoundText?
    var amount: FoundText?
    var date: FoundDate?
}

/// Finds a coupon or promo code, an amount and the dates (expiry, valid till, due) in the text read
/// from a picture and in the owner's words - all in code. The model never supplies one of these;
/// every one is copied from the text it was found in, and `checked` throws out any that is not.
enum PictureNoteFacts {
    // MARK: Finding

    /// The facts in `picture` (the recognised text) and `words` (his message). A code and an amount
    /// come from the picture first and his words fill a gap; a date he names as an expiry or due
    /// date wins over the picture's, since he is saying it to correct or add it.
    static func find(picture: String, words: String, today: NoteDay, dayFirst: Bool) -> ItemFacts {
        var facts = ItemFacts()
        facts.code = code(in: picture).map { FoundText(text: $0, source: .picture) }
            ?? code(in: words).map { FoundText(text: $0, source: .words) }
        facts.amount = amount(in: picture).map { FoundText(text: $0, source: .picture) }
            ?? amount(in: words).map { FoundText(text: $0, source: .words) }

        let spoken = itemDate(in: words, source: .words, today: today, dayFirst: dayFirst)
        let read = itemDate(in: picture, source: .picture, today: today, dayFirst: dayFirst)
        if let spoken, spoken.kind != .date {
            facts.date = spoken
        } else {
            facts.date = read ?? spoken
        }
        return facts
    }

    // MARK: Codes

    private static let codeCues = "\\b(?:code|coupon|promo|voucher|offer|discount|cashback|off)\\b|%"
    private static let notCodes: Set<String> = ["here", "below", "above", "now", "only", "valid", "apply", "applied", "copy", "copied"]

    /// The coupon or promo code in `text`, as written: after "code", "use" or "apply", or - when the
    /// text speaks of a code or an offer - a word of capitals and digits such as UBER50.
    static func code(in text: String) -> String? {
        let keyed = "(?:promo |coupon |voucher |discount |referral |offer |gift )?code\\s*(?:is\\s+|:|-|\u{2013})?\\s*([A-Za-z0-9][A-Za-z0-9-]{2,23}[A-Za-z0-9])\\b"
        for found in matches(keyed, in: text, caseInsensitive: true) {
            if let token = found.groups[1], isCode(token) { return token }
        }
        let used = "\\b(?:use|apply|enter|redeem)\\s+(?:code\\s+)?([A-Z0-9][A-Z0-9-]{2,23}[A-Z0-9])\\b"
        for found in matches(used, in: text, caseInsensitive: false) {
            if let token = found.groups[1], isCode(token) { return token }
        }
        guard has(codeCues, text) else { return nil }
        let standalone = "\\b(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*[0-9])[A-Z0-9]{5,20}\\b"
        return matches(standalone, in: text, caseInsensitive: false).first?.groups[0]
    }

    /// A code has a digit, or is written in capitals; ordinary words after "code" are not one.
    private static func isCode(_ token: String) -> Bool {
        guard !notCodes.contains(token.lowercased()) else { return false }
        let letters = token.filter(\.isLetter)
        let digits = token.filter(\.isNumber)
        if letters.isEmpty { return digits.count >= 6 }
        return !digits.isEmpty || (letters == letters.uppercased() && letters.count >= 4)
    }

    // MARK: Amounts

    /// The first amount in `text`, as written: "$10", "₹150", "Rs. 200", "20% off", "500 rupees".
    static func amount(in text: String) -> String? {
        let patterns = [
            "(?:[$\u{20B9}\u{20AC}\u{00A3}]\\s?|\\b(?:rs\\.?|inr|usd|cad)\\s?)\\d[\\d,]*(?:\\.\\d{1,2})?",
            "\\b\\d{1,3}(?:\\.\\d+)?\\s?%(?:\\s?off)?",
            "\\b\\d[\\d,]*(?:\\.\\d{1,2})?\\s?(?:rs|inr|rupees|dollars)\\b",
        ]
        var best: (location: Int, text: String)?
        for pattern in patterns {
            if let found = matches(pattern, in: text, caseInsensitive: true).first,
               let value = found.groups[0], best == nil || found.location < best!.location {
                best = (found.location, value.trimmingCharacters(in: .whitespaces))
            }
        }
        return best?.text
    }

    // MARK: Dates

    private static let monthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let month =
        "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"

    /// A date written in `text`, where it is, and what day it means.
    struct DateMention: Equatable {
        let day: NoteDay
        let phrase: String
        let range: NSRange
    }

    /// Every date written in `text`, in order. A date with no year is the next one on or after
    /// `today` - an expiry or a due date is still to come. "05/06/2026" is read day first unless
    /// `dayFirst` is false; a day over 12 settles it either way.
    static func dates(in text: String, today: NoteDay, dayFirst: Bool) -> [DateMention] {
        var found: [DateMention] = []
        func accept(_ day: NoteDay?, _ match: Match) {
            guard let day, let phrase = match.groups[0],
                  !found.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 })
            else { return }
            found.append(DateMention(day: day, phrase: phrase, range: match.range))
        }
        // 2026-12-31
        for match in matches("\\b(\\d{4})-(\\d{1,2})-(\\d{1,2})\\b", in: text, caseInsensitive: true) {
            accept(day(year: match.int(1), month: match.int(2), day: match.int(3)), match)
        }
        // 31/12/2026, 31-12-26, 31.12.2026
        for match in matches("\\b(\\d{1,2})[/.-](\\d{1,2})[/.-](\\d{4}|\\d{2})\\b", in: text, caseInsensitive: true) {
            guard let first = match.int(1), let second = match.int(2), let rawYear = match.int(3) else { continue }
            let year = rawYear < 100 ? 2000 + rawYear : rawYear
            let dayFirstHere = first > 12 || (second <= 12 && dayFirst)
            let dayNumber = dayFirstHere ? first : second
            let monthNumber = dayFirstHere ? second : first
            accept(day(year: year, month: monthNumber, day: dayNumber), match)
        }
        // 31 Dec, 31st December 2026, 31-Dec-26
        for match in matches("\\b(\\d{1,2})(?:st|nd|rd|th)?[ -]?(?:of )?\(month)\\.?(?:[ ,-]+(\\d{4}|'\\d{2}))?\\b", in: text, caseInsensitive: true) {
            accept(named(day: match.int(1), month: match.groups[2], year: match.groups[3], today: today), match)
        }
        // Dec 31, December 31st, 2026
        for match in matches("\\b\(month)\\.?[ -]?(\\d{1,2})(?:st|nd|rd|th)?\\b(?:,? ?(\\d{4})\\b)?", in: text, caseInsensitive: true) {
            accept(named(day: match.int(2), month: match.groups[1], year: match.groups[3], today: today), match)
        }
        // today, tomorrow
        for match in matches("\\b(today|tomorrow)\\b", in: text, caseInsensitive: true) {
            accept(today.adding(days: match.groups[1]?.lowercased() == "tomorrow" ? 1 : 0), match)
        }
        return found.sorted { $0.range.location < $1.range.location }
    }

    /// The day one date phrase means, read alone - for checking a stored date against its words.
    static func day(of phrase: String, today: NoteDay, dayFirst: Bool) -> NoteDay? {
        let all = dates(in: phrase, today: today, dayFirst: dayFirst)
        guard all.count == 1, all[0].phrase == phrase.trimmingCharacters(in: .whitespaces) else { return nil }
        return all[0].day
    }

    /// The date an item is about: one introduced by "expires", "valid till", "due" and the like
    /// (the first such); else the only date; else the latest one. Dates his words give for the
    /// reminder itself ("remind me on 28 Dec") are not the item's date.
    static func itemDate(in text: String, source: FactSource, today: NoteDay, dayFirst: Bool) -> FoundDate? {
        let mentions = dates(in: text, today: today, dayFirst: dayFirst)
            .filter { source == .picture || !isReminderDay($0, in: text) }
        guard !mentions.isEmpty else { return nil }
        let kinded = mentions.map { (mention: $0, kind: kind(before: $0.range, in: text)) }
        if let first = kinded.first(where: { $0.kind != .date }) {
            return FoundDate(day: first.mention.day, kind: first.kind, phrase: first.mention.phrase, source: source)
        }
        let chosen = mentions.count == 1 ? mentions[0] : mentions.max { $0.day < $1.day }!
        return FoundDate(day: chosen.day, kind: .date, phrase: chosen.phrase, source: source)
    }

    /// A date his words give as the reminder's own day: "remind me on 28 Dec".
    static func isReminderDay(_ mention: DateMention, in text: String) -> Bool {
        let before = window(before: mention.range, in: text, length: 24).lowercased()
        return has("\\b(?:remind(?: me)?|reminder|alert me|notify me)(?: (?:on|for|by))?\\s*$", before)
    }

    private static func kind(before range: NSRange, in text: String) -> ItemDateKind {
        let before = window(before: range, in: text, length: 32).lowercased()
        let cues: [(ItemDateKind, String)] = [
            (.validTill, "valid(?:ity)?(?: (?:till|until|upto|up to|thru|through|to|before))?"),
            (.expires, "expir\\w*|exp\\b\\.?|use by|use before|redeem by|best before|offer ends|ends(?: on)?"),
            (.due, "due(?: date| on| by)?|pay by|payment due|last date"),
        ]
        var best: (ItemDateKind, Int)?
        for (kind, cue) in cues {
            for found in matches("\\b(?:\(cue))", in: before, caseInsensitive: true) where best == nil || found.location > best!.1 {
                best = (kind, found.location)
            }
        }
        return best?.0 ?? .date
    }

    private static func window(before range: NSRange, in text: String, length: Int) -> String {
        let ns = text as NSString
        let start = max(0, range.location - length)
        return ns.substring(with: NSRange(location: start, length: range.location - start))
    }

    private static func day(year: Int?, month: Int?, day: Int?) -> NoteDay? {
        guard let year, let month, let day else { return nil }
        return NoteDay(year: year, month: month, day: day)
    }

    private static func named(day rawDay: Int?, month rawMonth: String?, year rawYear: String?, today: NoteDay) -> NoteDay? {
        guard let dayNumber = rawDay, let rawMonth,
              let index = monthNames.firstIndex(of: String(rawMonth.lowercased().prefix(3)))
        else { return nil }
        let monthNumber = index + 1
        if let rawYear {
            let digits = rawYear.filter(\.isNumber)
            guard let value = Int(digits) else { return nil }
            return NoteDay(year: digits.count == 2 ? 2000 + value : value, month: monthNumber, day: dayNumber)
        }
        // No year: the next time that day comes round, today included.
        for year in today.year...(today.year + 4) {
            if let candidate = NoteDay(year: year, month: monthNumber, day: dayNumber), candidate >= today {
                return candidate
            }
        }
        return nil
    }

    /// Whether a short "05/06" reads day first here: everywhere but the United States.
    static func readsDayFirst(_ locale: Locale) -> Bool {
        locale.region?.identifier != "US"
    }

    // MARK: Never invented

    /// The facts with any that is not written in its own source taken out: a code or amount must
    /// appear in the text it came from, and a date's words must appear there and still read as the
    /// same day. Run on every fact before a reply shows it.
    static func checked(_ facts: ItemFacts, picture: String, words: String, savedDay: NoteDay, dayFirst: Bool) -> ItemFacts {
        func source(_ from: FactSource) -> String { from == .picture ? picture : words }
        var kept = ItemFacts()
        if let code = facts.code, contains(source(code.source), code.text) {
            kept.code = code
        }
        if let amount = facts.amount, contains(source(amount.source), amount.text) {
            kept.amount = amount
        }
        if let date = facts.date, contains(source(date.source), date.phrase),
           day(of: date.phrase, today: savedDay, dayFirst: dayFirst) == date.day {
            kept.date = date
        }
        return kept
    }

    /// Whether `value` is written in `text`, ignoring case and runs of spaces.
    static func contains(_ text: String, _ value: String) -> Bool {
        let wanted = squeezed(value)
        guard !wanted.isEmpty else { return false }
        return squeezed(text).range(of: wanted, options: [.caseInsensitive]) != nil
    }

    private static func squeezed(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: Regular expressions

    struct Match {
        let range: NSRange
        let groups: [String?]
        var location: Int { range.location }

        func int(_ index: Int) -> Int? {
            groups.indices.contains(index) ? groups[index].flatMap { Int($0) } : nil
        }
    }

    static func matches(_ pattern: String, in text: String, caseInsensitive: Bool) -> [Match] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else {
            return []
        }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { result in
            Match(range: result.range, groups: (0..<result.numberOfRanges).map { index in
                let range = result.range(at: index)
                return range.location == NSNotFound ? nil : ns.substring(with: range)
            })
        }
    }

    static func has(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// "Remind me 3 days before expiry", "remind me a week before at 6 pm", "remind me on 28 Dec":
/// what he asked of the reminder, read from his words.
struct ReminderAsk: Equatable, Hashable, Codable, Sendable {
    /// How many days before the item's date.
    var daysBefore = 0
    var hour = 9
    var minute = 0
    /// Whether he named the time; 9 am otherwise.
    var timeGiven = false
    /// The day he named for the reminder itself, when he named one.
    var onDay: NoteDay?

    private static let numbers: [String: Int] = [
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
        "eight": 8, "nine": 9, "ten": 10, "fourteen": 14, "fifteen": 15, "thirty": 30, "a couple of": 2, "couple of": 2,
    ]

    /// Nil when his words ask for no reminder.
    static func read(_ words: String, today: NoteDay, dayFirst: Bool) -> ReminderAsk? {
        let lower = words.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        guard PictureNoteFacts.has("\\b(?:remind|reminder|alert me|notify me|ping me)\\b", lower) else { return nil }
        var ask = ReminderAsk()

        let numberWords = numbers.keys.sorted { $0.count > $1.count }.joined(separator: "|")
        if let found = PictureNoteFacts.matches("\\b(\\d{1,3}|\(numberWords))\\s+(days?|weeks?)\\s+(?:before|prior|earlier|ahead|in advance)",
                                                in: lower, caseInsensitive: true).first,
           let rawCount = found.groups[1], let unit = found.groups[2] {
            let count = Int(rawCount) ?? numbers[rawCount] ?? 1
            ask.daysBefore = unit.hasPrefix("week") ? count * 7 : count
        } else if PictureNoteFacts.has("\\b(?:the )?day before\\b", lower) {
            ask.daysBefore = 1
        } else if PictureNoteFacts.has("\\b(?:a|one) week before\\b", lower) {
            ask.daysBefore = 7
        }

        if let found = PictureNoteFacts.matches("\\bat\\s+(\\d{1,2}(?::\\d{2})?\\s?(?:am|pm|a\\.m\\.|p\\.m\\.)?|noon)(?![\\d:])",
                                                in: lower, caseInsensitive: true).first,
           let raw = found.groups[1], let clock = clockTime(raw) {
            (ask.hour, ask.minute, ask.timeGiven) = (clock.hour, clock.minute, true)
        } else if PictureNoteFacts.has("\\bin the morning\\b", lower) {
            (ask.hour, ask.minute, ask.timeGiven) = (9, 0, true)
        } else if PictureNoteFacts.has("\\bin the afternoon\\b", lower) {
            (ask.hour, ask.minute, ask.timeGiven) = (14, 0, true)
        } else if PictureNoteFacts.has("\\bin the evening\\b", lower) {
            (ask.hour, ask.minute, ask.timeGiven) = (18, 0, true)
        } else if PictureNoteFacts.has("\\b(?:tonight|at night)\\b", lower) {
            (ask.hour, ask.minute, ask.timeGiven) = (20, 0, true)
        }

        let mentions = PictureNoteFacts.dates(in: words, today: today, dayFirst: dayFirst)
        ask.onDay = mentions.first { PictureNoteFacts.isReminderDay($0, in: words) }?.day
        return ask
    }

    /// "7pm", "7:30 am", "19:00", "noon"; a bare hour is read as a waking hour (8 is 8 am, 6 is 6 pm).
    private static func clockTime(_ raw: String) -> (hour: Int, minute: Int)? {
        let text = raw.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: " ", with: "")
        if text == "noon" { return (12, 0) }
        if let parsed = ReminderMatcher.parseTime(text) { return parsed }
        guard let hour = Int(text), (1...12).contains(hour) else { return nil }
        return (hour < 7 ? hour + 12 : hour, 0)
    }

    /// When the reminder goes off for an item dated `day`, in `calendar`'s time zone.
    func moment(for day: NoteDay, calendar: Calendar) -> Date {
        let target = onDay ?? day.adding(days: -daysBefore)
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian.date(from: DateComponents(year: target.year, month: target.month, day: target.day,
                                                   hour: hour, minute: minute))!
    }

    /// "3 days before it expires", "on the day it's due", "on Monday, December 28".
    func whenWords(_ kind: ItemDateKind) -> String {
        if onDay != nil { return "on the day you asked" }
        switch daysBefore {
        case 0: return kind == .date ? "on that day" : "on the day \(kind.event)"
        case 1: return "the day before \(kind.event)"
        case 7: return "a week before \(kind.event)"
        default: return "\(daysBefore) days before \(kind.event)"
        }
    }
}

/// What kind of item a picture is, read in code from his words and the picture's text. The model
/// may only pick from `PictureKind.all` when code finds none (`ItemLabeling`), and its answer is
/// checked to be one of them.
enum PictureKind {
    static let all = ["coupon", "gift card", "ticket", "bill", "receipt", "warranty", "document"]

    private static let cues: [(String, String)] = [
        ("gift card", "\\bgift ?cards?\\b"),
        ("coupon", "\\b(?:coupons?|promo(?: ?codes?)?|vouchers?|discount|cashback|% ?off|code)\\b"),
        ("ticket", "\\b(?:tickets?|boarding pass|pnr|seat no|gate|e-?ticket)\\b"),
        ("bill", "\\b(?:bills?|invoice|amount due|due date|statement|payment due)\\b"),
        ("receipt", "\\b(?:receipts?|order (?:id|no|number)|paid|total paid)\\b"),
        ("warranty", "\\b(?:warranty|guarantee)\\b"),
    ]

    /// The kind his words name, else the one the picture's text shows; nil when neither does.
    static func label(words: String, picture: String) -> String? {
        for text in [words, picture] {
            let lower = text.lowercased()
            if let found = cues.first(where: { PictureNoteFacts.has($0.1, lower) }) {
                return found.0
            }
        }
        return nil
    }

    /// The model's answer, kept only when it is one of the kinds.
    static func accepted(_ answer: String?) -> String? {
        guard let answer else { return nil }
        let word = answer.lowercased().trimmingCharacters(in: CharacterSet.letters.union(.whitespaces).inverted)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return all.first { $0 == word }
    }
}

/// The short description a picture note is saved under: his words without the request around
/// them ("save my Uber coupon and remind me..." is "Uber coupon"), or, when his words name
/// nothing, the picture's first line and its kind.
enum PictureNoteDescription {
    static func make(words: String, picture: String, kind: String?) -> String {
        var text = words.replacingOccurrences(of: "\u{2019}", with: "'")
        let cuts = [
            // The reminder request and everything after it.
            "\\s*(?:,|\\.|\\band\\b|\\balso\\b)?\\s*(?:please\\s+)?(?:remind|set (?:a |me a )?reminder|add (?:a )?reminder|create (?:a )?reminder|reminder|alert me|notify me|ping me)\\b.*$",
            // "it expires on dec 31", "valid till ...": the date is shown on its own line.
            "\\s*(?:,|\\.|\\band\\b)?\\s*(?:it |this |which |that )?(?:expires|expiring|expiry|is valid|valid till|valid until|valid upto|is due|due on|due by)\\b.*$",
            "^(?:(?:hey |ok |okay )?friday[,!]?\\s+)?(?:please\\s+|can you\\s+|could you\\s+)?(?:save|keep|store|note(?: down)?|add|remember|file|log)(?:\\s+(?:this|it|that|these|them))?(?:\\s+(?:picture|screenshot|screen shot|image|photo|pic|ss))?(?:\\s+(?:as|to|in)\\s+(?:a\\s+)?(?:my\\s+)?notes?)?(?:\\s+for me)?\\s*[:,-]?\\s*",
            "\\s*(?:with|and)\\s+(?:the |its |all the )?(?:info|information|details?|text|code)\\b",
            "^(?:here(?:'s| is)|this is|that's|that is|it's|it is)\\s+",
            "^(?:my|the|a|an|this|that|our)\\s+",
            "\\s+(?:please|for me|now|thanks|thank you)$",
        ]
        for cut in cuts {
            text = text.replacingOccurrences(of: cut, with: "", options: [.regularExpression, .caseInsensitive])
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?:;-\"' ").union(.whitespacesAndNewlines))
        let count = text.split(separator: " ").count
        if (1...8).contains(count), text.count <= 60, text.lowercased() != "it", text.lowercased() != "this" {
            return text.prefix(1).uppercased() + text.dropFirst()
        }
        return fromPicture(picture, kind: kind)
    }

    /// "Uber coupon": the picture's first line that reads as a name, and its kind.
    static func fromPicture(_ picture: String, kind: String?) -> String {
        let line = picture.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { line in
                line.filter(\.isLetter).count >= 4 && line.count <= 30 && line.split(separator: " ").count <= 4
            }
        switch (line, kind) {
        case (let line?, let kind?):
            return line.lowercased().contains(kind) ? line : "\(line) \(kind)"
        case (let line?, nil):
            return line
        case (nil, let kind?):
            return kind.prefix(1).uppercased() + kind.dropFirst()
        case (nil, nil):
            return "Picture note"
        }
    }
}
