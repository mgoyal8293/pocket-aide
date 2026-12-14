import XCTest
@testable import Aide

/// Delete and move: finding the reminder, asking first, and changing it only on Yes.
/// Now is Monday 14 December 2026, 09:05 in Toronto.
final class ReminderChangeTests: XCTestCase {
    // A fresh instance per test, so each test starts from the same Reminders and no state.
    private let store = ReminderChangeTests.makeStore()
    private let state = ReminderConversationState()
    private let board = ToolReplyBoard()

    private static func makeStore() -> FakeReminderStore {
        FakeReminderStore(items: [
            ReminderItem(id: "g", title: "Buy groceries", due: DueDate(date: TestClock.date(2026, 12, 14, 13, 0), hasTime: true)),
            ReminderItem(id: "d", title: "Call the dentist", due: DueDate(date: TestClock.date(2026, 12, 14, 16, 0), hasTime: true)),
            ReminderItem(id: "gi", title: "Buy gifts", due: DueDate(date: TestClock.date(2026, 12, 18), hasTime: false)),
            ReminderItem(id: "r", title: "Pay rent", due: DueDate(date: TestClock.date(2026, 12, 15, 13, 0), hasTime: true)),
            ReminderItem(id: "p", title: "Renew passport", due: DueDate(date: TestClock.date(2027, 1, 30, 13, 0), hasTime: true)),
        ])
    }

    private var list: ListRemindersTool {
        ListRemindersTool(store: store, calendar: TestClock.calendar, locale: TestClock.locale,
                          now: { TestClock.now }, board: board, state: state)
    }

    private var delete: DeleteReminderTool {
        DeleteReminderTool(store: store, state: state, calendar: TestClock.calendar, locale: TestClock.locale,
                           now: { TestClock.now }, board: board)
    }

    private var move: MoveReminderTool {
        MoveReminderTool(store: store, state: state, calendar: TestClock.calendar, locale: TestClock.locale,
                         now: { TestClock.now }, board: board)
    }

    private var changes: ReminderChanges {
        ReminderChanges(store: store, state: state, calendar: TestClock.calendar, locale: TestClock.locale,
                        now: { TestClock.now })
    }

    private func showToday() async {
        _ = await list.perform(range: "today", date: nil, days: nil, includeCompleted: false)
        _ = board.take()
    }

    // MARK: Finding the reminder

    func testDeleteByTitleWordsAsksFirstAndChangesNothing() async {
        // "show me today reminders, delete buy groceries one"
        await showToday()
        let reply = await delete.perform(title: "buy groceries one", time: nil)

        let shown = board.take().joined()
        XCTAssertTrue(shown.hasPrefix("Delete this reminder?\n• Buy groceries\nDue: Monday, December 14, 2026"), shown)
        XCTAssertTrue(reply.contains("Nothing has been deleted"), reply)
        XCTAssertEqual(state.pending?.reminder.id, "g")
        XCTAssertEqual(state.pending?.kind, .delete)
        XCTAssertFalse(store.changedAnything, "Nothing is deleted before Yes")
    }

    func testByTimeSearchesTheLastListFirst() async {
        // Pay rent is also due at 1pm, but tomorrow; the list shown was today's.
        await showToday()
        _ = await delete.perform(title: nil, time: "13:00")
        XCTAssertEqual(state.pending?.reminder.id, "g")
    }

    func testWithoutAListUpcomingRemindersAreSearchedAndTwoMatchesAskWhichOne() async {
        _ = await delete.perform(title: nil, time: "1pm")

        let shown = board.take().joined()
        XCTAssertTrue(shown.hasPrefix("Which one do you mean: "), shown)
        XCTAssertTrue(shown.contains("\"Buy groceries\" (1:00"), shown)
        XCTAssertTrue(shown.contains("today)"), shown)
        XCTAssertTrue(shown.contains("\"Pay rent\" (1:00"), shown)
        XCTAssertTrue(shown.contains("tomorrow)"), shown)
        XCTAssertFalse(shown.contains("Renew passport"), shown)
        XCTAssertNil(state.pending)
        XCTAssertFalse(store.changedAnything)
    }

    func testAmbiguousTitleNamesTheMatches() async {
        _ = await delete.perform(title: "buy", time: nil)
        let shown = board.take().joined()
        XCTAssertTrue(shown.contains("\"Buy groceries\""), shown)
        XCTAssertTrue(shown.contains("\"Buy gifts\" (Fri, Dec 18)"), shown)
        XCTAssertTrue(shown.hasSuffix("?"), shown)
        XCTAssertNil(state.pending)
    }

    func testNoMatchSaysSoAndChangesNothing() async {
        _ = await delete.perform(title: "walk the dog", time: nil)
        let shown = board.take().joined()
        XCTAssertTrue(shown.hasPrefix("I couldn't find a reminder \"walk the dog\""), shown)
        XCTAssertNil(state.pending)
        XCTAssertFalse(store.changedAnything)
    }

    func testUpcomingSearchReachesThirtyDaysOnly() async {
        _ = await delete.perform(title: "passport", time: nil)
        XCTAssertTrue(board.take().joined().hasPrefix("I couldn't find"))
        XCTAssertNil(state.pending)
    }

    func testDeniedAccessWhileSearchingSaysItCouldNotRead() async {
        let denied = FakeReminderStore(access: .denied, items: store.items)
        let tool = DeleteReminderTool(store: denied, state: state, calendar: TestClock.calendar,
                                      locale: TestClock.locale, now: { TestClock.now }, board: board)
        _ = await tool.perform(title: "groceries", time: nil)
        let shown = board.take().joined()
        XCTAssertTrue(shown.contains("couldn't change your reminders"), shown)
        XCTAssertFalse(shown.contains("couldn't find"), shown)
        XCTAssertNil(state.pending)
    }

    func testTimeMatchingNeedsATime() {
        let matcher = ReminderMatcher(calendar: TestClock.calendar)
        let items = store.items
        XCTAssertEqual(matcher.matches(title: nil, time: "16:00", among: items).map(\.id), ["d"])
        XCTAssertEqual(matcher.matches(title: "groceries", time: "13:00", among: items).map(\.id), ["g"])
        XCTAssertEqual(matcher.matches(title: "groceries", time: "16:00", among: items).map(\.id), [])
        XCTAssertEqual(matcher.matches(title: "the one", time: nil, among: items).map(\.id), [])
        XCTAssertEqual(matcher.matches(title: nil, time: "soon", among: items).map(\.id), [])
    }

    private func clock(_ text: String) -> [Int]? {
        ReminderMatcher.parseTime(text).map { [$0.hour, $0.minute] }
    }

    func testTimesAreReadInEitherClock() {
        XCTAssertEqual(clock("13:00"), [13, 0])
        XCTAssertEqual(clock("1pm"), [13, 0])
        XCTAssertEqual(clock("1 PM"), [13, 0])
        XCTAssertEqual(clock("1:30 p.m."), [13, 30])
        XCTAssertEqual(clock("12am"), [0, 0])
        XCTAssertEqual(clock("12pm"), [12, 0])
        XCTAssertEqual(clock("09:05:00"), [9, 5])
        XCTAssertNil(ReminderMatcher.parseTime("25:00"))
        XCTAssertNil(ReminderMatcher.parseTime("13"))
        XCTAssertNil(ReminderMatcher.parseTime("13pm"))
        XCTAssertNil(ReminderMatcher.parseTime(""))
    }

    // MARK: Yes and Cancel

    func testYesDeletesAndTheReplyComesFromTheRecord() async throws {
        await showToday()
        _ = await delete.perform(title: "groceries", time: nil)
        let id = try XCTUnwrap(state.pending?.id)

        let reply = await changes.confirm(id)
        XCTAssertEqual(store.deleted, ["g"])
        XCTAssertTrue(reply.hasPrefix("Deleted \"Buy groceries\" (it was due Monday, December 14, 2026"), reply)
        XCTAssertFalse(state.lastListed.contains { $0.id == "g" })
        XCTAssertNil(state.pending)
    }

    func testCancelChangesNothingAndYesAfterwardsDoesNothing() async throws {
        await showToday()
        _ = await delete.perform(title: "groceries", time: nil)
        let id = try XCTUnwrap(state.pending?.id)

        XCTAssertEqual(changes.cancel(id), "Cancelled. Nothing was changed - \"Buy groceries\" is kept as it was.")
        XCTAssertFalse(store.changedAnything)
        XCTAssertNil(state.pending)

        let late = await changes.confirm(id)
        XCTAssertEqual(late, ReminderChanges.notWaiting)
        XCTAssertFalse(store.changedAnything)
    }

    func testAnOlderRequestCannotBeConfirmedOnceReplaced() async throws {
        await showToday()
        _ = await delete.perform(title: "groceries", time: nil)
        let first = try XCTUnwrap(state.pending?.id)
        _ = state.takeOffered() // the next message
        _ = await delete.perform(title: "dentist", time: nil)

        let reply = await changes.confirm(first)
        XCTAssertEqual(reply, ReminderChanges.notWaiting)
        XCTAssertFalse(store.changedAnything)
        XCTAssertEqual(state.pending?.reminder.id, "d")
    }

    func testOnlyOneChangeIsOfferedPerReply() async throws {
        // "delete the groceries one and the dentist one": one Yes can answer only one of them.
        await showToday()
        _ = await delete.perform(title: "groceries", time: nil)
        _ = await delete.perform(title: "dentist", time: nil)

        let shown = board.take()
        XCTAssertEqual(shown.count, 2)
        XCTAssertTrue(shown[0].hasPrefix("Delete this reminder?\n• Buy groceries"), shown[0])
        XCTAssertTrue(shown[1].hasPrefix("One change at a time"), shown[1])
        XCTAssertTrue(shown[1].contains("\"Call the dentist\""), shown[1])
        XCTAssertEqual(state.pending?.reminder.id, "g")
        XCTAssertFalse(store.changedAnything)
    }

    func testDeniedAccessOnYesChangesNothing() async throws {
        let denied = FakeReminderStore(access: .denied, items: store.items)
        state.setLastListed(store.items)
        state.offer(PendingReminderChange(reminder: store.items[0], kind: .delete))
        let id = try XCTUnwrap(state.pending?.id)
        let reply = await ReminderChanges(store: denied, state: state, calendar: TestClock.calendar,
                                          locale: TestClock.locale, now: { TestClock.now }).confirm(id)
        XCTAssertTrue(reply.contains("Nothing was changed"), reply)
        XCTAssertFalse(denied.changedAnything)
    }

    func testReminderGoneBeforeYesChangesNothing() async throws {
        state.offer(PendingReminderChange(reminder: ReminderItem(id: "gone", title: "Ghost", due: nil), kind: .delete))
        let pendingID = try XCTUnwrap(state.pending?.id)
        let reply = await changes.confirm(pendingID)
        XCTAssertTrue(reply.contains("no longer in Reminders"), reply)
        XCTAssertFalse(store.changedAnything)
    }

    // MARK: Moving

    func testMoveTheOnePmOneToTomorrowAtTheSameTime() async throws {
        // "show me today reminders, move 1pm one to tomorrow at same time"
        await showToday()
        let reply = await move.perform(title: nil, time: "13:00", newDate: "2026-12-15", newTime: nil)

        let shown = board.take().joined()
        XCTAssertTrue(shown.hasPrefix("Move this reminder?\n• Buy groceries\nNow due: Monday, December 14, 2026"), shown)
        XCTAssertTrue(shown.contains("New due: Tuesday, December 15, 2026"), shown)
        XCTAssertTrue(reply.contains("Nothing has been moved"), reply)
        XCTAssertEqual(state.pending?.kind, .move(to: DueDate(date: TestClock.date(2026, 12, 15, 13, 0), hasTime: true)))
        XCTAssertFalse(store.changedAnything, "Nothing is moved before Yes")

        let pendingID = try XCTUnwrap(state.pending?.id)
        let done = await changes.confirm(pendingID)
        XCTAssertEqual(store.rescheduled, ["g"])
        XCTAssertEqual(store.items.first { $0.id == "g" }?.due,
                       DueDate(date: TestClock.date(2026, 12, 15, 13, 0), hasTime: true))
        XCTAssertTrue(done.hasPrefix("Moved \"Buy groceries\". It is now due Tuesday, December 15, 2026"), done)
        XCTAssertTrue(done.contains("1:00"), done)
    }

    func testCancelledMoveChangesNothing() async throws {
        await showToday()
        _ = await move.perform(title: "dentist", time: nil, newDate: "2026-12-16", newTime: nil)
        let pendingID = try XCTUnwrap(state.pending?.id)
        _ = changes.cancel(pendingID)
        XCTAssertFalse(store.changedAnything)
        XCTAssertEqual(store.items.first { $0.id == "d" }?.due?.date, TestClock.date(2026, 12, 14, 16, 0))
    }

    func testMoveToAPastTimeAsksAgain() async {
        await showToday()
        _ = await move.perform(title: "groceries", time: nil, newDate: "2026-12-14", newTime: "08:00")
        let shown = board.take().joined()
        XCTAssertTrue(shown.contains("is already in the past"), shown)
        XCTAssertTrue(shown.hasSuffix("When should it move to?"), shown)
        XCTAssertNil(state.pending)
        XCTAssertFalse(store.changedAnything)
    }

    func testMoveWithAnUnreadableDateGoesBackToTheModel() async {
        await showToday()
        let reply = await move.perform(title: "groceries", time: nil, newDate: "next Friday", newTime: nil)
        XCTAssertTrue(reply.hasPrefix("Not moved"), reply)
        XCTAssertTrue(board.take().isEmpty)
        XCTAssertNil(state.pending)
    }

    func testMoveTargetMapping() {
        let target = MoveTarget(calendar: TestClock.calendar)
        let onePM = DueDate(date: TestClock.date(2026, 12, 14, 13, 0), hasTime: true)
        let allDay = DueDate(date: TestClock.date(2026, 12, 14), hasTime: false)
        let now = TestClock.now

        // Same time, new date.
        XCTAssertEqual(target.resolve(original: onePM, newDate: "2026-12-15", newTime: nil, now: now),
                       .valid(DueDate(date: TestClock.date(2026, 12, 15, 13, 0), hasTime: true)))
        // Same date, new time.
        XCTAssertEqual(target.resolve(original: onePM, newDate: nil, newTime: "17:30", now: now),
                       .valid(DueDate(date: TestClock.date(2026, 12, 14, 17, 30), hasTime: true)))
        // Both given, including as one timestamp.
        XCTAssertEqual(target.resolve(original: onePM, newDate: "2026-12-18", newTime: "09:00", now: now),
                       .valid(DueDate(date: TestClock.date(2026, 12, 18, 9, 0), hasTime: true)))
        XCTAssertEqual(target.resolve(original: onePM, newDate: "2026-12-18T09:00", newTime: nil, now: now),
                       .valid(DueDate(date: TestClock.date(2026, 12, 18, 9, 0), hasTime: true)))
        // A date-only reminder stays date-only.
        XCTAssertEqual(target.resolve(original: allDay, newDate: "2026-12-15", newTime: nil, now: now),
                       .valid(DueDate(date: TestClock.date(2026, 12, 15), hasTime: false)))
        // Tomorrow at the same time across midnight stays at the same wall-clock time.
        let lateNight = DueDate(date: TestClock.date(2026, 12, 14, 23, 30), hasTime: true)
        XCTAssertEqual(target.resolve(original: lateNight, newDate: "2026-12-15", newTime: nil, now: now),
                       .valid(DueDate(date: TestClock.date(2026, 12, 15, 23, 30), hasTime: true)))
        // Past, and unreadable.
        XCTAssertEqual(target.resolve(original: onePM, newDate: nil, newTime: "08:00", now: now),
                       .inPast(DueDate(date: TestClock.date(2026, 12, 14, 8, 0), hasTime: true)))
        if case .unreadable = target.resolve(original: onePM, newDate: nil, newTime: nil, now: now) {} else {
            XCTFail("No new date or time must be sent back")
        }
        if case .unreadable = target.resolve(original: nil, newDate: nil, newTime: "09:00", now: now) {} else {
            XCTFail("An undated reminder needs a new date")
        }
    }

    func testMoveAcrossTheDaylightSavingChangeKeepsTheWallClockTime() {
        // Clocks go back on 1 November 2026; 13:00 the day before stays 13:00 the day after.
        let target = MoveTarget(calendar: TestClock.calendar)
        let before = DueDate(date: TestClock.date(2026, 10, 31, 13, 0), hasTime: true)
        XCTAssertEqual(
            target.resolve(original: before, newDate: "2026-11-01", newTime: nil, now: TestClock.date(2026, 10, 30)),
            .valid(DueDate(date: TestClock.date(2026, 11, 1, 13, 0), hasTime: true)))
    }
}
