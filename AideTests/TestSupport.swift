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
    private var _queries: [ReminderQuery] = []
    let access: ReminderAccess
    let failure: Error?
    /// Everything "in Reminders". Returned for every query unfiltered, as a store may over-fetch.
    private var _items: [ReminderItem]
    private var _deleted: [String] = []
    private var _rescheduled: [String] = []
    let readFailure: Error?

    init(access: ReminderAccess = .granted, failure: Error? = nil,
         items: [ReminderItem] = [], readFailure: Error? = nil) {
        self.access = access
        self.failure = failure
        self._items = items
        self.readFailure = readFailure
    }

    var items: [ReminderItem] {
        lock.lock(); defer { lock.unlock() }
        return _items
    }

    var queries: [ReminderQuery] {
        lock.lock(); defer { lock.unlock() }
        return _queries
    }

    /// Ids of reminders deleted, in order.
    var deleted: [String] {
        lock.lock(); defer { lock.unlock() }
        return _deleted
    }

    /// Ids of reminders moved, in order.
    var rescheduled: [String] {
        lock.lock(); defer { lock.unlock() }
        return _rescheduled
    }

    /// Whether anything in Reminders was changed, deleted or added.
    var changedAnything: Bool {
        lock.lock(); defer { lock.unlock() }
        return !_deleted.isEmpty || !_rescheduled.isEmpty || !_saved.isEmpty
    }

    func reminders(matching query: ReminderQuery) async throws -> [ReminderItem] {
        lock.lock()
        _queries.append(query)
        let items = _items
        lock.unlock()
        if let readFailure { throw readFailure }
        return items
    }

    func reminder(id: String) async throws -> ReminderItem? {
        lock.lock(); defer { lock.unlock() }
        return _items.first { $0.id == id }
    }

    func delete(id: String) async throws {
        if let failure { throw failure }
        lock.lock(); defer { lock.unlock() }
        guard _items.contains(where: { $0.id == id }) else { throw ReminderStoreError.notFound }
        _items.removeAll { $0.id == id }
        _deleted.append(id)
    }

    func reschedule(id: String, to due: DueDate) async throws {
        if let failure { throw failure }
        lock.lock(); defer { lock.unlock() }
        guard let index = _items.firstIndex(where: { $0.id == id }) else { throw ReminderStoreError.notFound }
        _items[index].due = due
        _rescheduled.append(id)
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

    /// Saved reminders join the store, with ids "new-1", "new-2" and so on.
    func save(_ draft: ReminderDraft) async throws -> ReminderItem {
        if let failure { throw failure }
        lock.lock(); defer { lock.unlock() }
        _saved.append(draft)
        let item = ReminderItem(id: "new-\(_saved.count)", title: draft.title, due: draft.due)
        _items.append(item)
        return item
    }
}
