import Foundation

/// The medicine planner's arithmetic, copied from Aegis's planner and kept pure: no store, no
/// clock, no notifications. Everything takes the moment it is worked out for.
///
/// - The daily dose is the four slots added together.
/// - Days elapsed is the number of whole days from the day the quantity was set to today, rounded
///   down and never below zero, so a day counts only once it is over.
/// - What is left is the quantity less days elapsed times the daily dose, never below zero; with
///   no daily dose it is the quantity, unchanged.
/// - Days remaining is what is left divided by the daily dose, kept as a fraction.
/// - The run-out date is the day the quantity was set plus quantity divided by daily dose, in
///   days, so it can fall part way through a day.
/// - The refill notice is `refillLeadDays` before the run-out date, at 9:00 local time.
///
/// Three defects in Aegis's copy are not carried over:
/// 1. Aegis clamped the notice to "a minute from now" and then moved it to 9:00 on that day, which
///    put it back in the past after 9am. Here it is moved to 9:00 first and clamped after, so it
///    is never in the past.
/// 2. Aegis's one-minute margin was undone by that move in every case but the last minute of a
///    day. Here it holds: the notice is never less than `minimumNoticeDelay` away.
/// 3. With no dose Aegis reported days remaining as infinity, which has no JSON form. Here there
///    is no number at all: `daysRemaining` and `runOut` are nil, and no notice is scheduled.
enum MedicineMaths {
    /// How long before the run-out date the refill notice comes, as in Aegis.
    static let refillLeadDays = 10
    /// The hour of the day the notice comes, local time.
    static let noticeHour = 9
    /// The notice is never closer than this to the moment it is scheduled.
    static let minimumNoticeDelay: TimeInterval = 60

    /// Where one medicine stands at a moment.
    struct Outlook: Equatable, Sendable, Codable {
        let dailyDose: Double
        let daysElapsed: Int
        /// Tablets left now.
        let remaining: Double
        /// Days the tablets left will last, as a fraction; nil when no dose is set.
        let daysRemaining: Double?
        /// When the last tablet is taken; nil when no dose is set.
        let runOut: Date?
    }

    static func dailyDose(_ doses: DoseSlots) -> Double {
        doses.morning + doses.afternoon + doses.lunch + doses.dinner
    }

    /// Whole local days from the day the quantity was set to the day of `now`; never negative.
    static func daysElapsed(since setOn: Date, now: Date, calendar: Calendar) -> Int {
        let start = calendar.startOfDay(for: setOn)
        let today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: start, to: today).day ?? 0
        return max(0, days)
    }

    static func outlook(_ medicine: Medicine, now: Date, calendar: Calendar) -> Outlook {
        let daily = dailyDose(medicine.doses)
        let elapsed = daysElapsed(since: medicine.quantitySetOn, now: now, calendar: calendar)
        guard daily > 0 else {
            return Outlook(dailyDose: 0, daysElapsed: elapsed, remaining: max(0, medicine.quantity),
                           daysRemaining: nil, runOut: nil)
        }
        let remaining = max(0, medicine.quantity - Double(elapsed) * daily)
        return Outlook(
            dailyDose: daily,
            daysElapsed: elapsed,
            remaining: remaining,
            daysRemaining: remaining / daily,
            runOut: runOut(medicine, calendar: calendar)
        )
    }

    /// The day the quantity was set plus quantity / daily dose days; nil with no dose.
    static func runOut(_ medicine: Medicine, calendar: Calendar) -> Date? {
        let daily = dailyDose(medicine.doses)
        guard daily > 0 else { return nil }
        let days = max(0, medicine.quantity) / daily
        let whole = days.rounded(.down)
        let start = calendar.startOfDay(for: medicine.quantitySetOn)
        guard let day = calendar.date(byAdding: .day, value: Int(whole), to: start) else { return nil }
        return day.addingTimeInterval((days - whole) * 86_400)
    }

    /// The first moment the refill lead is reached: `refillLeadDays` local days before run-out.
    static func leadStart(runOut: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: -refillLeadDays, to: runOut) ?? runOut
    }

    /// When the refill notice should come, or nil when none is due: no dose, or no stock.
    ///
    /// 9:00 local on the day the refill lead is reached, moved first and then clamped, so it is
    /// never earlier than `minimumNoticeDelay` from `now`.
    static func refillNotice(_ medicine: Medicine, now: Date, calendar: Calendar) -> Date? {
        guard dailyDose(medicine.doses) > 0, medicine.quantity > 0,
              let runOut = runOut(medicine, calendar: calendar)
        else { return nil }
        let leadDay = leadStart(runOut: runOut, calendar: calendar)
        let atHour = calendar.date(bySettingHour: noticeHour, minute: 0, second: 0, of: leadDay)
            ?? calendar.startOfDay(for: leadDay)
        return max(atHour, now.addingTimeInterval(minimumNoticeDelay))
    }

    /// Whether the refill lead has been reached by today: the day of `now` is on or after the day
    /// the notice is for. False with no dose.
    static func isDueForRefill(_ medicine: Medicine, now: Date, calendar: Calendar) -> Bool {
        guard let runOut = runOut(medicine, calendar: calendar) else { return false }
        let leadDay = calendar.startOfDay(for: leadStart(runOut: runOut, calendar: calendar))
        return calendar.startOfDay(for: now) >= leadDay
    }

    // MARK: The three changes, as Aegis's rules settle them

    /// Refill ADDS: what is left today plus the tablets bought, as at today.
    static func refilled(_ medicine: Medicine, adding tablets: Double, now: Date, calendar: Calendar) -> Medicine {
        var changed = medicine
        changed.quantity = outlook(medicine, now: now, calendar: calendar).remaining + tablets
        changed.quantitySetOn = calendar.startOfDay(for: now)
        return changed
    }

    /// Update quantity REPLACES: the total the owner states, as at today.
    static func updated(_ medicine: Medicine, total: Double, now: Date, calendar: Calendar) -> Medicine {
        var changed = medicine
        changed.quantity = total
        changed.quantitySetOn = calendar.startOfDay(for: now)
        return changed
    }

    /// Change dosage leaves the stock alone: what is left today is carried over as at today, so
    /// only the rate it runs down at from today changes. Days already gone are not recounted at
    /// the new dose.
    static func redosed(_ medicine: Medicine, to doses: DoseSlots, now: Date, calendar: Calendar) -> Medicine {
        var changed = medicine
        changed.quantity = outlook(medicine, now: now, calendar: calendar).remaining
        changed.quantitySetOn = calendar.startOfDay(for: now)
        changed.doses = doses
        return changed
    }

    /// Soonest to run out first; medicines with no dose last; then by name.
    static func sortedByRunOut(_ medicines: [Medicine], calendar: Calendar) -> [Medicine] {
        medicines
            .map { ($0, runOut($0, calendar: calendar)) }
            .sorted { lhs, rhs in
                switch (lhs.1, rhs.1) {
                case let (left?, right?) where left != right:
                    return left < right
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                default:
                    return lhs.0.name.localizedCaseInsensitiveCompare(rhs.0.name) == .orderedAscending
                }
            }
            .map { $0.0 }
    }
}
