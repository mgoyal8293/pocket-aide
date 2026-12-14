import Foundation

/// A reminder he asked for, read by code: the title and when, or the one thing still missing.
struct ReminderPlan: Equatable, Sendable {
    var title: String
    var due: DueDate
    var repeats: ReminderRepeat?
    var repeatEnds: Date?
    /// Said back after the time: "No time was given, so it's set for 9:00 am."
    var notes: [String] = []
}

/// What a reminder request asks for.
enum ReminderRequestOutcome: Equatable, Sendable {
    /// Everything is known: create these (more than one when he named several).
    case create([ReminderPlan])
    /// The title is known; when is not. The draft waits for the answer.
    case needs(ReminderDraftState, question: String)
    /// Something Friday cannot do, said plainly; nothing is created.
    case cannot(String)
}

/// A reminder being put together over several messages: "Add a reminder to send salary" -
/// "Each month" - "30th". Held in code, so the next message fills it in.
struct ReminderDraftState: Equatable, Sendable {
    var title: String
    var day: Date?
    var hour: Int?
    var minute: Int?
    var repeats: ReminderRepeat?
    var repeatNeedsDay = false
    var repeatNeedsWeekday = false
    var yearlyNeedsDate = false
    /// "till March": the repeat's last day.
    var repeatEnds: Date?
    /// "1 day before X": the days before the date he gives.
    var daysBefore: Int?
    /// "remind me to call": the verb said, waiting for who.
    var titlePrefix: String?
}

/// Reads "remind me ...", "add a reminder ...", "tmrw 7am gym", "pay maid salary each month" and
/// the answers to a draft's question. Everything here is code; nothing goes to the model.
struct ReminderRequestReader {
    let now: Date
    let calendar: Calendar
    let locale: Locale
    /// The reminder just talked about, for "same time tomorrow".
    var focus: ReminderItem?
    /// Whether a request with no "remind me" in it ("tmrw 7am gym") may be read: not while
    /// another area's question is waiting for its answer.
    var allowsBareRequest = true

    /// Words that open a reminder request, removed from the title.
    private static let triggers: [[String]] = [
        ["remind", "me"], ["remind", "us"], ["remember", "to"], ["wake", "me", "up"], ["wake", "me"],
        ["add", "a", "reminder"], ["add", "one", "reminder"], ["add", "reminder"], ["add", "an", "reminder"],
        ["set", "a", "reminder"], ["set", "one", "reminder"], ["set", "reminder"], ["set", "an", "reminder"],
        ["create", "a", "reminder"], ["create", "reminder"], ["make", "a", "reminder"], ["put", "a", "reminder"],
        ["new", "reminder"], ["a", "reminder"], ["reminder"], ["one", "more"], ["another", "one"],
    ]

    private static let leadIns: Set<String> = [
        "please", "pls", "plz", "kindly", "can", "could", "would", "will", "you", "u", "hey", "hi", "friday", "ok",
        "okay", "and", "also", "so", "then", "now", "just",
    ]

    /// First words that make a message something else: a question, a listing, a change.
    private static let notRequests: Set<String> = [
        "show", "list", "what", "whats", "what's", "when", "which", "how", "is", "are", "do", "does", "did", "delete",
        "remove", "move", "change", "cancel", "note", "news", "whatsapp", "text", "msg", "message", "call", "send",
        "save", "open", "find", "search", "tell", "read", "check", "any", "should", "who", "where", "why", "stop",
        "make", "rename", "shift", "push", "prepone", "postpone", "mark", "add", "no", "yes", "wait", "actually",
        "undo", "clear", "put", "scan", "get", "give", "play", "sorry", "not", "i", "my", "the", "this", "that",
        "it", "done", "ok", "okay", "thanks", "thank", "good", "great", "hello", "hi", "hey", "bye", "set", "same",
        "take", "took", "taken", "refill", "buy", "bought", "have", "has", "had", "web", "google", "look", "weather",
        "petrol", "price", "score", "rate", "timings", "telma", "metformin", "antibiotic",
    ]

    private static let medicineWords: Set<String> = [
        "tablet", "tablets", "tab", "tabs", "medicine", "medicines", "pill", "pills", "mg", "dose", "doses", "twice",
        "thrice", "capsule", "syrup",
    ]

    struct Words {
        /// As he wrote them, for the title.
        var original: [String]
        /// Lower case, without punctuation around them, for reading.
        var keys: [String]
    }

    static func words(_ text: String) -> Words {
        let cleaned = text.replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: ",", with: " , ")
        var original: [String] = []
        var keys: [String] = []
        for token in cleaned.split(whereSeparator: { $0.isWhitespace }) {
            let raw = String(token)
            let key = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!?;:\"()[]'").union(.whitespaces))
            original.append(raw.trimmingCharacters(in: CharacterSet(charactersIn: ".!?;\"")))
            keys.append(key.isEmpty ? raw : key)
        }
        return Words(original: original, keys: keys)
    }

    /// Whether the words are Hindi said in English letters, which is not read reliably.
    static func isHinglish(_ keys: [String]) -> Bool {
        let marks: Set<String> = ["yaad", "dilana", "dila", "baje", "subah", "shaam", "raat", "karna", "karo", "lene", "ka", "ki", "hai", "kal"]
        return keys.filter { marks.contains($0) }.count >= 2
    }

    /// A new reminder request, or nil when the message is not one.
    func read(_ text: String) -> ReminderRequestOutcome? {
        let all = Self.words(text)
        guard !all.keys.isEmpty, !text.contains("?") || all.keys.contains("remind") else { return nil }
        // "remind me 3 days before it expires": the date is on a saved picture, which the picture
        // notes read; not a reminder this reader can date.
        if all.keys.contains(where: { $0.hasPrefix("expir") || $0 == "validity" }) {
            return nil
        }

        // Where the request starts and which words open it.
        var triggerAt: (start: Int, length: Int)?
        for start in all.keys.indices {
            for trigger in Self.triggers where start + trigger.count <= all.keys.count
                && Array(all.keys[start..<(start + trigger.count)]) == trigger {
                if trigger == ["reminder"], start > 0, !["a", "one", "an", "set", "add", "new", ","].contains(all.keys[start - 1]),
                   start != all.keys.count - 1 {
                    // "the dentist reminder" names a reminder; "reminder milk 6" starts one.
                    continue
                }
                if trigger == ["one", "more"] || trigger == ["another", "one"] {
                    guard focus != nil else { continue }
                }
                if trigger == ["remember", "to"] { continue }
                // "delete the first reminder", "move the gas cylinder reminder": a change to one
                // that exists, not a new one.
                if trigger == ["reminder"], let first = all.keys.first, Self.notRequests.contains(first) || first == "the" {
                    continue
                }
                if triggerAt == nil || trigger.count > triggerAt!.length && triggerAt!.start == start {
                    triggerAt = (start, trigger.count)
                }
            }
            if triggerAt != nil { break }
        }
        if Self.isHinglish(all.keys), all.keys.contains("yaad") || all.keys.contains("dilana") {
            return .cannot("I can't read Hindi words reliably yet, so I haven't set anything. Please say it in English, for example: remind me tomorrow at 8 am to take medicine.")
        }

        if let triggerAt {
            // Words before the trigger may only be lead-ins or when-words: "tell neha I'll be late
            // and remind me at 8" is two requests, left to the rest of Friday.
            let endsWithReminder = all.keys[triggerAt.start] == "reminder" && triggerAt.start == all.keys.count - 1
            if triggerAt.start > 0, !endsWithReminder {
                let before = Array(all.keys[..<triggerAt.start])
                let (_, usedBefore) = WhenReader(now: now, calendar: calendar).read(before)
                let stray = before.indices.filter { !usedBefore.contains($0) && !Self.leadIns.contains(before[$0]) && before[$0] != "," && before[$0] != "-" }
                if !stray.isEmpty { return nil }
            }
            let alarm = all.keys[triggerAt.start] == "wake"
            var ask = readRequest(all, skipping: Set(triggerAt.start..<(triggerAt.start + triggerAt.length)))
            if alarm, case .create(var plans)? = ask {
                for index in plans.indices {
                    plans[index].notes.append("I can't set alarms, so this is a reminder - it will alert you at that time.")
                }
                ask = .create(plans)
            }
            return ask
        }

        // No trigger: "tmrw 7am gym", "pay maid salary each month".
        guard let first = all.keys.first, !Self.notRequests.contains(first), !Self.leadIns.contains(first) || all.keys.count > 1,
              !all.keys.contains(where: { Self.medicineWords.contains($0) }), all.keys.count <= 9
        else { return nil }
        guard allowsBareRequest else { return nil }
        let (reading, used) = WhenReader(now: now, calendar: calendar).read(all.keys)
        // "tmrw 7am gym", "pay maid salary each month": a time or a repeat, not a day alone.
        let hasWhen = reading.hasTime || reading.repeats != nil || reading.repeatNeedsDay || reading.yearlyNeedsDate
            || reading.unsupportedRepeat != nil
        guard hasWhen, used.count < all.keys.count else { return nil }
        let title = titleWords(all, skipping: used)
        let commandWords: Set<String> = ["move", "delete", "remove", "cancel", "change", "shift", "push", "it", "this", "that", "other", "one", "same", "again", "sorry", "late"]
        guard !title.isEmpty, title.split(separator: " ").count <= 4,
              !ReminderRequestReader.words(title).keys.contains(where: { commandWords.contains($0) })
        else { return nil }
        return decide(title: title, reading: reading)
    }

    /// The request after its opening words: one reminder, or several named in one breath.
    private func readRequest(_ all: Words, skipping trigger: Set<Int>) -> ReminderRequestOutcome? {
        let keys = all.keys
        // "remind me 8am walk, 1pm lunch with Neha, 6pm call dad"; "remind me 7 gym and 9 office call".
        let segments = split(all, skipping: trigger)
        if segments.count > 1 {
            var plans: [ReminderPlan] = []
            for segment in segments {
                let words = Words(original: segment.map { all.original[$0] }, keys: segment.map { keys[$0] })
                let (reading, used) = WhenReader(now: now, calendar: calendar).read(words.keys)
                let title = titleWords(words, skipping: used)
                guard reading.hasTime, !title.isEmpty, case .create(let made) = decide(title: title, reading: reading) else {
                    return single(all, skipping: trigger)
                }
                plans += made
            }
            return .create(plans)
        }
        return single(all, skipping: trigger)
    }

    private func single(_ all: Words, skipping trigger: Set<Int>) -> ReminderRequestOutcome? {
        let (reading, used) = WhenReader(now: now, calendar: calendar).read(all.keys)
        var title = titleWords(all, skipping: used.union(trigger))
        if title.isEmpty, let before = reading.before, !before.event.isEmpty {
            // "1 day before my brother's birthday": the event is what to be reminded of.
            title = before.event.replacingOccurrences(of: "my ", with: "")
        }
        guard !title.isEmpty else {
            return .needs(ReminderDraftState(title: ""), question: "What should I remind you about, and when?")
        }
        return decide(title: title, reading: reading)
    }

    /// The parts of a request that each name their own time, split at commas and "and".
    private func split(_ all: Words, skipping trigger: Set<Int>) -> [[Int]] {
        var segments: [[Int]] = [[]]
        for index in all.keys.indices where !trigger.contains(index) {
            let key = all.keys[index]
            if key == "," || key == "and" || key == "&" {
                if !(segments.last?.isEmpty ?? true) { segments.append([]) }
                continue
            }
            segments[segments.count - 1].append(index)
        }
        segments = segments.filter { !$0.isEmpty }
        guard segments.count > 1 else { return [] }
        // Only when every part has a time of its own.
        let reader = WhenReader(now: now, calendar: calendar)
        let timed = segments.filter { segment in reader.read(segment.map { all.keys[$0] }).reading.hasTime }
        return timed.count == segments.count ? segments : []
    }

    /// The title: the words left once the when-words and the opening words are taken out.
    func titleWords(_ all: Words, skipping used: Set<Int>) -> String {
        var words: [(original: String, key: String)] = []
        for index in all.keys.indices where !used.contains(index) {
            let key = all.keys[index]
            if key == "," || key == "-" || key == "–" || Self.leadIns.contains(key) && words.isEmpty { continue }
            words.append((all.original[index].trimmingCharacters(in: CharacterSet(charactersIn: ",")), key))
        }
        // Speech's "to by milk" is "to buy milk": fixed before the little words are taken off.
        if let first = words.firstIndex(where: { $0.key != "to" && $0.key != "2" }), ["by", "bye", "bought", "buyed"].contains(words[first].key),
           first + 1 < words.count, !["the", "a", "an", "tomorrow", "today", "tonight", "monday", "friday"].contains(words[first + 1].key) {
            words[first] = ("buy", "buy")
        }
        let leading: Set<String> = ["to", "for", "about", "that", "of", "me", "on", "at", "by", "the", "a", "i", "2", "-", "reminder", "remind", "we", "no", "sorry"]
        while let first = words.first, leading.contains(first.key) {
            // "the" stays in a title like "the plumber" only after a verb, so a leading one goes.
            words.removeFirst()
        }
        for phrase in [["have", "to"], ["need", "to"], ["must"], ["should"], ["got", "to"], ["gotta"]] {
            if words.count > phrase.count, Array(words.prefix(phrase.count).map(\.key)) == phrase {
                words.removeFirst(phrase.count)
            }
        }
        let trailing: Set<String> = ["on", "at", "by", "for", "to", "and", "from", "in", "the", "reminder", "please", "pls", "-", "a", "an", "every", "each", "of"]
        while let last = words.last, trailing.contains(last.key) {
            // "log in", "check in", "sign in": the word belongs to the verb.
            if last.key == "in", words.count >= 2, ["log", "sign", "check", "plug", "fill", "hand", "turn", "drop", "clock"].contains(words[words.count - 2].key) {
                break
            }
            words.removeLast()
        }
        guard !words.isEmpty else { return "" }
        var title = words.map(\.original)
        // His meaning, not his slip: "remind me to bought medicine" is "Buy medicine"; speech's
        // "by milk" is "buy milk".
        let first = words[0].key
        if ["bought", "by", "bye", "buyed"].contains(first) {
            title[0] = "buy"
        }
        // As he said it: "call mom" stays "call mom".
        return title.joined(separator: " ")
    }

    // MARK: Deciding

    /// What the title and when-words come to: a reminder, or the one question still to ask.
    func decide(title: String, reading: WhenReading) -> ReminderRequestOutcome {
        // "remind me to call": who first, and when, in one question.
        let verbOnly: Set<String> = ["call", "text", "message", "email", "meet", "visit", "ring", "phone", "pay", "wish"]
        if verbOnly.contains(title.lowercased()) {
            var draft = ReminderDraftState(title: "")
            draft.titlePrefix = title.lowercased()
            let who = title.lowercased() == "pay" ? "Who should I remind you to pay" : "Who should I remind you to \(title.lowercased())"
            return .needs(draft, question: "\(who), and when?")
        }
        if let unsupported = reading.unsupportedRepeat {
            return .cannot("I can't set a reminder that repeats \(unsupported) yet, so I haven't set \"\(title)\". Give me a single date for it instead, or a simpler repeat.")
        }
        if let place = reading.place {
            var draft = ReminderDraftState(title: title)
            draft.day = reading.day
            return .needs(draft, question: "I can only remind you at a time, not when you \(place). What time should I remind you to \(Self.lowerFirst(title))?")
        }
        if let before = reading.before {
            var draft = ReminderDraftState(title: title)
            draft.daysBefore = before.unit == "week" ? before.amount * 7 : before.amount
            let event = before.event.isEmpty ? "that" : before.event
            return .needs(draft, question: "I don't know the date of \(event). What date is it? I'll set the reminder \(before.amount) \(before.unit)\(before.amount == 1 ? "" : "s") before.")
        }
        if let label = reading.impossibleDate {
            return .cannot("There is no \(label) in the calendar, so I haven't set \"\(title)\". Which date did you mean?")
        }
        var draft = ReminderDraftState(title: title)
        draft.day = reading.exact.map { calendar.startOfDay(for: $0) } ?? reading.day
        draft.hour = reading.hour
        draft.minute = reading.minute
        draft.repeats = reading.repeats
        draft.repeatNeedsDay = reading.repeatNeedsDay
        draft.repeatNeedsWeekday = reading.repeatNeedsWeekday
        draft.yearlyNeedsDate = reading.yearlyNeedsDate
        draft.repeatEnds = reading.repeatEnds
        if reading.sameTime, let focusDue = focus?.due, focusDue.hasTime {
            let parts = calendar.dateComponents([.hour, .minute], from: focusDue.date)
            draft.hour = parts.hour
            draft.minute = parts.minute
        }
        if let exact = reading.exact {
            let rounded = Date(timeIntervalSinceReferenceDate: (exact.timeIntervalSinceReferenceDate / 60).rounded() * 60)
            let minutes = Int((rounded.timeIntervalSince(now) / 60).rounded())
            let span = minutes % 60 == 0 && minutes >= 60 ? "in \(minutes / 60) hour\(minutes == 60 ? "" : "s")" : "in \(minutes) minute\(minutes == 1 ? "" : "s")"
            var plan = ReminderPlan(title: title, due: DueDate(date: rounded, hasTime: true))
            plan.notes.append("That's \(span).")
            return .create([plan])
        }
        return complete(draft, defaultedFrom: reading.defaultedFrom, guessedHalf: reading.guessedHalf)
    }

    /// A draft with everything it needs becomes a reminder; otherwise the one thing missing is asked.
    func complete(_ draft: ReminderDraftState, defaultedFrom: String? = nil, guessedHalf: Bool = false) -> ReminderRequestOutcome {
        let title = draft.title
        let lower = Self.lowerFirst(title)
        if draft.repeatNeedsDay {
            return .needs(draft, question: "Every month - which day of the month should \"\(title)\" come on? I'll use 9:00 am unless you say a time.")
        }
        if draft.repeatNeedsWeekday {
            return .needs(draft, question: "Every week - on which day should \"\(title)\" come?")
        }
        if draft.yearlyNeedsDate {
            return .needs(draft, question: "Every year - on which date should \"\(title)\" come?")
        }
        if draft.day == nil && draft.hour == nil && draft.repeats == nil {
            return .needs(draft, question: "When should I remind you to \(lower)?")
        }
        let today = calendar.startOfDay(for: now)
        var notes: [String] = []
        var hour = draft.hour
        var minute = draft.minute ?? 0
        if hour == nil {
            hour = 9
            minute = 0
            notes.append("No time was given, so it's set for 9:00 am - say another time to change it.")
        } else if let from = defaultedFrom {
            let time = Self.clock(hour!, minute, calendar: calendar, locale: locale)
            notes.append("I took \"\(from)\" as \(time) - say another time to change it.")
        } else if guessedHalf {
            let time = Self.clock(hour!, minute, calendar: calendar, locale: locale)
            notes.append("That's \(time), the next one still ahead.")
        }

        var day = draft.day
        switch draft.repeats {
        case .weekdays?:
            if day == nil {
                day = today
                while [1, 7].contains(calendar.component(.weekday, from: day!)) || at(day!, hour!, minute) <= now {
                    day = calendar.date(byAdding: .day, value: 1, to: day!)!
                }
            }
        case .daily?:
            if day == nil {
                day = at(today, hour!, minute) > now ? today : calendar.date(byAdding: .day, value: 1, to: today)
            }
        case .monthly(let monthDay)?:
            if day == nil || calendar.component(.day, from: day!) != monthDay {
                day = nextMonthDay(monthDay, hour: hour!, minute: minute)
            }
        default:
            break
        }
        if day == nil {
            // A time with no day: today while it is still ahead, otherwise tomorrow, said back.
            if at(today, hour!, minute) > now {
                day = today
            } else {
                day = calendar.date(byAdding: .day, value: 1, to: today)
                if defaultedFrom == nil && !guessedHalf {
                    notes.append("That time has passed today, so it's tomorrow.")
                }
            }
        }
        let due = at(day!, hour!, minute)
        if due <= now {
            let spelled = DueDateFormat.spelledOut(DueDate(date: due, hasTime: true), calendar: calendar, locale: locale)
            var asked = draft
            asked.hour = nil
            asked.minute = nil
            return .needs(asked, question: "\(spelled) has already passed, so I haven't set \"\(title)\". What time should it be?")
        }
        var plan = ReminderPlan(title: title, due: DueDate(date: due, hasTime: true), repeats: draft.repeats)
        if let repeats = draft.repeats, let note = repeats.shortMonthNote {
            notes.append(note)
        }
        if draft.repeats != nil, let ends = draft.repeatEnds {
            plan.repeatEnds = ends
            notes.append("It repeats until \(DueDateFormat.spelledOut(DueDate(date: ends, hasTime: false), calendar: calendar, locale: locale)).")
        }
        plan.notes = notes
        return .create([plan])
    }

    /// The draft's question answered: "Each month", "30th", "afternoon", "5pm", "tomorrow".
    /// Nil when the message is not an answer to it.
    func answer(_ text: String, to draft: ReminderDraftState) -> ReminderRequestOutcome? {
        let all = Self.words(text)
        guard !all.keys.isEmpty else { return nil }
        let (reading, used) = WhenReader(now: now, calendar: calendar).read(all.keys)
        let fillers: Set<String> = ["on", "at", "the", "of", "every", "each", "please", "pls", ",", "ok", "okay", "make", "it", "set", "for", "in", "around", "about", "maybe", "say", "then", "and", "-"]
        let rest = all.keys.indices.filter { !used.contains($0) && !fillers.contains(all.keys[$0]) }
        if draft.title.isEmpty {
            // "What should I remind you about?": a fresh request with the words he gives.
            return read("remind me " + (draft.titlePrefix.map { $0 + " " } ?? "") + text)
        }
        guard rest.isEmpty, !reading.isEmpty else { return nil }
        if let unsupported = reading.unsupportedRepeat {
            return decide(title: draft.title, reading: WhenReading(unsupportedRepeat: unsupported))
        }
        var merged = draft
        if let daysBefore = draft.daysBefore, let eventDay = reading.day {
            merged.day = calendar.date(byAdding: .day, value: -daysBefore, to: eventDay)
            merged.daysBefore = nil
        } else if draft.repeatNeedsDay, let day = reading.day {
            let monthDay = calendar.component(.day, from: day)
            merged.repeats = .monthly(day: monthDay)
            merged.repeatNeedsDay = false
            merged.day = nil
        } else if draft.yearlyNeedsDate, let day = reading.day {
            let parts = calendar.dateComponents([.month, .day], from: day)
            merged.repeats = .yearly(month: parts.month ?? 1, day: parts.day ?? 1)
            merged.yearlyNeedsDate = false
            merged.day = day
        } else if draft.repeatNeedsWeekday, let day = reading.day {
            merged.repeats = .weekly(weekday: calendar.component(.weekday, from: day))
            merged.repeatNeedsWeekday = false
            merged.day = day
        } else if let day = reading.day {
            merged.day = day
        }
        if reading.exact != nil {
            return decide(title: draft.title, reading: reading)
        }
        if let hour = reading.hour {
            merged.hour = hour
            merged.minute = reading.minute
        }
        if let repeats = reading.repeats {
            merged.repeats = repeats
            if case .monthly = repeats { merged.day = reading.day }
        }
        if reading.repeatNeedsDay {
            merged.repeatNeedsDay = true
        }
        if reading.repeatNeedsWeekday {
            merged.repeatNeedsWeekday = true
        }
        return complete(merged, defaultedFrom: reading.hour != nil ? reading.defaultedFrom : nil, guessedHalf: reading.guessedHalf)
    }

    // MARK: Dates

    private func at(_ day: Date, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    /// The next `day` of a month still ahead; the last day of a shorter month.
    private func nextMonthDay(_ day: Int, hour: Int, minute: Int) -> Date {
        let today = calendar.startOfDay(for: now)
        var month = calendar.date(from: calendar.dateComponents([.year, .month], from: today))!
        for _ in 0..<13 {
            let length = calendar.range(of: .day, in: .month, for: month)?.count ?? 28
            let candidate = calendar.date(byAdding: .day, value: min(day, length) - 1, to: month)!
            if at(candidate, hour, minute) > now { return candidate }
            month = calendar.date(byAdding: .month, value: 1, to: month)!
        }
        return today
    }

    static func clock(_ hour: Int, _ minute: Int, calendar: Calendar, locale: Locale) -> String {
        let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
        return DueDateFormat.timeOfDay(date, calendar: calendar, locale: locale)
    }

    static func lowerFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        // Keep "CA", "HDFC" as written.
        let firstWord = text.split(separator: " ").first.map(String.init) ?? ""
        if firstWord.count > 1, firstWord == firstWord.uppercased() { return text }
        return first.lowercased() + text.dropFirst()
    }
}
