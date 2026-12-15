import Foundation

/// A reminder before each card's payment is due - "HDFC card payment due in 3 days" - made through the
/// same Reminders path as every other reminder, one per card per cycle. The title holds the card's
/// name, never its number.
struct CardDueReminders {
    let vault: DocumentVault
    let reminders: any ReminderStore
    let defaults: UserDefaults
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date

    static let leadDays = 3
    static let cyclesKey = "cardDueReminderCycles"

    /// Makes the reminders this cycle still needs; returns their titles. A cycle a statement mail
    /// already set a reminder for gets none, and each one made is linked to its card, so the
    /// statement mail updates it instead of adding a second.
    @discardableResult
    func sync() async -> [String] {
        let cards = ((try? vault.all()) ?? []).filter { $0.kind == .card && $0.dueDay != nil }
        guard !cards.isEmpty else { return [] }
        var cycles = defaults.dictionary(forKey: Self.cyclesKey) as? [String: String] ?? [:]
        let ledger = BillLedger(defaults: defaults, now: now)
        let today = now()
        let needed = cards.compactMap { card -> (StoredDocument, Date, String)? in
            guard let day = card.dueDay else { return nil }
            let due = Self.nextDue(day: day, from: today, calendar: calendar)
            let cycle = Self.cycle(of: due, calendar: calendar)
            if cycles[card.id.uuidString] == cycle { return nil }
            if ledger.entry(key: BillLedger.cardKey(card.id), cycle: cycle) != nil {
                cycles[card.id.uuidString] = cycle
                return nil
            }
            return (card, due, cycle)
        }
        guard !needed.isEmpty, await reminders.requestAccess() == .granted else {
            defaults.set(cycles, forKey: Self.cyclesKey)
            return []
        }
        var made: [String] = []
        for (card, due, cycle) in needed {
            let draft = Self.draft(card, due: due, now: today, calendar: calendar, locale: locale)
            do {
                let saved = try await reminders.save(draft)
                cycles[card.id.uuidString] = cycle
                made.append(draft.title)
                ledger.save(BillEntry(key: BillLedger.cardKey(card.id), label: BillDesk.label(card, lastFour: nil), isCard: true,
                                      cycle: cycle, reminderID: saved.id, title: draft.title, due: due, amount: nil,
                                      paid: nil, completed: false, setAt: draft.due?.date))
            } catch {
                continue
            }
        }
        defaults.set(cycles, forKey: Self.cyclesKey)
        return made
    }

    /// The next day the payment is due, today included; a day past the month's end is its last day.
    static func nextDue(day: Int, from now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        for offset in 0...2 {
            guard let month = calendar.date(byAdding: .month, value: offset,
                                            to: calendar.date(from: calendar.dateComponents([.year, .month], from: today)) ?? today),
                  let length = calendar.range(of: .day, in: .month, for: month)?.count,
                  let due = calendar.date(byAdding: .day, value: min(day, length) - 1, to: month)
            else { continue }
            if due >= today { return due }
        }
        return today
    }

    static func cycle(of due: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month], from: due)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    /// When a bill's reminder comes: 9 am three days before it is due; five minutes from now when
    /// that has passed. The card's due-day reminder and the one a statement mail sets both use it.
    static func moment(due: Date, now: Date, calendar: Calendar) -> Date {
        let lead = calendar.date(byAdding: .day, value: -leadDays, to: due) ?? due
        let moment = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: lead) ?? lead
        return moment > now ? moment : now.addingTimeInterval(5 * 60)
    }

    /// "HDFC card payment due in 3 days", at 9 am three days before; sooner when that has passed.
    static func draft(_ card: StoredDocument, due: Date, now: Date, calendar: Calendar, locale: Locale) -> ReminderDraft {
        let moment = Self.moment(due: due, now: now, calendar: calendar)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: moment), to: calendar.startOfDay(for: due)).day ?? leadDays
        let when: String
        switch days {
        case ..<1: when = "due today"
        case 1: when = "due tomorrow"
        default: when = "due in \(days) days"
        }
        let name = card.title.lowercased().hasSuffix("card") ? card.title : "\(card.title) card"
        let notes = "Payment due \(DueDateFormat.shortDay(due, calendar: calendar, locale: locale)). Set by Friday from the card's due day."
        // "payment" in the title, so "move the amex payment reminder" finds it.
        return ReminderDraft(title: "\(name) payment \(when)", due: DueDate(date: moment, hasTime: true), notes: notes)
    }
}
