import XCTest
@testable import Aide

final class ListRemindersToolTests: XCTestCase {
    private func makeTool(_ store: FakeReminderStore, board: ToolReplyBoard = ToolReplyBoard()) -> ListRemindersTool {
        ListRemindersTool(
            store: store,
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            board: board
        )
    }

    private func timed(_ title: String, _ date: Date, done: Bool = false) -> ReminderItem {
        ReminderItem(title: title, due: DueDate(date: date, hasTime: true), isCompleted: done)
    }

    /// What "Reminders" holds in these tests. Now is Monday 14 December 2026, 09:05.
    private var sample: [ReminderItem] {
        [
            timed("Take pills", TestClock.date(2026, 12, 14, 8, 0)),
            timed("Call the dentist", TestClock.date(2026, 12, 14, 14, 0)),
            timed("Pay rent", TestClock.date(2026, 12, 15, 9, 0)),
            ReminderItem(title: "Return library books", due: DueDate(date: TestClock.date(2026, 12, 13), hasTime: false)),
            timed("Renew licence", TestClock.date(2026, 12, 10, 10, 0)),
            timed("Water plants", TestClock.date(2026, 12, 14, 7, 0), done: true),
            ReminderItem(title: "Someday", due: nil),
        ]
    }

    func testTodayListsWhatIsDueTodayIncludingEarlierTodayAndCountsOlderOverdue() async {
        let store = FakeReminderStore(items: sample)
        let board = ToolReplyBoard()
        let reply = await makeTool(store, board: board).perform(
            range: "today", date: nil, days: nil, includeCompleted: false)

        let posted = board.take()
        XCTAssertEqual(posted.count, 1)
        let shown = posted[0]
        let lines = shown.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 4, shown)
        XCTAssertEqual(lines[0], "2 reminders today:")
        XCTAssertTrue(lines[1].hasSuffix(" - Take pills"), shown)
        XCTAssertTrue(lines[2].hasSuffix(" - Call the dentist"), shown)
        XCTAssertTrue(lines[3].hasPrefix("Plus 2 overdue"), shown)
        XCTAssertFalse(shown.contains("Pay rent"), shown)
        XCTAssertFalse(shown.contains("Water plants"), shown)
        XCTAssertFalse(shown.contains("Someday"), shown)

        XCTAssertTrue(reply.hasSuffix(shown), reply)
        XCTAssertEqual(store.queries.first, ReminderQuery(
            start: TestClock.date(2026, 12, 14), end: TestClock.date(2026, 12, 15)))
    }

    func testEmptyReadSaysNoRemindersDueToday() async {
        let board = ToolReplyBoard()
        _ = await makeTool(FakeReminderStore(items: []), board: board).perform(
            range: "today", date: nil, days: nil, includeCompleted: false)
        XCTAssertEqual(board.take(), ["No reminders due today."])
    }

    func testDeniedAccessSaysItCouldNotReadNotNone() async {
        let store = FakeReminderStore(access: .denied, items: sample)
        let board = ToolReplyBoard()
        _ = await makeTool(store, board: board).perform(
            range: "today", date: nil, days: nil, includeCompleted: false)

        let shown = board.take().joined()
        XCTAssertTrue(shown.contains("couldn't read your reminders"), shown)
        XCTAssertTrue(shown.contains("Settings > Privacy & Security > Reminders > Friday"), shown)
        XCTAssertFalse(shown.contains("No reminders"), shown)
        XCTAssertTrue(store.queries.isEmpty, "Nothing is read without access")
    }

    func testFailedReadSaysItCouldNotReadNotNone() async {
        let store = FakeReminderStore(items: sample, readFailure: ReminderStoreError.readFailed)
        let board = ToolReplyBoard()
        _ = await makeTool(store, board: board).perform(
            range: "today", date: nil, days: nil, includeCompleted: false)

        let shown = board.take().joined()
        XCTAssertTrue(shown.contains("couldn't read your reminders"), shown)
        XCTAssertFalse(shown.contains("No reminders"), shown)
    }

    func testTomorrow() async {
        let board = ToolReplyBoard()
        _ = await makeTool(FakeReminderStore(items: sample), board: board).perform(
            range: "tomorrow", date: nil, days: nil, includeCompleted: false)
        let shown = board.take().joined()
        XCTAssertTrue(shown.hasPrefix("1 reminder tomorrow:\n"), shown)
        XCTAssertTrue(shown.contains("Pay rent"), shown)
        XCTAssertFalse(shown.contains("overdue"), shown)
    }

    func testAGivenDate() async {
        let board = ToolReplyBoard()
        _ = await makeTool(FakeReminderStore(items: sample), board: board).perform(
            range: "date", date: "2026-12-18", days: nil, includeCompleted: false)
        XCTAssertEqual(board.take(), ["No reminders due on Friday, December 18, 2026."])
    }

    func testUnreadableDateGoesBackToTheModelAndShowsNothing() async {
        let store = FakeReminderStore(items: sample)
        let board = ToolReplyBoard()
        let reply = await makeTool(store, board: board).perform(
            range: "date", date: "next Friday", days: nil, includeCompleted: false)
        XCTAssertTrue(reply.hasPrefix("Not listed"), reply)
        XCTAssertTrue(board.take().isEmpty)
        XCTAssertTrue(store.queries.isEmpty)
    }

    func testUnknownRangeGoesBackToTheModel() async {
        let board = ToolReplyBoard()
        let reply = await makeTool(FakeReminderStore(items: sample), board: board).perform(
            range: "last year", date: nil, days: nil, includeCompleted: false)
        XCTAssertTrue(reply.hasPrefix("Not listed"), reply)
        XCTAssertTrue(board.take().isEmpty)
    }

    func testOverdue() async {
        let board = ToolReplyBoard()
        _ = await makeTool(FakeReminderStore(items: sample), board: board).perform(
            range: "overdue", date: nil, days: nil, includeCompleted: false)
        let shown = board.take().joined()
        let lines = shown.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "3 overdue reminders (1 from earlier today):", shown)
        XCTAssertTrue(lines[1].contains("Renew licence"), shown)
        XCTAssertTrue(lines[2].contains("Return library books"), shown)
        XCTAssertTrue(lines[3].contains("Take pills"), shown)
    }

    func testUpcomingDefaultsToSevenDays() async {
        let board = ToolReplyBoard()
        _ = await makeTool(FakeReminderStore(items: sample), board: board).perform(
            range: "upcoming", date: nil, days: nil, includeCompleted: false)
        let shown = board.take().joined()
        XCTAssertTrue(shown.hasPrefix("3 reminders in the next 7 days:\n"), shown)
    }

    func testIncludeCompletedAddsDoneOnes() async {
        let board = ToolReplyBoard()
        _ = await makeTool(FakeReminderStore(items: sample), board: board).perform(
            range: "today", date: nil, days: nil, includeCompleted: true)
        let shown = board.take().joined()
        XCTAssertTrue(shown.hasPrefix("3 reminders today:\n"), shown)
        XCTAssertTrue(shown.contains("Water plants (done)"), shown)
    }

    func testAllIncludesUndatedButNotCompleted() async {
        let store = FakeReminderStore(items: sample)
        let board = ToolReplyBoard()
        _ = await makeTool(store, board: board).perform(
            range: "all", date: nil, days: nil, includeCompleted: false)
        let shown = board.take().joined()
        XCTAssertTrue(shown.hasPrefix("6 reminders in all your lists:\n"), shown)
        XCTAssertTrue(shown.hasSuffix("• No date - Someday"), shown)
        XCTAssertEqual(store.queries, [ReminderQuery(start: nil, end: nil, includeUndated: true)])
    }

    func testCreatingStillWorksBesideIt() async throws {
        let store = FakeReminderStore(items: sample)
        let create = CreateReminderTool(
            store: store, calendar: TestClock.calendar, locale: TestClock.locale, now: { TestClock.now })
        let reply = try await create.perform(title: "Buy milk", due: nil, notes: nil)
        XCTAssertTrue(reply.hasPrefix("Created"), reply)
        XCTAssertTrue(store.queries.isEmpty)
    }
}

final class ToolReplyBoardTests: XCTestCase {
    func testAsidesAreKeptApartAndClearedWithTheBoard() {
        let board = ToolReplyBoard()
        board.postAside("Created")
        board.post("list")
        XCTAssertEqual(board.take(), ["list"])
        XCTAssertEqual(board.takeAsides(), ["Created"])
        board.postAside("again")
        board.clear()
        XCTAssertEqual(board.takeAsides(), [])
    }

    func testTakeReturnsEachPostOnceAndEmptiesTheBoard() {
        let board = ToolReplyBoard()
        board.post("a")
        board.post("a")
        board.post("b")
        XCTAssertEqual(board.take(), ["a", "b"])
        XCTAssertEqual(board.take(), [])
    }
}
