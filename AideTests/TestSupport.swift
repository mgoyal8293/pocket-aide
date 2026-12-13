import Foundation
@testable import Aide

enum TestClock {
    static let toronto = TimeZone(identifier: "America/Toronto")!

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = toronto
        return calendar
    }

    static let locale = Locale(identifier: "en_US")

    /// Monday 14 December 2026, 09:05 in Toronto.
    static var now: Date {
        date(2026, 12, 14, 9, 5)
    }

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
}

/// Records what the tool asks of Reminders instead of touching EventKit.
final class FakeReminderStore: ReminderStore, @unchecked Sendable {
    private let lock = NSLock()
    private var _saved: [ReminderDraft] = []
    private var _accessRequests = 0
    let access: ReminderAccess
    let failure: Error?

    init(access: ReminderAccess = .granted, failure: Error? = nil) {
        self.access = access
        self.failure = failure
    }

    var saved: [ReminderDraft] {
        lock.lock(); defer { lock.unlock() }
        return _saved
    }

    var accessRequests: Int {
        lock.lock(); defer { lock.unlock() }
        return _accessRequests
    }

    func requestAccess() async -> ReminderAccess {
        lock.lock(); defer { lock.unlock() }
        _accessRequests += 1
        return access
    }

    func save(_ draft: ReminderDraft) async throws {
        if let failure { throw failure }
        lock.lock(); defer { lock.unlock() }
        _saved.append(draft)
    }
}
