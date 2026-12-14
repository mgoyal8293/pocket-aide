import Foundation

/// "Delete this", "can you delete it?", "want to delete it?", "move it to 5pm" - a delete or move
/// that names no reminder, said right after reminders were shown. Read in code, so the Yes and
/// Cancel card comes at once instead of a model turn that may answer in words with no buttons.
/// Anything it cannot read completely is nil and goes on as before.
enum ReminderFollowUp: Equatable, Sendable {
    case delete
    /// `newDate` is yyyy-MM-dd, or yyyy-MM-dd'T'HH:mm when the day and time were both said;
    /// `newTime` is HH:mm when only a time was said. At least one is set.
    case move(newDate: String?, newTime: String?)

    /// Words before the request that do not change it ("can you", "please", "want to").
    private static let leadIns = [
        "can you ", "could you ", "would you ", "will you ", "can u ", "please ", "pls ", "ok ", "okay ",
        "yes ", "yeah ", "so ", "then ", "and ", "now ", "just ", "actually ", "i want to ", "i wanna ",
        "i'd like to ", "i would like to ", "i want you to ", "want to ", "wanna ", "go ahead and ",
        "let's ", "lets ",
    ]

    /// Words after the request that do not change it.
    private static let tails = [" please", " for me", " instead", " as well", " too", " then", " now"]

    /// The words that mean the reminder just shown; the longer ones first, so "this one" is read
    /// whole.
    private static let object = "(?:this one|that one|the one|this reminder|that reminder|the reminder|it|this|that)"

    /// "Cancel it" with no card waiting means delete it (Indian usage: "cancel the reminder"); while
    /// a card waits, a typed "cancel" answers the card before this is read (`AideSession`).
    private static let deletePattern =
        "^(?:delete|remove|drop|erase|scrap|discard|get rid of|cancel) \(object)$"

    private static let movePattern =
        "^(?:move|reschedule|push|shift|change|postpone|make) \(object)(?: back| forward| out)? (?:to |till |until |for |at |on )?(.+)$"

    static func parse(_ raw: String, now: Date, calendar: Calendar) -> ReminderFollowUp? {
        let text = normalized(raw)
        guard !text.isEmpty else { return nil }
        if text.range(of: deletePattern, options: .regularExpression) != nil {
            return .delete
        }
        for pattern in [timeChangePattern, movePattern] {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text)
            else { continue }
            return moveTarget(String(text[range]), now: now, calendar: calendar)
        }
        return nil
    }

    /// "change its time to 9 am", "set the time to 9", "change its date to Friday".
    private static let timeChangePattern =
        "^(?:change|move|set|make|update|shift|push|put) (?:its|it's|the|this|that|this one's|that one's|the reminder's) (?:due time|reminder time|time|due date|date|day) (?:to |for |at |on )?(.+)$"

    /// Lower case, plain apostrophes, no commas or end punctuation, and without the words around
    /// the request that do not change it.
    static func normalized(_ raw: String) -> String {
        var text = raw.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: ",", with: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?").union(.whitespacesAndNewlines))
        text = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        var changed = true
        while changed {
            changed = false
            for leadIn in leadIns where text.hasPrefix(leadIn) {
                text = String(text.dropFirst(leadIn.count))
                changed = true
            }
            for tail in tails where text.hasSuffix(tail) {
                text = String(text.dropLast(tail.count))
                changed = true
            }
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// "5pm", "at 5:30 pm", "tomorrow", "tomorrow 6pm", "friday at 18:00", "tomorrow at the same
    /// time". Nil when the words are not completely a day and/or a time.
    private static func moveTarget(_ when: String, now: Date, calendar: Calendar) -> ReminderFollowUp? {
        var words = when.split(separator: " ").map(String.init)
        // "tomorrow at the same time": only the day changes.
        for ending in [["at", "the", "same", "time"], ["the", "same", "time"], ["same", "time"]]
        where words.count > ending.count && Array(words.suffix(ending.count)) == ending {
            words.removeLast(ending.count)
            break
        }
        guard !words.isEmpty, words.count <= 6 else { return nil }

        // A time alone keeps the reminder's own day.
        var timeWords = words
        if timeWords.first == "at" { timeWords.removeFirst() }
        if (1...2).contains(timeWords.count) {
            let joined = timeWords.joined()
            if joined == "noon" {
                return .move(newDate: nil, newTime: "12:00")
            }
            if let time = ReminderMatcher.parseTime(joined) {
                return .move(newDate: nil, newTime: String(format: "%02d:%02d", time.hour, time.minute))
            }
        }

        if case .due(let due) = WhenWords.reading(words, now: now, calendar: calendar) {
            return .move(newDate: due, newTime: nil)
        }
        // "tomorrow 6pm": the "at" left out.
        for split in 1..<words.count where words[split - 1] != "at" {
            let tail = words[split...].joined()
            guard ReminderMatcher.parseTime(tail) != nil else { continue }
            let withAt = Array(words[..<split]) + ["at", tail]
            if case .due(let due) = WhenWords.reading(withAt, now: now, calendar: calendar) {
                return .move(newDate: due, newTime: nil)
            }
        }
        return nil
    }
}

/// A reminder reply built in code for "delete this" or "move it": what is shown, what is read
/// aloud, the change waiting for Yes, and the buttons for "Which one do you mean?".
struct ReminderFollowUpOutput: Equatable, Sendable {
    var text: String
    var spoken: String
    var confirmation: UUID?
    var choices: [MessageChoice] = []
}

/// Resolves "this", "it" or "that" to the reminder just shown, with no model turn: the reminder
/// last talked about, else the only one the last list showed. With several shown, it asks which,
/// with a button for each.
struct ReminderFollowUps {
    let state: ReminderConversationState
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date

    /// The most buttons under "Which one do you mean?".
    static let mostChoices = ConversationSummary.maximumListedLines

    static let whichOne = "Which one do you mean? Tap it below."

    /// The reply, or nil when nothing shown can be "this" (the message then goes on as before).
    func answer(_ request: ReminderFollowUp) -> ReminderFollowUpOutput? {
        if let focus = state.focus {
            return offer(request, for: focus)
        }
        let shown = state.lastListed.filter { !$0.isCompleted }
        switch shown.count {
        case 0:
            return nil
        case 1:
            return offer(request, for: shown[0])
        default:
            return askWhich(shown, request: request)
        }
    }

    /// The owner tapped a reminder under "Which one do you mean?". Nil when the button is not one
    /// of these.
    func choose(_ id: UUID) -> ReminderFollowUpOutput? {
        guard let chosen = state.takeChoice(id) else { return nil }
        if let output = offer(chosen.request, for: chosen.item) {
            return output
        }
        let text = "I couldn't work out the new time, so nothing was changed. Say it again, for example: move it to 5pm."
        return ReminderFollowUpOutput(text: text, spoken: text)
    }

    private func askWhich(_ items: [ReminderItem], request: ReminderFollowUp) -> ReminderFollowUpOutput {
        var choices: [UUID: ReminderItem] = [:]
        var buttons: [MessageChoice] = []
        for item in items.prefix(Self.mostChoices) {
            let id = UUID()
            choices[id] = item
            let title = SpokenReminder.title(item)
            let when = item.due.map {
                ReminderChangeReply.dueText($0, calendar: calendar, locale: locale, now: now(), short: true)
            } ?? "no date"
            buttons.append(MessageChoice(id: id, title: "\(title) (\(when))"))
        }
        state.setChoices(choices, for: request)
        return ReminderFollowUpOutput(text: Self.whichOne, spoken: Self.whichOne, choices: buttons)
    }

    /// The Yes and Cancel card for this reminder, or nil when a move's new time cannot be read.
    func offer(_ request: ReminderFollowUp, for item: ReminderItem) -> ReminderFollowUpOutput? {
        // One change per reply: anything offered before this reply is not this reply's.
        _ = state.takeOffered()
        defer { _ = state.takeOffered() }
        let spokenItem = SpokenReminder.line(item, now: now(), calendar: calendar, locale: locale)
        switch request {
        case .delete:
            let change = PendingReminderChange(reminder: item, kind: .delete)
            guard state.offer(change) else { return nil }
            return ReminderFollowUpOutput(
                text: ReminderChangeReply.confirmDelete(item, calendar: calendar, locale: locale),
                spoken: "\(spokenItem). Delete it?",
                confirmation: change.id)
        case .move(let newDate, let newTime):
            switch MoveTarget(calendar: calendar).resolve(original: item.due, newDate: newDate, newTime: newTime, now: now()) {
            case .valid(let due):
                let change = PendingReminderChange(reminder: item, kind: .move(to: due))
                guard state.offer(change) else { return nil }
                let newWhen = SpokenReminder.when(due, now: now(), calendar: calendar, locale: locale)
                return ReminderFollowUpOutput(
                    text: ReminderChangeReply.confirmMove(item, to: due, calendar: calendar, locale: locale),
                    spoken: "\(spokenItem). Move it to \(newWhen)?",
                    confirmation: change.id)
            case .inPast(let due):
                let text = "\(DueDateFormat.spelledOut(due, calendar: calendar, locale: locale)) is already in the past, so \"\(item.title)\" was not moved. When should it move to?"
                let newWhen = SpokenReminder.when(due, now: now(), calendar: calendar, locale: locale)
                return ReminderFollowUpOutput(
                    text: text,
                    spoken: "\(SpokenReminder.title(item)): \(newWhen) has already passed, so it was not moved. When should it move to?")
            case .unreadable:
                return nil
            }
        }
    }
}
