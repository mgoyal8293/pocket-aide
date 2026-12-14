import Foundation

/// Reminder requests answered in code, before any model turn: a new reminder ("remind me to send
/// salary slip on 30th each month"), the answer to the one question a draft asked ("Each month",
/// "30th"), a correction straight after one was made ("no, make it 4:30"), listings and searches
/// ("Today's reminders, show me", "do I have reminder for rent?"), and "done" for the reminder just
/// talked about. Every reply is built from what Reminders holds.
struct ReminderDesk {
    let store: any ReminderStore
    let state: ReminderConversationState
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date

    private var reader: ReminderRequestReader {
        ReminderRequestReader(now: now(), calendar: calendar, locale: locale, focus: state.focus)
    }

    private var followUps: ReminderFollowUps {
        ReminderFollowUps(state: state, calendar: calendar, locale: locale, now: now)
    }

    // MARK: Drafts and new requests

    /// The answer to the draft's question, or nil when the message is not one. "Leave it" drops it.
    func answerDraft(_ text: String) async -> ReminderFollowUpOutput? {
        guard let draft = state.draft else { return nil }
        let words = YesWords.normalized(text)
        if YesWords.isNo(text) || ["leave it", "chhodo", "chodo", "forget it", "never mind", "no leave it", "not now", "skip"].contains(words) {
            state.setDraft(nil)
            let line = draft.title.isEmpty ? "Okay, not added." : "Okay, not added: \"\(draft.title)\"."
            return ReminderFollowUpOutput(text: line, spoken: line)
        }
        guard let ask = reader.answer(text, to: draft) else { return nil }
        return await act(ask)
    }

    /// A new reminder request read in code, or nil when the message is not one. `bare` allows one
    /// with no "remind me" in it.
    func request(_ text: String, bare: Bool = true) async -> ReminderFollowUpOutput? {
        var reader = self.reader
        reader.allowsBareRequest = bare
        guard let ask = reader.read(text) else { return nil }
        return await act(ask)
    }

    private func act(_ ask: ReminderRequestOutcome) async -> ReminderFollowUpOutput {
        switch ask {
        case .cannot(let line):
            state.setDraft(nil)
            return ReminderFollowUpOutput(text: line, spoken: line)
        case .needs(let draft, let question):
            state.setDraft(draft)
            state.setTopic("reminders")
            return ReminderFollowUpOutput(text: question, spoken: question)
        case .create(let plans):
            state.setDraft(nil)
            return await create(plans)
        }
    }

    /// Saves each reminder, unless one like it is already there - then a card asks first.
    func create(_ plans: [ReminderPlan]) async -> ReminderFollowUpOutput {
        let access = await store.requestAccess()
        guard access == .granted else {
            let line = "I couldn't set that reminder: \(ReminderAccessText.reason(access)) Nothing was set."
            return ReminderFollowUpOutput(text: line, spoken: line)
        }
        var lines: [String] = []
        var spoken: [String] = []
        var confirmation: UUID?
        for plan in plans {
            let draft = ReminderDraft(title: plan.title, due: plan.due, notes: nil, repeats: plan.repeats, repeatEnds: plan.repeatEnds)
            if plans.count == 1, let twin = await existing(like: plan) {
                _ = state.takeOffered()
                let change = PendingReminderChange(reminder: twin, kind: .create(draft))
                if state.offer(change) {
                    _ = state.takeOffered()
                    confirmation = change.id
                    let when = DueDateFormat.spelledOut(twin.due ?? plan.due, calendar: calendar, locale: locale)
                    let line = "You already have \"\(twin.title)\" on \(when). Add another one anyway?"
                    return ReminderFollowUpOutput(text: line, spoken: line, confirmation: confirmation)
                }
            }
            do {
                let saved = try await store.save(draft)
                state.setFocus(saved)
                state.noteCreated(saved)
                spoken.append(CreateReminderTool.spoken(saved, now: now(), calendar: calendar, locale: locale))
                lines.append(Self.createdLine(saved, notes: plan.notes, calendar: calendar, locale: locale, bullet: plans.count > 1))
            } catch {
                lines.append("\"\(plan.title)\" was not added: Reminders could not save it (\(error.localizedDescription)).")
            }
        }
        state.setTopic("reminders")
        if plans.count > 1 {
            lines.insert("\(plans.count) reminders set:", at: 0)
        }
        let text = lines.joined(separator: "\n")
        return ReminderFollowUpOutput(text: text, spoken: spoken.count == 1 ? spoken[0] : text)
    }

    /// A reminder with the same title on the same day, already in Reminders.
    private func existing(like plan: ReminderPlan) async -> ReminderItem? {
        let window = ReminderWindow(.all, includeCompleted: false, now: now(), calendar: calendar)
        guard let items = try? await store.reminders(matching: window.query).filter(window.contains) else { return nil }
        let title = Self.plain(plan.title)
        return items.first { item in
            guard !item.isCompleted, Self.plain(item.title) == title, let due = item.due else { return false }
            return calendar.isDate(due.date, inSameDayAs: plan.due.date)
        }
    }

    private static func plain(_ title: String) -> String {
        title.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// "Created the reminder "send salary slip", every month on the 30th at 9:00 am, starting
    /// Wednesday, 30 December 2026." - the title as he said it, the date in full.
    static func createdLine(_ item: ReminderItem, notes: [String], calendar: Calendar, locale: Locale, bullet: Bool = false) -> String {
        var line: String
        if let due = item.due {
            if let repeats = item.repeats {
                let time = due.hasTime ? " at \(DueDateFormat.timeOfDay(due.date, calendar: calendar, locale: locale))" : ""
                line = "\"\(item.title)\", \(repeats.text(locale: locale))\(time), starting \(DueDateFormat.spelledOut(DueDate(date: due.date, hasTime: false), calendar: calendar, locale: locale))."
            } else {
                line = "\"\(item.title)\", due \(DueDateFormat.spelledOut(due, calendar: calendar, locale: locale))."
            }
        } else {
            line = "\"\(item.title)\", with no due date."
        }
        line = (bullet ? "• " : "Created the reminder ") + line
        if !notes.isEmpty {
            line += " " + notes.joined(separator: " ")
        }
        return line
    }

    // MARK: Corrections straight after

    /// "afternoon", "no make it 4:30", "actually make it 7", "no I meant friday", "wait 6 not 7",
    /// "no, 11": said straight after a reminder was made, shown alone or put on a card, they change
    /// that one - on a new card, never as a second reminder.
    func correction(_ text: String) -> ReminderFollowUpOutput? {
        guard state.shownJustBefore, state.topic == "reminders", let focus = state.focus, !focus.isCompleted else { return nil }
        var words = ReminderRequestReader.words(text).keys.filter { $0 != "," && $0 != "-" }
        guard !words.isEmpty, words.count <= 8 else { return nil }
        // "6 not 7": the part after "not" is what it was.
        if let not = words.firstIndex(of: "not"), not > 0 {
            words = Array(words[..<not])
        }
        let cues: Set<String> = ["no", "nah", "nope", "actually", "wait", "sorry", "oh", "ok", "okay", "i", "meant", "mean", "move", "shift", "reschedule",
                                 "make", "it", "change", "to", "rather", "instead", "set", "put", "for", "at", "on", "please", "pls", "then", "the", "time", "that"]
        let hadCue = words.contains { ["no", "actually", "wait", "sorry", "meant", "make", "rather", "instead", "nah", "move", "shift", "reschedule"].contains($0) }
        let (reading, used) = WhenReader(now: now(), calendar: calendar).read(words)
        let rest = words.indices.filter { !used.contains($0) && !cues.contains(words[$0]) }
        if rest.isEmpty, let impossible = reading.impossibleDate {
            let line = "\(impossible) is not a real date, so \"\(focus.title)\" was not moved. Which date did you mean?"
            return ReminderFollowUpOutput(text: line, spoken: line)
        }
        guard rest.isEmpty, reading.hasDay || reading.hasTime, reading.repeats == nil else { return nil }
        // A bare "tomorrow" or "5pm" counts too; anything else needs a word that marks a change.
        guard hadCue || words.count <= 3 else { return nil }

        // Built on the card still waiting for this reminder, else on the reminder as it is.
        var base = focus.due
        if let pending = state.pending, pending.reminder.id == focus.id, case .move(let target) = pending.kind {
            base = target
        }
        guard let base else { return nil }
        var day = reading.day ?? calendar.startOfDay(for: base.date)
        let baseParts = calendar.dateComponents([.hour, .minute], from: base.date)
        var hour = base.hasTime ? (baseParts.hour ?? 9) : 9
        var minute = base.hasTime ? (baseParts.minute ?? 0) : 0
        if let exact = reading.exact {
            day = calendar.startOfDay(for: exact)
            let parts = calendar.dateComponents([.hour, .minute], from: exact)
            hour = parts.hour ?? hour
            minute = parts.minute ?? minute
        } else if let newHour = reading.hour {
            minute = reading.minute ?? 0
            if reading.guessedHalf || newHour <= 12 && reading.defaultedFrom == nil && !text.lowercased().contains("am") && !text.lowercased().contains("pm") {
                // A bare hour keeps the half of the day the reminder had: "6 not 7" for 7 AM is 6 AM.
                let said = newHour % 12
                hour = (baseParts.hour ?? 0) >= 12 ? said + 12 : said
                if said == 0 && (baseParts.hour ?? 0) >= 12 { hour = 12 }
            } else {
                hour = newHour
            }
        }
        let ymd = calendar.dateComponents([.year, .month, .day], from: day)
        let stamp = String(format: "%04d-%02d-%02dT%02d:%02d", ymd.year ?? 0, ymd.month ?? 0, ymd.day ?? 0, hour, minute)
        return followUps.offer(.move(newDate: stamp, newTime: nil), for: focus)
    }

    // MARK: Snooze, shift, rename, delete several

    /// "later, 30 min", "snooze 10 min", "remind me again in an hour": the reminder just due (or
    /// just talked about) moves on by that much, on a card.
    func snooze(_ text: String) async -> ReminderFollowUpOutput? {
        let keys = ReminderRequestReader.words(text).keys.filter { $0 != "," }
        guard keys.contains(where: { ["later", "snooze", "again"].contains($0) }), keys.count <= 7,
              let minutes = Self.minutes(in: keys), minutes > 0
        else { return nil }
        guard let target = await justDue() ?? state.focus else { return nil }
        let due = DueDate(date: now().addingTimeInterval(TimeInterval(minutes * 60)), hasTime: true)
        return offerMove(target, to: due)
    }

    /// "prepone dentist by 1 hour", "postpone the gym by 30 min", "push it by an hour": earlier or
    /// later by that much, on a card. "push everything after lunch by an hour" moves what the last
    /// list showed after that one.
    /// "move the amex payment reminder to 2 days earlier": the same, with the direction said last.
    func shift(_ text: String) async -> ReminderFollowUpOutput? {
        let keys = ReminderRequestReader.words(text).keys.filter { $0 != "," }
        let directions = ["earlier": true, "sooner": true, "later": false]
        let said = keys.last.flatMap { directions[$0] }
        guard let verb = keys.first,
              let by = keys.firstIndex(of: "by") ?? (said != nil ? keys.lastIndex(of: "to") : nil), by > 0
        else { return nil }
        let earlier = ["prepone", "advance", "preponed"].contains(verb) || said == true
        guard earlier || ["postpone", "push", "delay", "shift", "move"].contains(verb),
              let minutes = Self.minutes(in: Array(keys[(by + 1)...])) ?? Self.days(in: Array(keys[(by + 1)...])),
              minutes > 0
        else { return nil }
        let subject = Array(keys[1..<by])
        var targets: [ReminderItem] = []
        if let after = subject.firstIndex(of: "after"), subject.contains(where: { ["everything", "all", "rest"].contains($0) }) {
            let named = subject[(after + 1)...].joined(separator: " ")
            let listed = state.lastListed
            guard let anchor = listed.firstIndex(where: { ReminderMatcher(calendar: calendar).matches(title: named, time: nil, among: [$0]).count == 1 }) else { return nil }
            targets = Array(listed[(anchor + 1)...]).filter { !$0.isCompleted }
        } else if ReminderMatcher.words(subject.joined(separator: " ")).isEmpty {
            if let focus = state.focus { targets = [focus] }
        } else {
            let finder = ReminderFinder(store: store, state: state, calendar: calendar, now: now)
            switch await finder.find(title: subject.joined(separator: " "), time: nil) {
            case .found(let item): targets = [item]
            default: return nil
            }
        }
        guard targets.count == 1, let target = targets.first, let due = target.due else { return nil }
        let moved = due.date.addingTimeInterval(TimeInterval((earlier ? -minutes : minutes) * 60))
        return offerMove(target, to: DueDate(date: moved, hasTime: true))
    }

    /// "rename it to call HDFC", "sorry, Raghu not Raju": a new title for the reminder just talked
    /// about, on a card.
    func rename(_ text: String) -> ReminderFollowUpOutput? {
        guard state.shownJustBefore, let focus = state.focus else { return nil }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var newTitle: String?
        if let match = cleaned.range(of: "^(?:please |can you |ok |okay )?(?:rename|retitle|call) (?:it|this|that|the reminder) (?:to|as) ", options: [.regularExpression, .caseInsensitive]) {
            newTitle = String(cleaned[match.upperBound...])
        } else if let match = cleaned.range(of: "^(?:sorry,? |no,? |oops,? )?([\\p{L}]+) not ([\\p{L}]+)[.!]?$", options: [.regularExpression, .caseInsensitive]) {
            // "Raghu not Raju": the second name, in the title, becomes the first.
            let words = String(cleaned[match]).components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
            if let not = words.lastIndex(where: { $0.lowercased() == "not" }), not > 0, not + 1 < words.count {
                let right = words[not - 1], wrong = words[not + 1]
                if let range = focus.title.range(of: wrong, options: .caseInsensitive) {
                    newTitle = focus.title.replacingCharacters(in: range, with: right)
                }
            }
        }
        guard var title = newTitle?.trimmingCharacters(in: CharacterSet(charactersIn: " .!\"'")), !title.isEmpty else { return nil }
        title = title.prefix(1).uppercased() + title.dropFirst()
        _ = state.takeOffered()
        defer { _ = state.takeOffered() }
        let change = PendingReminderChange(reminder: focus, kind: .rename(title))
        guard state.offer(change) else { return nil }
        let line = "Rename this reminder?\n• \(focus.title)\nNew title: \(title)"
        return ReminderFollowUpOutput(text: line, spoken: "Rename \(focus.title) to \(title)?", confirmation: change.id)
    }

    /// "delete all reminders", "clear todays reminders": one card listing every one.
    func deleteSeveral(_ text: String) async -> ReminderFollowUpOutput? {
        let lower = " " + YesWords.normalized(text).replacingOccurrences(of: "'", with: "") + " "
        guard lower.range(of: " (delete|remove|clear|erase) (all )?(my |the )?(all )?(todays |today |tomorrows )?reminders( for today| for tomorrow)? ", options: .regularExpression) != nil,
              lower.contains(" all ") || lower.contains("today") || lower.contains("tomorrow") || lower.hasPrefix(" clear")
        else { return nil }
        let range: ReminderRange = lower.contains("today") ? .today : lower.contains("tomorrow") ? .tomorrow : .all
        let window = ReminderWindow(range, includeCompleted: false, now: now(), calendar: calendar)
        let items = ReminderListReply.sorted(((try? await store.reminders(matching: window.query)) ?? []).filter(window.contains).filter { !$0.isCompleted })
        guard let first = items.first else {
            let line = range == .all ? "You have no reminders to delete." : "There are no reminders \(range == .today ? "today" : "tomorrow") to delete."
            return ReminderFollowUpOutput(text: line, spoken: line)
        }
        _ = state.takeOffered()
        defer { _ = state.takeOffered() }
        let change = PendingReminderChange(reminder: first, kind: .deleteMany(items))
        guard state.offer(change) else { return nil }
        state.setLastListed(items)
        let lines = items.map { item in
            "• \(item.title) - \(item.due.map { DueDateFormat.spelledOut($0, calendar: calendar, locale: locale) } ?? "no date")\(item.repeats.map { " (\($0.text(locale: locale)) - the whole series)" } ?? "")"
        }
        let what = range == .all ? "all \(items.count) reminders" : "\(items.count) reminder\(items.count == 1 ? "" : "s") \(range == .today ? "today" : "tomorrow")"
        let text = (["Delete \(what)?"] + lines).joined(separator: "\n")
        return ReminderFollowUpOutput(text: text, spoken: "Delete \(what)?", confirmation: change.id)
    }

    private func offerMove(_ item: ReminderItem, to due: DueDate) -> ReminderFollowUpOutput? {
        let ymd = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: due.date)
        let stamp = String(format: "%04d-%02d-%02dT%02d:%02d", ymd.year ?? 0, ymd.month ?? 0, ymd.day ?? 0, ymd.hour ?? 0, ymd.minute ?? 0)
        return followUps.offer(.move(newDate: stamp, newTime: nil), for: item)
    }

    /// The reminder that came due in the last quarter of an hour and is not done.
    private func justDue() async -> ReminderItem? {
        let window = ReminderWindow(.today, includeCompleted: false, now: now(), calendar: calendar)
        let items = (try? await store.reminders(matching: window.query).filter(window.contains)) ?? []
        return items.filter { item in
            guard !item.isCompleted, let due = item.due?.date else { return false }
            return due <= now().addingTimeInterval(60) && due >= now().addingTimeInterval(-15 * 60)
        }.max { ($0.due?.date ?? .distantPast) < ($1.due?.date ?? .distantPast) }
    }

    /// "30 min", "1 hour", "an hour", "half an hour", "2 hrs" anywhere in the words.
    /// "2 days", "a day": in minutes, for moving a reminder by whole days.
    static func days(in keys: [String]) -> Int? {
        for (index, key) in keys.enumerated() where index + 1 < keys.count && ["day", "days"].contains(keys[index + 1]) {
            let amount: Int? = Int(key) ?? WhenReader.numberWords[key] ?? (["a", "an", "one"].contains(key) ? 1 : nil)
            if let amount { return amount * 24 * 60 }
        }
        return nil
    }

    static func minutes(in keys: [String]) -> Int? {
        for (index, key) in keys.enumerated() {
            let next = index + 1 < keys.count ? keys[index + 1] : ""
            let afterNext = index + 2 < keys.count ? keys[index + 2] : ""
            if key == "half", next == "an" || next == "a", ["hour", "hr"].contains(afterNext) { return 30 }
            var amount: Int?
            var unit = next
            if let number = Int(key) { amount = number }
            else if ["an", "a", "one"].contains(key) { amount = 1 }
            else if let number = WhenReader.numberWords[key] { amount = number }
            else {
                // "30min", "2hrs".
                let digits = key.prefix { $0.isNumber }
                if !digits.isEmpty { amount = Int(digits); unit = String(key.dropFirst(digits.count)) }
            }
            guard let amount else { continue }
            switch unit {
            case "min", "mins", "minute", "minutes", "m": return amount
            case "hour", "hours", "hr", "hrs", "h": return amount * 60
            default: continue
            }
        }
        return nil
    }

    // MARK: A new repeat

    /// "make gym only weekdays", "make it monthly", "change gym to every day": how one reminder
    /// repeats, on a card.
    func changeRepeat(_ text: String) async -> ReminderFollowUpOutput? {
        let keys = ReminderRequestReader.words(text).keys.filter { $0 != "," }
        guard let verb = keys.first, ["make", "change", "set", "turn", "switch"].contains(verb), keys.count <= 7 else { return nil }
        let (reading, used) = WhenReader(now: now(), calendar: calendar).read(Array(keys.dropFirst()))
        guard reading.repeats != nil || reading.repeatNeedsDay || reading.repeatNeedsWeekday, reading.hour == nil else { return nil }
        let fillers: Set<String> = ["it", "this", "that", "only", "to", "on", "the", "reminder", "reminders", "just", "a", "repeat", "repeating", "into"]
        let named = keys.dropFirst().enumerated().filter { !used.contains($0.offset) && !fillers.contains($0.element) }.map(\.element)
        var target: ReminderItem?
        if named.isEmpty {
            target = state.focus
        } else {
            let finder = ReminderFinder(store: store, state: state, calendar: calendar, now: now)
            if case .found(let item) = await finder.find(title: named.joined(separator: " "), time: nil) { target = item }
        }
        guard let item = target, let due = item.due else { return nil }
        var repeats = reading.repeats
        if repeats == nil, reading.repeatNeedsDay { repeats = .monthly(day: calendar.component(.day, from: due.date)) }
        if repeats == nil, reading.repeatNeedsWeekday { repeats = .weekly(weekday: calendar.component(.weekday, from: due.date)) }
        guard let newRepeat = repeats else { return nil }
        _ = state.takeOffered()
        defer { _ = state.takeOffered() }
        let change = PendingReminderChange(reminder: item, kind: .setRepeat(newRepeat))
        guard state.offer(change) else { return nil }
        let time = due.hasTime ? " at \(DueDateFormat.timeOfDay(due.date, calendar: calendar, locale: locale))" : ""
        let was = item.repeats.map { "It repeats \($0.text(locale: locale)) now." } ?? "It doesn't repeat now."
        var line = "Change how this reminder repeats?\n• \(item.title)\nNew: \(newRepeat.text(locale: locale))\(time)\n\(was)"
        if let note = newRepeat.shortMonthNote { line += " " + note }
        return ReminderFollowUpOutput(text: line, spoken: "Make \(item.title) repeat \(newRepeat.text(locale: locale))?", confirmation: change.id)
    }

    // MARK: Same again, the last one added, undo, old ones

    /// "same for saturday", "same on friday": the reminder just made, again on that day at its time.
    func sameAgain(_ text: String) async -> ReminderFollowUpOutput? {
        guard let focus = state.focus, let due = focus.due, due.hasTime else { return nil }
        let keys = ReminderRequestReader.words(text).keys.filter { $0 != "," }
        guard keys.contains("same") || keys.contains("too") || keys.contains("also"), keys.count <= 6 else { return nil }
        let fillers: Set<String> = ["same", "for", "on", "and", "too", "also", "the", "thing", "please", "pls", "again", "one", "do", "it", "as", "well"]
        let (reading, used) = WhenReader(now: now(), calendar: calendar).read(keys)
        let rest = keys.indices.filter { !used.contains($0) && !fillers.contains(keys[$0]) }
        guard rest.isEmpty, let day = reading.day, reading.hour == nil else { return nil }
        let parts = calendar.dateComponents([.hour, .minute], from: due.date)
        guard let at = calendar.date(bySettingHour: parts.hour ?? 9, minute: parts.minute ?? 0, second: 0, of: day), at > now() else { return nil }
        return await create([ReminderPlan(title: focus.title, due: DueDate(date: at, hasTime: true))])
    }

    /// "delete the last reminder I added": the one made last in this conversation, on a card.
    func lastAdded(_ text: String) -> ReminderFollowUpOutput? {
        let lower = YesWords.normalized(text)
        guard lower.range(of: "(delete|remove|cancel|move|change) (the )?(last|latest|recent|most recent) (reminder|one) (i|you) (added|created|made|set|just added)", options: .regularExpression) != nil,
              let item = state.lastCreated
        else { return nil }
        guard lower.hasPrefix("delete") || lower.hasPrefix("remove") || lower.hasPrefix("cancel") else { return nil }
        return followUps.offer(.delete, for: item)
    }

    /// "undo" straight after a move made on Yes: a card to put it back.
    func undo(_ text: String) async -> ReminderFollowUpOutput? {
        guard ["undo", "undo it", "undo that", "undo this", "put it back", "revert", "revert it", "change it back"].contains(YesWords.normalized(text)),
              let before = state.lastMove, let due = before.due
        else { return nil }
        state.noteMoved(from: nil)
        let current = try? await store.reminder(id: before.id)
        return offerMove(current ?? before, to: due)
    }

    /// "should I delete old reminders?": what is old, and how to clear it - no card unless asked.
    func oldReminders(_ text: String) async -> ReminderFollowUpOutput? {
        let lower = YesWords.normalized(text)
        guard lower.range(of: "^(should|shall|can|do) (i|we) (delete|clear|remove) (the |my )?(old|completed|done|past) reminders", options: .regularExpression) != nil
        else { return nil }
        let all = (try? await store.reminders(matching: ReminderQuery(start: nil, end: nil, includeUndated: true, includeCompleted: true))) ?? []
        let completed = all.filter(\.isCompleted)
        let overdue = all.filter { !$0.isCompleted && ($0.due?.date ?? .distantFuture) < calendar.startOfDay(for: now()) }
        if completed.isEmpty && overdue.isEmpty {
            let line = "You have no old reminders - nothing completed or overdue - so there's nothing to clear."
            return ReminderFollowUpOutput(text: line, spoken: line)
        }
        var parts: [String] = []
        if !completed.isEmpty {
            parts.append("\(completed.count) completed (\(completed.prefix(3).map(\.title).joined(separator: ", ")))")
        }
        if !overdue.isEmpty {
            parts.append("\(overdue.count) overdue (\(overdue.prefix(3).map(\.title).joined(separator: ", ")))")
        }
        let line = "You have \(parts.joined(separator: " and ")). That's your call - nothing is deleted unless you ask, for example: delete the completed reminders."
        return ReminderFollowUpOutput(text: line, spoken: line)
    }

    // MARK: "Which one do you mean?"

    /// "saturday one", "the 1pm one", "the second", "the wednesday call mummy": the answer to
    /// "Which one do you mean?" picks one of the reminders it named, and its card comes at once.
    func pick(_ text: String) -> ReminderFollowUpOutput? {
        guard state.shownJustBefore, let asking = state.asking, !asking.items.isEmpty else { return nil }
        let fillers: Set<String> = ["the", "one", "that", "this", "it", "please", "pls", "delete", "remove", "move", "on",
                                    "at", "for", "reminder", "ok", "okay", "yes", "wala", "vala", "waala", "due", ",", "-", "of"]
        let keys = ReminderRequestReader.words(text).keys.filter { !fillers.contains($0) }
        guard !keys.isEmpty, keys.count <= 4 else { return nil }
        var candidates = asking.items
        for key in keys {
            if let position = ReminderMatcher.ordinal(key, count: asking.items.count) {
                guard position >= 1, position <= asking.items.count else { return nil }
                candidates = candidates.filter { $0.id == asking.items[position - 1].id }
            } else if let weekday = WhenReader.weekdayNames[key] {
                candidates = candidates.filter { $0.due.map { calendar.component(.weekday, from: $0.date) == weekday } ?? false }
            } else if let time = ReminderMatcher.parseTime(key) ?? ReminderMatcher.parseTime(key + ":00") {
                candidates = candidates.filter { item in
                    guard let due = item.due, due.hasTime else { return false }
                    let parts = calendar.dateComponents([.hour, .minute], from: due.date)
                    return (parts.hour ?? -1) % 12 == time.hour % 12 && parts.minute == time.minute
                }
            } else if ["today", "tomorrow", "tmrw"].contains(key) {
                let day = calendar.date(byAdding: .day, value: key == "today" ? 0 : 1, to: calendar.startOfDay(for: now()))!
                candidates = candidates.filter { $0.due.map { calendar.isDate($0.date, inSameDayAs: day) } ?? false }
            } else {
                candidates = candidates.filter { ReminderMatcher.titleHas($0.title.lowercased(), key) }
            }
        }
        guard candidates.count == 1 else { return nil }
        state.setAsking(nil, items: [])
        return followUps.offer(asking.request, for: candidates[0])
    }

    // MARK: "done"

    /// "done", "ho gaya", "mark it done": the reminder just talked about, or the one just due,
    /// is marked completed on Yes. Nil when the message is not that, or nothing fits.
    func done(_ text: String) async -> ReminderFollowUpOutput? {
        let words = YesWords.normalized(text)
        let phrases: Set<String> = ["done", "it's done", "its done", "ho gaya", "ho gya", "hogaya", "mark it done", "mark done",
                                    "mark as done", "mark it as done", "completed", "did it", "done it", "finished", "kar liya", "done with it"]
        guard phrases.contains(words) else { return nil }
        var target = state.focus
        if target == nil || target?.isCompleted == true {
            let window = ReminderWindow(.today, includeCompleted: false, now: now(), calendar: calendar)
            let items = (try? await store.reminders(matching: window.query).filter(window.contains)) ?? []
            target = items.filter { !$0.isCompleted && ($0.due?.date ?? .distantFuture) <= now().addingTimeInterval(60) }
                .max { ($0.due?.date ?? .distantPast) < ($1.due?.date ?? .distantPast) }
        }
        guard let target else { return nil }
        _ = state.takeOffered()
        defer { _ = state.takeOffered() }
        let change = PendingReminderChange(reminder: target, kind: .complete)
        guard state.offer(change) else { return nil }
        let line = "Mark \"\(target.title)\" done? It stays in Reminders as completed."
        return ReminderFollowUpOutput(text: line, spoken: line, confirmation: change.id)
    }

    // MARK: Listings and searches

    enum ListAsk: Equatable {
        case range(ReminderRange)
        case search(String)
    }

    /// "Show reminders", "Today's reminders, show me", "Can you show me reminders?", "anything
    /// tmrw?", "what's there this week", "which reminders I missed", "do I have reminder for rent?",
    /// "when is the dentist reminder". Nil for anything else.
    func listAsk(_ text: String) -> ListAsk? {
        let lower = " " + YesWords.normalized(text).replacingOccurrences(of: "'", with: "") + " "
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        if has(" remind (me|us) ") || has(" (delete|remove|move|cancel|clear|shift|push|prepone|postpone|rename|change|stop|add|set|create) ") {
            return nil
        }
        let mentionsReminders = has(" reminders? ") || has(" anything (tmrw|tomorrow|today) ") || has(" whats there ")
            || has(" what is there ") || has(" whats on ")
        guard mentionsReminders else { return nil }
        // A search: "reminder for rent", "any reminder about passport", "when is the dentist reminder".
        if let range = lower.range(of: " reminders? (?:for|about|of|regarding|mentioning) (.+?) $", options: .regularExpression) {
            let phrase = String(lower[range])
            let subject = phrase.replacingOccurrences(of: "^ reminders? (?:for|about|of|regarding|mentioning) ", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if Self.rangeWord(subject) == nil, !ReminderMatcher.words(subject).isEmpty {
                return .search(subject)
            }
        }
        if let match = lower.range(of: " when is (?:the |my )?(.+?) reminder ", options: .regularExpression) {
            let subject = String(lower[match]).replacingOccurrences(of: "^ when is (?:the |my )?", with: "", options: .regularExpression)
                .replacingOccurrences(of: " reminder $", with: "", options: .regularExpression)
            if !ReminderMatcher.words(subject).isEmpty { return .search(subject) }
        }
        if has(" (missed|overdue|pending|past due) ") { return .range(.overdue) }
        if has(" (today|todays|tonight) ") { return .range(.today) }
        if has(" (tomorrow|tmrw|tmr|tomorrows) ") { return .range(.tomorrow) }
        if has(" this week ") || has(" week ") {
            let weekday = calendar.component(.weekday, from: now())
            let toSunday = weekday == 1 ? 1 : 9 - weekday
            return .range(.upcoming(days: toSunday))
        }
        guard has(" (show|list|see|view|what|which|any|my|all|have|how many|tell|read|give) ") || has("^ reminders ") else { return nil }
        return .range(.all)
    }

    private static func rangeWord(_ text: String) -> ReminderRange? {
        switch text {
        case "today", "todays", "tonight": return .today
        case "tomorrow", "tmrw": return .tomorrow
        default: return nil
        }
    }

    /// The listing or search, built from Reminders.
    func list(_ ask: ListAsk) async -> ReminderFollowUpOutput {
        let tool = ListRemindersTool(store: store, calendar: calendar, locale: locale, now: now,
                                     board: ToolReplyBoard(), state: state)
        switch ask {
        case .range(let range):
            var text = await tool.listing(range, includeCompleted: false)
            if case .all = range, text.hasPrefix("No reminders") {
                text = "You have no reminders. Want me to add one? Say, for example: remind me tomorrow at 9 am to pay rent."
            }
            let spoken = state.takeSpoken()
            return ReminderFollowUpOutput(text: text, spoken: spoken.first ?? text)
        case .search(let subject):
            let access = await store.requestAccess()
            guard access == .granted else {
                let line = ReminderListReply.accessProblem(access)
                return ReminderFollowUpOutput(text: line, spoken: line)
            }
            let window = ReminderWindow(.all, includeCompleted: false, now: now(), calendar: calendar)
            let items = (try? await store.reminders(matching: window.query).filter(window.contains)) ?? []
            let words = ReminderMatcher.words(subject)
            let found = ReminderListReply.sorted(items.filter { item in
                let title = item.title.lowercased()
                return words.allSatisfy { word in title.contains(word) || title.contains(String(word.prefix(max(4, word.count - 1)))) }
            })
            let shownSubject = words.joined(separator: " ")
            guard !found.isEmpty else {
                let line = "No reminder mentions \(shownSubject). Want me to add one?"
                return ReminderFollowUpOutput(text: line, spoken: line)
            }
            state.setLastListed(found, request: nil)
            state.setTopic("reminders")
            let lines = found.map { item -> String in
                let when = item.due.map { DueDateFormat.spelledOut($0, calendar: calendar, locale: locale) } ?? "no date"
                let repeats = item.repeats.map { " (\($0.text(locale: locale)))" } ?? ""
                return "• \(item.title) - \(when)\(repeats)"
            }
            let header = found.count == 1 ? "1 reminder mentions \(shownSubject):" : "\(found.count) reminders mention \(shownSubject):"
            let text = ([header] + lines).joined(separator: "\n")
            let spoken = found.count == 1 ? SpokenReminder.line(found[0], now: now(), calendar: calendar, locale: locale) + "." : text
            return ReminderFollowUpOutput(text: text, spoken: spoken)
        }
    }
}
