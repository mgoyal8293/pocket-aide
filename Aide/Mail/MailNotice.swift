import BackgroundTasks
import Foundation
import UserNotifications

/// The morning notice: a local notification at the time he picks ("Mail summary ready - 4 need
/// you"). iOS may give Friday background time shortly before it, to read new mail into digests and
/// count what needs him; when it does not, the notice still comes, without the count, and the
/// summary is built when Friday is opened. No push: a free Apple ID cannot have it.
enum MailNotice {
    static let taskIdentifier = "io.github.mgoyal8293.pocketaide.mail-refresh"
    static let notificationIdentifier = "mail-summary"

    enum Keys {
        static let on = "mailNoticeOn"
        static let hour = "mailNoticeHour"
        static let minute = "mailNoticeMinute"
        static let preparedDay = "mailNoticePreparedDay"
    }

    struct Settings: Equatable, Sendable {
        var on: Bool
        var hour: Int
        var minute: Int

        static func read(_ defaults: UserDefaults = .standard) -> Settings {
            Settings(on: defaults.bool(forKey: Keys.on),
                     hour: defaults.object(forKey: Keys.hour) as? Int ?? 8,
                     minute: defaults.object(forKey: Keys.minute) as? Int ?? 0)
        }

        func write(_ defaults: UserDefaults = .standard) {
            defaults.set(on, forKey: Keys.on)
            defaults.set(hour, forKey: Keys.hour)
            defaults.set(minute, forKey: Keys.minute)
        }
    }

    /// The next time the notice is due, after `now`.
    static func next(after now: Date, hour: Int, minute: Int, calendar: Calendar) -> Date {
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        parts.hour = hour
        parts.minute = minute
        let today = calendar.date(from: parts) ?? now
        if today > now { return today }
        return calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(24 * 60 * 60)
    }

    /// Whether today's notice time has passed and nothing was prepared for it yet: then the
    /// digests are read when Friday is opened.
    static func dueOnOpen(_ settings: Settings, now: Date, preparedDay: String?, calendar: Calendar) -> Bool {
        guard settings.on else { return false }
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        parts.hour = settings.hour
        parts.minute = settings.minute
        guard let time = calendar.date(from: parts), now >= time else { return false }
        return preparedDay != dayKey(now, calendar: calendar)
    }

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// What the notice says: the count when the digests were read in time, and the bills line
    /// ("2 card bills due this week, 1 paid") when there is one.
    static func body(needYou: Int?, bills: String? = nil) -> String {
        let main: String
        switch needYou {
        case nil: main = "Mail summary - open Friday and ask \"what did I miss?\""
        case 0?: main = "Mail summary ready - nothing needs you"
        case 1?: main = "Mail summary ready - 1 needs you"
        case let count?: main = "Mail summary ready - \(count) need you"
        }
        guard let bills, !bills.isEmpty else { return main }
        return main + ". " + bills.prefix(1).uppercased() + String(bills.dropFirst())
    }

    // MARK: On the phone

    /// Registers the background refresh. Called once while the app launches.
    static func register(prepare: @escaping @Sendable () async -> Int?,
                         bills: @escaping @Sendable () async -> String? = { nil }) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let work = Task {
                let count = await prepare()
                let line = await bills()
                await schedule(needYou: count, bills: line, prepared: count != nil)
                refresh.setTaskCompleted(success: count != nil)
            }
            refresh.expirationHandler = { work.cancel() }
        }
    }

    /// The notice for the day of `date`: one per day, so the next two can wait at once.
    static func identifier(_ date: Date, calendar: Calendar) -> String {
        notificationIdentifier + "-" + dayKey(date, calendar: calendar)
    }

    /// The next two notices: the coming one (with the count when `needYou` is known) and the one
    /// after it, plain. A notice already waiting is kept unless a count replaces it, so the next
    /// day's notice is always set even when iOS gives no background time and Friday is not opened.
    static func plan(needYou: Int?, bills: String? = nil, now: Date, settings: Settings, calendar: Calendar)
        -> [(identifier: String, fire: Date, body: String, replaces: Bool)] {
        let first = next(after: now, hour: settings.hour, minute: settings.minute, calendar: calendar)
        let second = next(after: first, hour: settings.hour, minute: settings.minute, calendar: calendar)
        return [
            (identifier(first, calendar: calendar), first, body(needYou: needYou, bills: bills), needYou != nil),
            (identifier(second, calendar: calendar), second, body(needYou: nil), false),
        ]
    }

    /// Sets the next two notices and asks iOS for background time 30 minutes before the next one
    /// still to be counted.
    static func schedule(needYou: Int? = nil, bills: String? = nil, prepared: Bool = false, now: Date = Date(),
                         calendar: Calendar = .autoupdatingCurrent) async {
        let settings = Settings.read()
        let center = UNUserNotificationCenter.current()
        let waiting = await center.pendingNotificationRequests().map(\.identifier)
            .filter { $0.hasPrefix(notificationIdentifier) }
        guard settings.on else {
            center.removePendingNotificationRequests(withIdentifiers: waiting)
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
            return
        }
        if prepared {
            UserDefaults.standard.set(dayKey(now, calendar: calendar), forKey: Keys.preparedDay)
        }
        let planned = plan(needYou: needYou, bills: bills, now: now, settings: settings, calendar: calendar)
        // Notices for a time he no longer picks go.
        let stale = waiting.filter { id in !planned.contains { $0.identifier == id } }
        center.removePendingNotificationRequests(withIdentifiers: stale)
        for notice in planned where notice.replaces || !waiting.contains(notice.identifier) {
            let content = UNMutableNotificationContent()
            content.title = "Friday"
            content.body = notice.body
            content.sound = .default
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: notice.fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            center.removePendingNotificationRequests(withIdentifiers: [notice.identifier])
            try? await center.add(UNNotificationRequest(identifier: notice.identifier, content: content, trigger: trigger))
        }

        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        // The next notice not yet counted: the one after the coming one once that was counted.
        let fire = planned[0].fire
        let countedToday = prepared && calendar.isDate(fire, inSameDayAs: now)
        let refreshAt = (countedToday ? planned[1].fire : fire).addingTimeInterval(-30 * 60)
        request.earliestBeginDate = refreshAt > now ? refreshAt : nil
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Asks iOS whether Friday may show notifications.
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }
}
