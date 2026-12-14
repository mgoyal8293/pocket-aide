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

    /// What the notice says: the count when the digests were read in time.
    static func body(needYou: Int?) -> String {
        guard let needYou else { return "Mail summary - open Friday and ask \"what did I miss?\"" }
        switch needYou {
        case 0: return "Mail summary ready - nothing needs you"
        case 1: return "Mail summary ready - 1 needs you"
        default: return "Mail summary ready - \(needYou) need you"
        }
    }

    // MARK: On the phone

    /// Registers the background refresh. Called once while the app launches.
    static func register(prepare: @escaping @Sendable () async -> Int?) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let work = Task {
                let count = await prepare()
                await schedule(needYou: count, prepared: count != nil)
                refresh.setTaskCompleted(success: count != nil)
            }
            refresh.expirationHandler = { work.cancel() }
        }
    }

    /// Asks iOS for background time 30 minutes before the next notice, and sets the notice
    /// itself: with the count when it is known, otherwise the plain line.
    static func schedule(needYou: Int? = nil, prepared: Bool = false, now: Date = Date(),
                         calendar: Calendar = .autoupdatingCurrent) async {
        let settings = Settings.read()
        let center = UNUserNotificationCenter.current()
        guard settings.on else {
            center.removePendingNotificationRequests(withIdentifiers: [notificationIdentifier])
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
            return
        }
        if prepared {
            UserDefaults.standard.set(dayKey(now, calendar: calendar), forKey: Keys.preparedDay)
        }
        let fire = next(after: now, hour: settings.hour, minute: settings.minute, calendar: calendar)
        let content = UNMutableNotificationContent()
        content.title = "Friday"
        content.body = body(needYou: needYou)
        content.sound = .default
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        center.removePendingNotificationRequests(withIdentifiers: [notificationIdentifier])
        try? await center.add(UNNotificationRequest(identifier: notificationIdentifier, content: content, trigger: trigger))

        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        // The next notice's refresh: the one after this one when this one was just prepared.
        let nextNotice = prepared && calendar.isDate(fire, inSameDayAs: now) ? next(after: fire, hour: settings.hour, minute: settings.minute, calendar: calendar) : fire
        let refreshAt = nextNotice.addingTimeInterval(-30 * 60)
        request.earliestBeginDate = refreshAt > now ? refreshAt : nil
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Asks iOS whether Friday may show notifications.
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }
}
