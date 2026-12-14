import Foundation

/// Finds the one reminder a delete or move is about: by its position in the last list ("the
/// second one"); as the reminder last talked about when the owner names none ("move it");
/// otherwise first among the reminders the last list showed, then among those due in the next
/// `ReminderMatcher.upcomingDays` days.
struct ReminderFinder {
    enum Outcome: Equatable {
        case found(ReminderItem)
        case ambiguous([ReminderItem])
        case none
        /// No reminder can be picked (Reminders could not be read, or the position named is not
        /// in the last list); the text says why and changes nothing.
        case unreadable(String)
    }

    let store: any ReminderStore
    let state: ReminderConversationState
    let calendar: Calendar
    let now: @Sendable () -> Date

    func find(title: String?, time: String?, position: Int? = nil) async -> Outcome {
        let matcher = ReminderMatcher(calendar: calendar)
        let words = ReminderMatcher.words(title)
        let hasTime = !(time?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let shownCount = state.shownPositions.count

        // "the second one", "the last one": counted in the last list as shown.
        let ordinal = words.count == 1 ? ReminderMatcher.ordinal(words[0], count: shownCount) : nil
        if let counted = ordinal ?? position.flatMap({ $0 > 0 ? $0 : nil }) {
            switch state.item(atPosition: counted) {
            case .item(let item):
                // A position given beside other words must agree with them, or it is ignored.
                let otherWords = ordinal == nil && !words.isEmpty
                if !(otherWords || hasTime)
                    || !matcher.matches(title: otherWords ? title : nil, time: time, among: [item]).isEmpty {
                    return .found(item)
                }
            case .deleted(let item):
                if ordinal != nil || (words.isEmpty && !hasTime) {
                    return .unreadable("\"\(item.title)\" was already deleted, so nothing was changed.")
                }
            case .outOfRange(let count):
                if ordinal != nil || (words.isEmpty && !hasTime) {
                    return .unreadable(count == 0
                        ? "I haven't shown a list to count from yet. Ask to see your reminders first. Nothing was changed."
                        : "The list I last showed has \(count) reminder\(count == 1 ? "" : "s"), so there is no number \(counted). Nothing was changed.")
                }
            }
        }

        // "the other one": the one left of the last list, when exactly one is.
        if words == ["other"] {
            let left = state.lastListed.filter { !$0.isCompleted && $0.id != state.focus?.id }
            if left.count == 1 { return .found(left[0]) }
        }

        // "delete it", "move it to 5pm": the reminder last created, picked out or moved.
        if words.isEmpty && !hasTime, let focus = state.focus {
            return .found(focus)
        }
        // "change its time": the model may pass the reminder's own time as it read it, and a
        // "12:00 AM" read as "12:00" is noon on a 24-hour clock. The reminder last talked about at
        // that time, or at the same hour on the other half of the day, is the one meant.
        if words.isEmpty, hasTime, let focus = state.focus, Self.sameClockTime(focus, time, calendar: calendar) {
            return .found(focus)
        }

        let shown = matcher.matches(title: title, time: time, among: state.lastListed.filter { !$0.isCompleted })
        if let outcome = Self.outcome(shown) {
            return outcome
        }

        let access = await store.requestAccess()
        guard access == .granted else {
            return .unreadable(ReminderChangeReply.accessProblem(access))
        }
        let window = ReminderWindow(
            .upcoming(days: ReminderMatcher.upcomingDays), includeCompleted: false, now: now(), calendar: calendar)
        do {
            let upcoming = try await store.reminders(matching: window.query).filter(window.contains)
            return Self.outcome(matcher.matches(title: title, time: time, among: upcoming)) ?? .none
        } catch {
            return .unreadable("I couldn't read your reminders (\(error.localizedDescription)). Nothing was changed.")
        }
    }

    /// Whether `time` names the reminder's due time, read on either half of a 12-hour clock
    /// ("12:00" for 00:00, "1:00" for 13:00).
    static func sameClockTime(_ item: ReminderItem, _ time: String?, calendar: Calendar) -> Bool {
        guard let due = item.due, due.hasTime, let named = ReminderMatcher.parseTime(time) else { return false }
        let parts = calendar.dateComponents([.hour, .minute], from: due.date)
        guard let hour = parts.hour, let minute = parts.minute, minute == named.minute else { return false }
        return hour % 12 == named.hour % 12
    }

    private static func outcome(_ matches: [ReminderItem]) -> Outcome? {
        switch matches.count {
        case 0: return nil
        case 1: return .found(matches[0])
        default: return .ambiguous(ReminderListReply.sorted(matches))
        }
    }
}

/// Works out a move's new due date. "Tomorrow at the same time" keeps the time of day and changes
/// only the date; any new date and time is checked with slice 1's `DueDateValidator`.
struct MoveTarget {
    enum Outcome: Equatable {
        case valid(DueDate)
        /// The new due date is already past; the owner is asked again.
        case inPast(DueDate)
        /// The arguments could not be read; the text goes back to the model.
        case unreadable(String)
    }

    let calendar: Calendar

    func resolve(original: DueDate?, newDate rawDate: String?, newTime rawTime: String?, now: Date) -> Outcome {
        let dateText = rawDate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let timeText = rawTime?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !dateText.isEmpty || !timeText.isEmpty else {
            return .unreadable("Not moved: no new date or time was given. Call the tool again with newDate as yyyy-MM-dd and/or newTime as HH:mm.")
        }
        let validator = DueDateValidator(calendar: calendar)

        let day: Date
        var time: (hour: Int, minute: Int)?
        if dateText.isEmpty {
            guard let original else {
                return .unreadable("Not moved: the reminder has no date, so a new date is needed. Call the tool again with newDate as yyyy-MM-dd.")
            }
            day = calendar.startOfDay(for: original.date)
        } else {
            guard let parsed = validator.parse(dateText) else {
                return .unreadable("Not moved: the date \"\(dateText)\" could not be read. Call the tool again with newDate as yyyy-MM-dd.")
            }
            day = calendar.startOfDay(for: parsed.date)
            if parsed.hasTime {
                let parts = calendar.dateComponents([.hour, .minute], from: parsed.date)
                time = (parts.hour ?? 0, parts.minute ?? 0)
            }
        }

        if !timeText.isEmpty {
            guard let parsed = ReminderMatcher.parseTime(timeText) else {
                return .unreadable("Not moved: the time \"\(timeText)\" could not be read. Call the tool again with newTime as HH:mm.")
            }
            time = parsed
        } else if time == nil, let original, original.hasTime {
            // Same time of day as before, on the new date.
            let parts = calendar.dateComponents([.hour, .minute], from: original.date)
            time = (parts.hour ?? 0, parts.minute ?? 0)
        }

        let ymd = calendar.dateComponents([.year, .month, .day], from: day)
        var raw = String(format: "%04d-%02d-%02d", ymd.year ?? 0, ymd.month ?? 0, ymd.day ?? 0)
        if let time {
            raw += String(format: "T%02d:%02d", time.hour, time.minute)
        }
        switch validator.check(raw, now: now) {
        case .valid(let due):
            return .valid(due)
        case .inPast(let due):
            return .inPast(due)
        case .unreadable:
            return .unreadable("Not moved: the new date could not be read. Call the tool again with newDate as yyyy-MM-dd and newTime as HH:mm.")
        }
    }
}

/// Carries out a delete or move only after the owner taps Yes, and builds the reply from what
/// Reminders then holds. Cancel changes nothing.
struct ReminderChanges {
    let store: any ReminderStore
    let state: ReminderConversationState
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date

    static let notWaiting = "That request is no longer waiting for an answer, so nothing was changed. Ask again if you still want it."

    func confirm(_ id: UUID) async -> String {
        guard let change = state.takePending(id) else {
            return Self.notWaiting
        }
        let access = await store.requestAccess()
        guard access == .granted else {
            return ReminderChangeReply.accessProblem(access)
        }
        let reminderID = change.reminder.id

        if case .create(let draft) = change.kind {
            do {
                let saved = try await store.save(draft)
                state.setFocus(saved)
                state.noteCreated(saved)
                state.noteSpoken(CreateReminderTool.spoken(saved, now: now(), calendar: calendar, locale: locale))
                return ReminderDesk.createdLine(saved, notes: [], calendar: calendar, locale: locale)
            } catch {
                return "Reminders could not save \"\(draft.title)\" (\(error.localizedDescription)). Nothing was set."
            }
        }

        if case .deleteMany(let items) = change.kind {
            var deleted: [String] = []
            var failed: [String] = []
            for item in items {
                do {
                    try await store.delete(id: item.id)
                    state.replaceListed(id: item.id, with: nil)
                    deleted.append(item.title)
                } catch {
                    failed.append(item.title)
                }
            }
            var text = "Deleted \(deleted.count) reminder\(deleted.count == 1 ? "" : "s")."
            if !failed.isEmpty {
                text += " Reminders could not delete: \(failed.joined(separator: ", "))."
            }
            return text
        }

        do {
            guard let current = try await store.reminder(id: reminderID) else {
                state.replaceListed(id: reminderID, with: nil)
                return "\"\(change.reminder.title)\" is no longer in Reminders, so nothing was changed."
            }
            switch change.kind {
            case .delete:
                try await store.delete(id: reminderID)
                if try await store.reminder(id: reminderID) != nil {
                    return "Reminders still shows \"\(current.title)\", so it may not have been deleted. Please check the Reminders app."
                }
                state.replaceListed(id: reminderID, with: nil)
                state.noteSpoken("\(SpokenReminder.line(current, now: now(), calendar: calendar, locale: locale)). Deleted.")
                return "Deleted \"\(current.title)\" (it was due \(ReminderChangeReply.dueLine(current.due, calendar: calendar, locale: locale)))."

            case .create, .deleteMany:
                return Self.notWaiting

            case .setRepeat(let repeats):
                try await store.setRepeat(id: reminderID, to: repeats)
                guard let saved = try await store.reminder(id: reminderID) else {
                    return "I asked Reminders to change how \"\(current.title)\" repeats but could not read it back to check. Please look in the Reminders app."
                }
                state.replaceListed(id: reminderID, with: saved)
                return "\"\(saved.title)\" now repeats \(repeats.text(locale: locale))."

            case .rename(let title):
                try await store.rename(id: reminderID, to: title)
                guard let saved = try await store.reminder(id: reminderID), saved.title == title else {
                    return "I asked Reminders to rename \"\(current.title)\" but could not read it back to check. Please look in the Reminders app."
                }
                state.replaceListed(id: reminderID, with: saved)
                return "Renamed \"\(current.title)\" to \"\(saved.title)\"."

            case .complete:
                try await store.complete(id: reminderID)
                guard let saved = try await store.reminder(id: reminderID), saved.isCompleted else {
                    return "I asked Reminders to mark \"\(current.title)\" done but could not read it back to check. Please look in the Reminders app."
                }
                state.replaceListed(id: reminderID, with: saved)
                return "Marked \"\(saved.title)\" done. It stays in Reminders as completed."

            case .move(let due):
                if ReminderWindow.isOverdue(due, now: now(), calendar: calendar) {
                    return "\(DueDateFormat.spelledOut(due, calendar: calendar, locale: locale)) has passed since you asked, so nothing was moved. When should it move to?"
                }
                try await store.reschedule(id: reminderID, to: due)
                state.noteMoved(from: current)
                guard let saved = try await store.reminder(id: reminderID) else {
                    return "I asked Reminders to move \"\(current.title)\" but could not read it back to check. Please look in the Reminders app."
                }
                state.replaceListed(id: reminderID, with: saved)
                if let newDue = saved.due {
                    state.noteSpoken("\(SpokenReminder.title(saved)), moved to \(SpokenReminder.when(newDue, now: now(), calendar: calendar, locale: locale)).")
                }
                return "Moved \"\(saved.title)\". It is now due \(ReminderChangeReply.dueLine(saved.due, calendar: calendar, locale: locale))."
            }
        } catch {
            let was = ReminderChangeReply.dueLine(change.reminder.due, calendar: calendar, locale: locale)
            return "I couldn't make that change - Reminders said: \(error.localizedDescription). \"\(change.reminder.title)\" is unchanged, still due \(was)."
        }
    }

    func cancel(_ id: UUID) -> String {
        guard let change = state.takePending(id) else {
            return "Okay, nothing was changed."
        }
        switch change.kind {
        case .create(let draft):
            return "Okay, I didn't add another \"\(draft.title)\"."
        case .deleteMany(let items):
            return "Okay, nothing was deleted - all \(items.count) reminders are kept."
        default:
            return "Cancelled. Nothing was changed - \"\(change.reminder.title)\" is kept as it was."
        }
    }
}
