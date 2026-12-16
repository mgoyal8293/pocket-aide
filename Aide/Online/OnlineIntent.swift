import Foundation

/// What Friday can be asked to do, as the online model names it. The list is sent with each request
/// and every answer is checked against it in code: an intent not on it, a slot it does not have, a
/// required slot missing, a value outside its choices or a date that does not read, and the answer
/// is thrown away.
enum OnlineIntent: String, CaseIterable, Sendable {
    case reminderCreate = "reminder.create"
    case reminderList = "reminder.list"
    case reminderMove = "reminder.move"
    case reminderDelete = "reminder.delete"
    case noteSave = "note.save"
    case noteFind = "note.find"
    case documentFind = "document.find"
    case mailSummary = "mail.summary"
    case mailBills = "mail.bills"
    case mailSearch = "mail.search"
    case mailCleanup = "mail.cleanup"
    case contactFind = "contact.find"
    case contactSave = "contact.save"
    case messageSend = "message.send"
    case photos = "photos"
    case news = "news"
    case webAnswer = "web.answer"
    case medicineAdd = "medicine.add"

    /// The slots it may carry, in the order the prompt lists them.
    var slots: [String] {
        switch self {
        case .reminderCreate: return ["title", "due", "repeat"]
        case .reminderList: return ["range", "date"]
        case .reminderMove: return ["title", "time", "position", "newDate", "newTime"]
        case .reminderDelete: return ["title", "time", "position"]
        case .noteSave: return ["text"]
        case .noteFind: return ["subject"]
        case .documentFind: return ["kind", "person"]
        case .mailSummary, .mailBills: return []
        case .mailSearch: return ["from", "words"]
        case .mailCleanup: return ["from", "olderThan", "action"]
        case .contactFind: return ["name", "wants"]
        case .contactSave: return ["name", "phone", "email"]
        case .messageSend: return ["to", "app", "words"]
        case .photos: return ["action", "kind", "when", "count", "fromAlbum", "toAlbum"]
        case .news: return ["topic"]
        case .webAnswer: return ["query"]
        case .medicineAdd: return ["name", "morning", "afternoon", "lunch", "dinner", "quantity"]
        }
    }

    var required: [String] {
        switch self {
        case .reminderCreate: return ["title"]
        case .noteSave: return ["text"]
        case .noteFind: return ["subject"]
        case .documentFind: return ["kind"]
        case .contactFind, .contactSave, .medicineAdd: return ["name"]
        case .messageSend: return ["to"]
        case .photos: return ["action"]
        case .webAnswer: return ["query"]
        case .mailSearch, .mailCleanup, .reminderList, .reminderMove, .reminderDelete,
             .mailSummary, .mailBills, .news:
            return []
        }
    }

    /// Slots whose value must be one of these.
    var choices: [String: [String]] {
        switch self {
        case .reminderCreate: return ["repeat": ["daily", "weekdays", "weekly", "monthly", "yearly"]]
        case .reminderList: return ["range": ListRemindersTool.rangeNames]
        case .messageSend: return ["app": ["whatsapp", "sms"]]
        case .mailCleanup: return ["action": ["trash", "archive"]]
        case .photos: return ["action": ["show", "add", "move", "albums", "newAlbum"]]
        default: return [:]
        }
    }

    /// One line of the prompt.
    var line: String {
        let slotText = slots.isEmpty ? "" : " {" + slots.joined(separator: ", ") + "}"
        return "- \(rawValue)\(slotText): \(meaning)"
    }

    private var meaning: String {
        switch self {
        case .reminderCreate: return "add a reminder. due is when (no due if he gave no day or time); repeat is daily, weekdays, weekly, monthly or yearly."
        case .reminderList: return "show reminders. range: today, tomorrow, date (set date), overdue, upcoming or all."
        case .reminderMove: return "change a reminder's day or time. title, time (its current time, HH:mm) or position (its number in the list just shown) say which; newDate yyyy-MM-dd, newTime HH:mm."
        case .reminderDelete: return "delete a reminder; title, time (HH:mm) or position say which."
        case .noteSave: return "keep a note: text is what to keep."
        case .noteFind: return "a question about something he saved or noted before - a password, a code, where he put or parked something, when he last did something."
        case .documentFind: return "show a saved document. kind: aadhaar, pan, passport, drivingLicence, voterID, bankAccount, card, healthInsurance, termInsurance, waterBill, propertyTax, otherBill or other; person is whose, as he said it."
        case .mailSummary: return "what is new or important in his mail."
        case .mailBills: return "card bills or statements in his mail, paid or not."
        case .mailSearch: return "find mail: from is the sender, words are what it is about."
        case .mailCleanup: return "delete (trash) or archive mail: from is the sender, olderThan like 3 months."
        case .contactFind: return "a contact's number or details; wants is phone or email."
        case .contactSave: return "save a contact."
        case .messageSend: return "send a WhatsApp or text message: to is the person, app whatsapp or sms, words what to say."
        case .photos: return "show photos, list albums, make an album, or add or move photos to an album. kind: screenshots, videos or selfies; when as he said it."
        case .news: return "news headlines; topic if he named one."
        case .webAnswer: return "a general question to answer from the web; query is the question."
        case .medicineAdd: return "add a medicine with tablets per time of day (morning, afternoon, lunch, dinner as numbers) and quantity in hand."
        }
    }
}

/// An answer that passed every check, with his own numbers put back.
struct OnlineAnswer: Equatable, Sendable {
    var intent: OnlineIntent
    var slots: [String: String]

    func slot(_ name: String) -> String? {
        guard let value = slots[name]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

/// Builds what is sent and checks what comes back. Pure: no network, no clock of its own.
enum OnlinePrompt {
    /// The fixed part: the intent list and how to answer.
    static var system: String {
        var lines = [
            "You read one request to Friday, a phone assistant, and say what it asks for. Reply with JSON only, nothing else:",
            "{\"intent\": \"<one intent below>\", \"slots\": {<only the slots that intent has, as strings>}}",
            "Intents:",
        ]
        lines += OnlineIntent.allCases.map(\.line)
        lines += [
            "- unclear: none of these fits.",
            "Rules: dates and times are in his local time, as yyyy-MM-dd'T'HH:mm, or yyyy-MM-dd when he gave a day and no time. Work them out from Now. Never invent a time he did not give, and never write midnight unless he said it.",
            "Tokens like [N1] stand for numbers he typed; copy them exactly where they belong.",
            "Leave out any slot he did not give. Use the earlier turns only to know what \"it\", \"this\" or \"that\" means.",
        ]
        return lines.joined(separator: "\n")
    }

    /// The changing part: the clock, the earlier turns (only for a follow-up) and the masked words.
    static func user(words: String, earlier: [String], now: Date, calendar: Calendar) -> String {
        var lines = ["Now: \(clock(now, calendar: calendar))"]
        if !earlier.isEmpty {
            lines.append("Earlier:")
            lines += earlier
        }
        lines.append("Request: \(words)")
        return lines.joined(separator: "\n")
    }

    /// "Tue 2026-12-15 10:00", in the phone's time zone.
    static func clock(_ now: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEE yyyy-MM-dd HH:mm"
        return formatter.string(from: now)
    }

    /// The answer, checked against the intent list, with his numbers put back; nil when it does not
    /// read as JSON, names an intent not on the list or "unclear", or any slot fails its check.
    static func validate(_ content: String, mask: OnlineMask, calendar: Calendar) -> OnlineAnswer? {
        guard let object = jsonObject(in: content),
              let name = (object["intent"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased(),
              let intent = OnlineIntent.allCases.first(where: { $0.rawValue.lowercased() == name })
        else { return nil }
        let given = object["slots"] as? [String: Any] ?? [:]
        var slots: [String: String] = [:]
        for (key, value) in given {
            guard let slot = intent.slots.first(where: { $0.lowercased() == key.lowercased() }) else {
                // A slot this intent does not have: the model did not follow the list.
                return nil
            }
            let text: String
            switch value {
            case let string as String: text = string
            case let number as NSNumber:
                // A JSON true/false is not a slot value any intent takes.
                guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
                text = number.stringValue
            case is NSNull: continue
            default: return nil
            }
            let trimmed = mask.restore(text).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            // A placeholder he never typed: the model made up a number.
            if OnlineMask.hasPlaceholder(trimmed) { return nil }
            slots[slot] = trimmed
        }
        for slot in intent.required where (slots[slot] ?? "").isEmpty {
            return nil
        }
        for (slot, allowed) in intent.choices {
            guard let value = slots[slot] else { continue }
            guard let match = allowed.first(where: { $0.lowercased() == value.lowercased() }) else { return nil }
            slots[slot] = match
        }
        let validator = DueDateValidator(calendar: calendar)
        for slot in ["due", "date", "newDate"] {
            if let value = slots[slot], validator.parse(value) == nil { return nil }
        }
        for slot in ["time", "newTime"] {
            if let value = slots[slot], ReminderMatcher.parseTime(value.lowercased().replacingOccurrences(of: " ", with: "")) == nil {
                return nil
            }
        }
        for slot in ["position", "count", "morning", "afternoon", "lunch", "dinner", "quantity"] {
            if let value = slots[slot], Double(value) == nil { return nil }
        }
        if intent == .reminderList, slots["range"] == "date", slots["date"] == nil { return nil }
        return OnlineAnswer(intent: intent, slots: slots)
    }

    /// The first JSON object in the model's words, with any code fence or thinking around it.
    static func jsonObject(in content: String) -> [String: Any]? {
        var text = content
        if let end = text.range(of: "</think>") {
            text = String(text[end.upperBound...])
        }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let data = String(text[start...end]).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object
    }
}
