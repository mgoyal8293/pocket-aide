import Foundation

/// The day, time and repeat read from anywhere in a message, by code: "tomorrow at 7am", "on
/// 30th each month", "in 5 mins", "next fri", "end of month", "9ish", "at nine thirty", "tonight".
/// What it reads is taken out of the words; what is left is the title.
struct WhenReading: Equatable, Sendable {
    /// The start of the day named, if one was.
    var day: Date?
    var hour: Int?
    var minute: Int?
    /// The time was not said and a default was used ("morning" is 9:00 AM): said back.
    var defaultedFrom: String?
    /// A bare hour ("at 5") read as the next one still ahead: said back.
    var guessedHalf = false
    /// A time given with "in 5 mins" or "in 2 hrs": the moment itself.
    var exact: Date?
    var repeats: ReminderRepeat?
    /// "each month" with no day said: which day is asked.
    var repeatNeedsDay = false
    /// "every week" with no day said.
    var repeatNeedsWeekday = false
    /// "every year" with no date said yet.
    var yearlyNeedsDate = false
    /// A repeat Reminders cannot keep as one simple series ("every 3 months", "alternate days").
    var unsupportedRepeat: String?
    /// "till March": the last day of the repeat.
    var repeatEnds: Date?
    /// "when I reach home": a place, which Friday cannot remind by.
    var place: String?
    /// "1 day before my brother's birthday": a day relative to something Friday does not know.
    var before: (amount: Int, unit: String, event: String)?
    /// "same time": the time of the reminder just talked about.
    var sameTime = false
    /// A day-of-month that does not exist ("31st feb").
    var impossibleDate: String?
    /// "05/01": read day first.
    var dayFirst: String?

    var hasTime: Bool { hour != nil || exact != nil }
    var hasDay: Bool { day != nil || exact != nil }
    var isEmpty: Bool {
        day == nil && hour == nil && exact == nil && repeats == nil && !repeatNeedsDay && !repeatNeedsWeekday && !yearlyNeedsDate
            && unsupportedRepeat == nil && place == nil && before == nil && !sameTime && impossibleDate == nil
    }

    static func == (lhs: WhenReading, rhs: WhenReading) -> Bool {
        lhs.day == rhs.day && lhs.hour == rhs.hour && lhs.minute == rhs.minute && lhs.exact == rhs.exact
            && lhs.repeats == rhs.repeats && lhs.repeatNeedsDay == rhs.repeatNeedsDay && lhs.place == rhs.place
            && lhs.defaultedFrom == rhs.defaultedFrom && lhs.unsupportedRepeat == rhs.unsupportedRepeat
            && lhs.yearlyNeedsDate == rhs.yearlyNeedsDate
    }
}

/// Reads day, time and repeat words out of a list of words.
struct WhenReader {
    let now: Date
    let calendar: Calendar

    static let weekdayNames: [String: Int] = [
        "sunday": 1, "sun": 1, "sundays": 1,
        "monday": 2, "mon": 2, "mondays": 2,
        "tuesday": 3, "tue": 3, "tues": 3, "tuesdays": 3,
        "wednesday": 4, "wed": 4, "wednesdays": 4,
        "thursday": 5, "thu": 5, "thur": 5, "thurs": 5, "thursdays": 5,
        "friday": 6, "fri": 6, "fridays": 6,
        "saturday": 7, "sat": 7, "saturdays": 7,
    ]

    static let monthNames: [String: Int] = [
        "january": 1, "jan": 1, "february": 2, "feb": 2, "march": 3, "mar": 3, "april": 4, "apr": 4,
        "may": 5, "june": 6, "jun": 6, "july": 7, "jul": 7, "august": 8, "aug": 8, "september": 9,
        "sep": 9, "sept": 9, "october": 10, "oct": 10, "november": 11, "nov": 11, "december": 12, "dec": 12,
    ]

    static let numberWords: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30, "forty": 40,
        "fourty": 40, "fifty": 50, "half": 30, "an": 1, "a": 1,
    ]

    /// Parts of the day and the time each means (the owner's defaults).
    static let dayParts: [String: Int] = [
        "morning": 9, "afternoon": 14, "evening": 18, "night": 21, "tonight": 21,
    ]

    /// Words that start what is to be done: "2 call bank" is "to call bank".
    static let verbs: Set<String> = [
        "call", "buy", "pay", "take", "get", "check", "send", "book", "pick", "collect", "go", "meet", "renew",
        "submit", "visit", "water", "clean", "bring", "give", "ask", "tell", "email", "message", "text", "see",
        "watch", "drink", "eat", "do", "make", "order", "return", "fill", "change", "cancel", "log", "start",
        "stop", "lock", "leave", "wake", "feed", "charge", "transfer", "deposit", "withdraw", "file", "print",
        "post", "wish", "write", "read", "study", "prepare", "apply", "update", "service", "recharge",
    ]

    /// Words that follow a number that is not a time ("2 tablets", "1 day before").
    private static let notTimeUnits: Set<String> = [
        "day", "days", "week", "weeks", "month", "months", "year", "years", "tablet", "tablets", "times",
        "time", "minutes", "minute", "mins", "min", "hours", "hour", "hrs", "hr", "people", "kg", "litres",
        "liters", "rupees", "rs", "pieces", "boxes", "packets",
    ]

    /// Reads the when-words. `words` are lower case, without punctuation; `used` marks each word
    /// that was read as a day, time or repeat.
    func read(_ words: [String]) -> (reading: WhenReading, used: Set<Int>) {
        var reading = WhenReading()
        var used = Set<Int>()
        var index = 0
        let today = calendar.startOfDay(for: now)

        func word(_ offset: Int) -> String? {
            let at = index + offset
            return at >= 0 && at < words.count ? words[at] : nil
        }
        func take(_ count: Int) {
            for at in index..<min(words.count, index + count) { used.insert(at) }
            index += count
        }
        func takeConnector() {
            // "on 30th", "at 5", "for tomorrow", "by friday": the little word goes with it.
            if index > 0, ["on", "at", "for", "by", "this", "next", "coming", "from", "around", "about", "till", "until"]
                .contains(words[index - 1]), !used.contains(index - 1) {
                used.insert(index - 1)
            }
        }

        while index < words.count {
            let current = words[index]

            // Repeats with no simple series.
            if let unsupported = unsupportedRepeat(at: index, words) {
                reading.unsupportedRepeat = unsupported.text
                for at in index..<min(words.count, index + unsupported.length) { used.insert(at) }
                index += unsupported.length
                continue
            }

            // "day after tomorrow", "parso".
            if current == "day", word(1) == "after", ["tomorrow", "tmrw", "tmr", "tomorow"].contains(word(2) ?? "") {
                reading.day = calendar.date(byAdding: .day, value: 2, to: today)
                takeConnector(); take(3); continue
            }
            if current == "parso" || current == "parson" {
                reading.day = calendar.date(byAdding: .day, value: 2, to: today)
                takeConnector(); take(1); continue
            }
            if ["today", "tod", "aaj"].contains(current) {
                reading.day = today
                takeConnector(); take(1); continue
            }
            if ["tomorrow", "tmrw", "tmr", "tomorow", "tommorow", "tomm", "tmw", "tomorrows"].contains(current) {
                reading.day = calendar.date(byAdding: .day, value: 1, to: today)
                takeConnector(); take(1); continue
            }
            if current == "tonight" {
                reading.day = reading.day ?? today
                if reading.hour == nil {
                    reading.hour = 21; reading.minute = 0; reading.defaultedFrom = "tonight"
                }
                takeConnector(); take(1); continue
            }

            // "end of month", "month end".
            if current == "end", word(1) == "of", word(2) == "month" || (word(2) == "the" && word(3) == "month") {
                reading.day = lastDay(ofMonthOf: today)
                takeConnector(); take(word(2) == "the" ? 4 : 3); continue
            }
            if current == "month", word(1) == "end" {
                reading.day = lastDay(ofMonthOf: today)
                takeConnector(); take(2); continue
            }

            // Repeats.
            if let length = repeatPhrase(at: index, words, into: &reading) {
                for at in index..<min(words.count, index + length) { used.insert(at) }
                index += length
                continue
            }

            // "till march", "until 31st march".
            if ["till", "until", "upto"].contains(current), let month = word(1).flatMap({ Self.monthNames[$0] }) {
                let year = calendar.component(.year, from: today) + (month < calendar.component(.month, from: today) ? 1 : 0)
                if let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) {
                    reading.repeatEnds = lastDay(ofMonthOf: first)
                }
                take(2); continue
            }

            // "next fri", "this sunday", "on monday", "sunday".
            if let weekday = Self.weekdayNames[current], !current.hasSuffix("days") {
                if reading.repeats == nil && !reading.repeatNeedsWeekday {
                    reading.day = nextWeekday(weekday, from: today)
                    takeConnector(); take(1); continue
                }
            }

            // "1st of next month", "30th", "on 31st", "20 dec", "dec 20", "14 feb", "05/01".
            if let length = datePhrase(at: index, words, into: &reading) {
                takeConnector()
                for at in index..<min(words.count, index + length) { used.insert(at) }
                index += length
                continue
            }

            // "in 5 mins", "after 2 hrs", "in half an hour", "in an hour".
            if let length = relativePhrase(at: index, words, into: &reading) {
                for at in index..<min(words.count, index + length) { used.insert(at) }
                index += length
                continue
            }

            // "when I reach home", "when I get to office".
            if current == "when", word(1) == "i", ["reach", "get", "arrive", "leave", "go", "come", "am", "reached"].contains(word(2) ?? "") {
                var end = index + 3
                while end < words.count, !["to", "and", ","].contains(words[end]) { end += 1 }
                reading.place = words[(index + 2)..<end].joined(separator: " ")
                for at in index..<end { used.insert(at) }
                index = end
                continue
            }

            // "1 day before my brother's birthday".
            if let amount = Int(current) ?? Self.numberWords[current], let unit = word(1),
               ["day", "days", "week", "weeks"].contains(unit), word(2) == "before" {
                var end = index + 3
                while end < words.count, !["to", "and"].contains(words[end]) { end += 1 }
                let event = words[(index + 3)..<end].joined(separator: " ")
                reading.before = (amount, unit.hasPrefix("week") ? "week" : "day", event)
                for at in index..<end { used.insert(at) }
                index = end
                continue
            }

            // "same time", "at the same time".
            if current == "same", word(1) == "time" {
                reading.sameTime = true
                if index > 0, words[index - 1] == "the" { used.insert(index - 1) }
                if index > 1, words[index - 1] == "the", words[index - 2] == "at" { used.insert(index - 2) }
                take(2); continue
            }

            // "after office", "after lunch", "after dinner".
            if current == "after", let next = word(1), let hour = ["office": 18, "work": 18, "lunch": 14, "dinner": 21, "breakfast": 9][next] {
                if reading.hour == nil {
                    reading.hour = hour; reading.minute = 0; reading.defaultedFrom = "after \(next)"
                }
                take(2); continue
            }

            // Parts of the day.
            if let hour = Self.dayParts[current] {
                let partOfDayOnly = reading.hour == nil
                if partOfDayOnly {
                    reading.hour = hour; reading.minute = 0; reading.defaultedFrom = current
                } else if let set = reading.hour, set < 12, current != "morning" {
                    // "at 7 in the evening".
                    reading.hour = set + 12
                    reading.guessedHalf = false
                }
                if index > 0, ["in", "this", "the"].contains(words[index - 1]) { used.insert(index - 1) }
                if index > 1, words[index - 1] == "the", words[index - 2] == "in" { used.insert(index - 2) }
                take(1); continue
            }

            // Times.
            if let length = timePhrase(at: index, words, into: &reading) {
                takeConnector()
                for at in index..<min(words.count, index + length) { used.insert(at) }
                index += length
                continue
            }
            index += 1
        }

        // A bare hour on a repeat ("on weekdays 9:15"): the usual half of the day for that hour.
        if reading.guessedHalf, reading.repeats != nil || reading.repeatNeedsDay || reading.yearlyNeedsDate,
           let hour = reading.hour, hour <= 12 {
            reading.hour = hour == 12 ? 12 : (hour >= 7 ? hour : hour + 12)
            reading.guessedHalf = false
        }
        // A bare hour on a later day ("Tuesday at 4"): the usual half of the day for that hour.
        if reading.guessedHalf, let day = reading.day, day > today, let hour = reading.hour, hour <= 12 {
            reading.hour = hour == 12 ? 12 : (hour >= 7 ? hour : hour + 12)
            reading.guessedHalf = false
        }
        // A bare hour: the next one still ahead, said back.
        if reading.guessedHalf, let hour = reading.hour, hour <= 12 {
            let minute = reading.minute ?? 0
            let day = reading.day ?? today
            let morning = hour == 12 ? 0 : hour
            let evening = hour == 12 ? 12 : hour + 12
            let candidates = [morning, evening].compactMap { calendar.date(bySettingHour: $0, minute: minute, second: 0, of: day) }
            if let next = candidates.sorted().first(where: { $0 > now }) {
                reading.hour = calendar.component(.hour, from: next)
            } else if reading.day == nil, let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) {
                // Both halves have passed today: the next one is tomorrow morning.
                reading.day = tomorrow
                reading.hour = morning
            } else {
                reading.hour = hour == 12 ? 12 : (hour < 7 ? hour + 12 : hour)
            }
        }
        return (reading, used)
    }

    // MARK: Pieces

    private func lastDay(ofMonthOf date: Date) -> Date {
        let range = calendar.range(of: .day, in: .month, for: date) ?? 1..<29
        var parts = calendar.dateComponents([.year, .month], from: date)
        parts.day = range.count
        return calendar.date(from: parts) ?? date
    }

    private func nextWeekday(_ weekday: Int, from today: Date) -> Date {
        let current = calendar.component(.weekday, from: today)
        var ahead = (weekday - current + 7) % 7
        if ahead == 0 { ahead = 7 }
        return calendar.date(byAdding: .day, value: ahead, to: today) ?? today
    }

    private static func ordinalDay(_ word: String) -> Int? {
        let digits = word.prefix { $0.isNumber }
        guard !digits.isEmpty, let day = Int(digits), (1...31).contains(day) else {
            let words: [String: Int] = ["first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5]
            return words[word]
        }
        let rest = word.dropFirst(digits.count)
        return ["st", "nd", "rd", "th"].contains(String(rest)) ? day : nil
    }

    /// "30th" (the next 30th still ahead), "1st of next month", "20 dec", "dec 20", "14th feb",
    /// "05/01" (day first). Returns how many words were read.
    private func datePhrase(at index: Int, _ words: [String], into reading: inout WhenReading) -> Int? {
        let current = words[index]
        let next = index + 1 < words.count ? words[index + 1] : nil
        let today = calendar.startOfDay(for: now)
        let thisMonth = calendar.component(.month, from: today)
        let thisYear = calendar.component(.year, from: today)

        func dated(day: Int, month: Int, year: Int?, label: String) -> Bool {
            var chosenYear = year ?? thisYear
            if year == nil, let candidate = calendar.date(from: DateComponents(year: chosenYear, month: month, day: 1)),
               calendar.compare(candidate, to: calendar.date(from: DateComponents(year: thisYear, month: thisMonth, day: 1))!, toGranularity: .month) == .orderedAscending {
                chosenYear += 1
            }
            let parts = DateComponents(year: chosenYear, month: month, day: day)
            guard let date = calendar.date(from: parts), calendar.component(.day, from: date) == day,
                  calendar.component(.month, from: date) == month
            else {
                reading.impossibleDate = label
                return true
            }
            var chosen = date
            if year == nil, chosen < today, let later = calendar.date(byAdding: .year, value: 1, to: chosen) {
                chosen = later
            }
            reading.day = chosen
            return true
        }

        // "05/01", "5/1/2027", "05-01".
        let slashParts = current.split(whereSeparator: { $0 == "/" || $0 == "-" }).compactMap { Int($0) }
        if (current.contains("/") || (current.contains("-") && current.first?.isNumber == true)), slashParts.count >= 2,
           (1...31).contains(slashParts[0]), (1...12).contains(slashParts[1]) {
            let year = slashParts.count > 2 ? (slashParts[2] < 100 ? 2000 + slashParts[2] : slashParts[2]) : nil
            reading.dayFirst = current
            _ = dated(day: slashParts[0], month: slashParts[1], year: year, label: current)
            return 1
        }

        // "dec 20", "december 20th".
        if let month = Self.monthNames[current], let next, let day = Int(next) ?? Self.ordinalDay(next), (1...31).contains(day) {
            _ = dated(day: day, month: month, year: nil, label: "\(current) \(next)")
            if reading.yearlyNeedsDate, reading.impossibleDate == nil {
                reading.repeats = .yearly(month: month, day: day)
                reading.yearlyNeedsDate = false
            }
            return 2
        }

        guard let day = Int(current).flatMap({ (1...31).contains($0) ? $0 : nil }) ?? Self.ordinalDay(current) else { return nil }
        let isOrdinal = Self.ordinalDay(current) != nil
        // "20 dec", "14th feb", "31st of march".
        var monthIndex = index + 1
        if monthIndex < words.count, words[monthIndex] == "of" { monthIndex += 1 }
        if monthIndex < words.count, let month = Self.monthNames[words[monthIndex]] {
            _ = dated(day: day, month: month, year: nil, label: words[index...monthIndex].joined(separator: " "))
            if reading.yearlyNeedsDate, reading.impossibleDate == nil {
                reading.repeats = .yearly(month: month, day: day)
                reading.yearlyNeedsDate = false
            }
            return monthIndex - index + 1
        }
        guard isOrdinal else { return nil }
        // "1st of next month", "30th of this month".
        if monthIndex + 1 < words.count, ["next", "this", "coming"].contains(words[monthIndex]), words[monthIndex + 1] == "month" {
            let offset = words[monthIndex] == "this" ? 0 : 1
            let first = calendar.date(from: DateComponents(year: thisYear, month: thisMonth, day: 1))!
            let month = calendar.date(byAdding: .month, value: offset, to: first)!
            let parts = calendar.dateComponents([.year, .month], from: month)
            _ = dated(day: day, month: parts.month!, year: parts.year!, label: words[index...(monthIndex + 1)].joined(separator: " "))
            return monthIndex + 1 - index + 1
        }
        // "30th": this month if still ahead, else next month.
        let thisMonthDay = calendar.date(from: DateComponents(year: thisYear, month: thisMonth, day: day))
        if let candidate = thisMonthDay, calendar.component(.day, from: candidate) == day, candidate >= today {
            reading.day = candidate
        } else {
            let first = calendar.date(from: DateComponents(year: thisYear, month: thisMonth, day: 1))!
            let nextMonth = calendar.date(byAdding: .month, value: 1, to: first)!
            let parts = calendar.dateComponents([.year, .month], from: nextMonth)
            _ = dated(day: day, month: parts.month!, year: parts.year!, label: current)
        }
        // "of every month", "every month": read by the repeat.
        if reading.repeats == nil, reading.repeatNeedsDay {
            reading.repeats = .monthly(day: day)
            reading.repeatNeedsDay = false
        }
        return 1
    }

    /// "in 5 mins", "after 2 hrs", "in half an hour", "in an hour", "in 20 minutes".
    private func relativePhrase(at index: Int, _ words: [String], into reading: inout WhenReading) -> Int? {
        guard ["in", "after"].contains(words[index]), index + 2 < words.count + 1 else { return nil }
        var at = index + 1
        guard at < words.count else { return nil }
        var amount: Double?
        if words[at] == "half", at + 2 < words.count, words[at + 1] == "an", ["hour", "hr"].contains(words[at + 2]) {
            reading.exact = now.addingTimeInterval(30 * 60)
            return 4
        }
        if words[at] == "an" || words[at] == "a" {
            amount = 1
        } else if let number = Double(words[at]) {
            amount = number
        } else if let number = Self.numberWords[words[at]] {
            amount = Double(number)
        }
        guard let amount else { return nil }
        at += 1
        guard at < words.count else { return nil }
        let unit = words[at]
        let seconds: Double
        switch unit {
        case "min", "mins", "minute", "minutes", "mnt", "mnts": seconds = 60
        case "hr", "hrs", "hour", "hours": seconds = 3600
        case "day", "days":
            reading.day = calendar.date(byAdding: .day, value: Int(amount), to: calendar.startOfDay(for: now))
            return at - index + 1
        default: return nil
        }
        reading.exact = now.addingTimeInterval(amount * seconds)
        return at - index + 1
    }

    /// "at 5", "5pm", "5 pm", "10 am", "4:30", "9ish", "around 9", "nine thirty", "at for" (four),
    /// "noon", "midnight". Returns how many words were read.
    private func timePhrase(at index: Int, _ words: [String], into reading: inout WhenReading) -> Int? {
        guard reading.hour == nil || reading.defaultedFrom != nil else { return nil }
        var at = index
        var hadAt = false
        if words[at] == "at" || words[at] == "around" || words[at] == "about" || words[at] == "by" {
            hadAt = true
            at += 1
        }
        guard at < words.count else { return nil }
        var token = words[at]
        // Speech: "at for" is four, "at to" or "at too" is two, "at ate" is eight.
        if hadAt, let homophone = ["for": "4", "four": "4", "to": "2", "too": "2", "two": "2", "ate": "8"][token] {
            token = homophone
        }
        if token == "noon" {
            setTime(12, 0, guessed: false, &reading)
            return at - index + 1
        }
        if token == "midnight" {
            setTime(0, 0, guessed: false, &reading)
            return at - index + 1
        }
        var ish = false
        if token.hasSuffix("ish") {
            token = String(token.dropLast(3))
            ish = true
        }
        var length = at - index + 1
        var meridiem: String?
        // "10 am", "10 a.m.".
        if at + 1 < words.count, ["am", "pm", "a.m", "p.m", "a.m.", "p.m."].contains(words[at + 1]) {
            meridiem = words[at + 1].hasPrefix("a") ? "am" : "pm"
            length += 1
        }
        if let parsed = ReminderMatcher.parseTime(meridiem.map { token + $0 } ?? token), meridiem != nil || token.contains(":") || token.hasSuffix("am") || token.hasSuffix("pm") {
            // "4:30" with no am or pm is a bare hour too.
            let bare = meridiem == nil && !token.hasSuffix("am") && !token.hasSuffix("pm") && parsed.hour <= 12
            setTime(parsed.hour, parsed.minute, guessed: bare && parsed.hour != 0, &reading)
            return length
        }
        // "9", "at 5", "9ish": a bare hour.
        if let hour = Int(token), (1...12).contains(hour) {
            let following = at + 1 < words.count ? words[at + 1] : nil
            if let following, Self.notTimeUnits.contains(following) { return nil }
            // Speech: "remind me 2 call bank" is "to call bank", not 2:00.
            if !hadAt, token == "2", let following, Self.verbs.contains(following) { return nil }
            if !hadAt && !ish {
                // A bare number with no "at" is a time only where nothing else is: "milk 6".
                if let following, ["o'clock", "oclock", "baje"].contains(following) {
                    length += 1
                } else if index > 0, ["in", "after", "every", "for", "of", "with", "number", "flat"].contains(words[index - 1]) {
                    return nil
                }
            } else if let following, ["o'clock", "oclock"].contains(following) {
                length += 1
            }
            setTime(hour, 0, guessed: true, &reading)
            return length
        }
        // "nine thirty", "at seven", "eleven fifteen".
        if let hour = Self.numberWords[token], (1...12).contains(hour), token != "an", token != "a",
           hadAt || (at + 1 < words.count && ["thirty", "fifteen", "forty", "fourty", "o'clock", "oclock"].contains(words[at + 1])) {
            var minute = 0
            if at + 1 < words.count {
                let next = words[at + 1]
                if next == "thirty" { minute = 30; length += 1 }
                else if next == "fifteen" { minute = 15; length += 1 }
                else if (next == "forty" || next == "fourty"), at + 2 < words.count, words[at + 2] == "five" { minute = 45; length += 2 }
                else if next == "o'clock" || next == "oclock" { length += 1 }
            }
            setTime(hour, minute, guessed: true, &reading)
            return length
        }
        return nil
    }

    private func setTime(_ hour: Int, _ minute: Int, guessed: Bool, _ reading: inout WhenReading) {
        // A part of the day said with the hour settles the half: "7 in the evening".
        if let part = reading.defaultedFrom, let partHour = Self.dayParts[part], guessed, hour < 12 {
            reading.hour = partHour >= 12 ? hour + 12 : hour
            reading.minute = minute
            reading.defaultedFrom = nil
            reading.guessedHalf = false
            return
        }
        reading.hour = hour
        reading.minute = minute
        reading.defaultedFrom = nil
        reading.guessedHalf = guessed
    }

    /// "every day", "daily", "every monday", "each month", "monthly", "on weekdays", "every year".
    private func repeatPhrase(at index: Int, _ words: [String], into reading: inout WhenReading) -> Int? {
        let current = words[index]
        let next = index + 1 < words.count ? words[index + 1] : nil
        let afterNext = index + 2 < words.count ? words[index + 2] : nil
        let every = ["every", "each", "evry", "har"].contains(current)

        if current == "daily" || current == "everyday" || (every && next == "day") {
            reading.repeats = .daily
            return current == "daily" || current == "everyday" ? 1 : 2
        }
        if current == "weekdays" || (every && (next == "weekday" || next == "weekdays")) || (current == "on" && next == "weekdays") {
            reading.repeats = .weekdays
            return current == "weekdays" ? 1 : 2
        }
        if every, let next, let weekday = Self.weekdayNames[next] {
            reading.repeats = .weekly(weekday: weekday)
            reading.day = nextWeekday(weekday, from: calendar.startOfDay(for: now))
            return 2
        }
        if every, next == "week" || current == "weekly" {
            if let afterNext, afterNext == "on", index + 3 < words.count, let weekday = Self.weekdayNames[words[index + 3]] {
                reading.repeats = .weekly(weekday: weekday)
                reading.day = nextWeekday(weekday, from: calendar.startOfDay(for: now))
                return 4
            }
            reading.repeatNeedsWeekday = true
            return 2
        }
        if current == "weekly" {
            reading.repeatNeedsWeekday = true
            return 1
        }
        // "monthly", "each month", "every month", "of every month", "per month".
        if current == "monthly" || (every && next == "month") || (current == "per" && next == "month")
            || (current == "a" && next == "month") {
            let length = current == "monthly" ? 1 : 2
            if let day = reading.day.map({ calendar.component(.day, from: $0) }) {
                reading.repeats = .monthly(day: day)
            } else {
                reading.repeatNeedsDay = true
            }
            if index > 0, words[index - 1] == "of" { /* "30th of every month" */ }
            return length
        }
        if current == "yearly" || current == "annually" || (every && next == "year") {
            let length = (current == "yearly" || current == "annually") ? 1 : 2
            if let day = reading.day {
                let parts = calendar.dateComponents([.month, .day], from: day)
                reading.repeats = .yearly(month: parts.month ?? 1, day: parts.day ?? 1)
            } else {
                reading.yearlyNeedsDate = true
            }
            return length
        }
        return nil
    }

    /// Repeats that are not one simple series, named so Friday can say it cannot keep them.
    private func unsupportedRepeat(at index: Int, _ words: [String]) -> (text: String, length: Int)? {
        let current = words[index]
        let next = index + 1 < words.count ? words[index + 1] : nil
        let afterNext = index + 2 < words.count ? words[index + 2] : nil
        if current == "alternate", next == "day" || next == "days" {
            return ("alternate days", 2)
        }
        if current == "every", next == "other", afterNext.map({ ["day", "week", "month"].contains($0) }) == true {
            return ("every other \(afterNext!)", 3)
        }
        if current == "every", let next, let count = Int(next) ?? Self.numberWords[next], count > 1,
           let afterNext, ["days", "weeks", "months", "years"].contains(afterNext) {
            return ("every \(next) \(afterNext)", 3)
        }
        // "every 2nd saturday", "every last friday", "last friday of every month".
        if current == "every", let next, ["1st", "2nd", "3rd", "4th", "first", "second", "third", "fourth", "last"].contains(next),
           let afterNext, Self.weekdayNames[afterNext] != nil {
            return ("every \(next) \(afterNext)", 3)
        }
        if current == "last", let next, Self.weekdayNames[next] != nil, afterNext == "of" {
            var length = 3
            if index + 3 < words.count, ["every", "each", "the"].contains(words[index + 3]) { length += 1 }
            if index + length < words.count, words[index + length] == "month" { length += 1 }
            return ("the last \(next) of every month", length)
        }
        return nil
    }
}
