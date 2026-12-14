import XCTest
@testable import Aide

/// Holding the thread: follow-ups that leave out the subject, the summary each new session is
/// given, trimming it to the window, and starting fresh.
/// Now is Monday 14 December 2026, 09:05 in Toronto.
final class ConversationMemoryTests: XCTestCase {
    private let store = FakeReminderStore(items: [
        ReminderItem(id: "g", title: "Buy groceries", due: DueDate(date: TestClock.date(2026, 12, 14, 13, 0), hasTime: true)),
        ReminderItem(id: "d", title: "Call the dentist", due: DueDate(date: TestClock.date(2026, 12, 14, 16, 0), hasTime: true)),
        ReminderItem(id: "gi", title: "Buy gifts", due: DueDate(date: TestClock.date(2026, 12, 18), hasTime: false)),
        ReminderItem(id: "r", title: "Pay rent", due: DueDate(date: TestClock.date(2026, 12, 15, 13, 0), hasTime: true)),
    ])
    private let state = ReminderConversationState()
    private let board = ToolReplyBoard()

    private var create: CreateReminderTool {
        CreateReminderTool(store: store, calendar: TestClock.calendar, locale: TestClock.locale,
                           now: { TestClock.now }, board: board, state: state)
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

    private var summary: String {
        ConversationSummary.text(state, now: TestClock.now, calendar: TestClock.calendar, locale: TestClock.locale) ?? ""
    }

    /// One message's tools have run; the next message starts.
    private func nextMessage() {
        _ = board.take()
        _ = state.takeOffered()
    }

    private func showToday() async {
        _ = await list.perform(range: "today", date: nil, days: nil, includeCompleted: false)
        nextMessage()
    }

    // MARK: "what about tomorrow?" / "and Friday?" after a list

    func testTheLastListingIsRememberedSoANewRangeCanFollow() async {
        await showToday()
        XCTAssertEqual(state.lastRequest, ListedRequest(range: .today, includeCompleted: false))
        XCTAssertTrue(summary.contains("Topic: reminders."), summary)
        XCTAssertTrue(summary.contains("Last request: listReminders with range today (due today)."), summary)
        XCTAssertTrue(summary.contains("1. "), summary)
        XCTAssertTrue(summary.contains(" - Buy groceries"), summary)
        XCTAssertTrue(summary.contains("2. "), summary)
        XCTAssertTrue(summary.contains(" - Call the dentist"), summary)

        // "what about tomorrow?": the same request with the new range.
        let reply = await list.perform(range: "tomorrow", date: nil, days: nil, includeCompleted: false)
        XCTAssertTrue(reply.contains("1 reminder tomorrow:"), reply)
        XCTAssertEqual(state.lastRequest?.range, .tomorrow)
        XCTAssertEqual(state.lastListed.map(\.id), ["r"])
        XCTAssertTrue(summary.contains("range tomorrow"), summary)
        XCTAssertFalse(summary.contains("Buy groceries"), "The list shown before is replaced: \(summary)")
    }

    func testAndFridayAfterAListAsksForThatDay() async {
        await showToday()
        let reply = await list.perform(range: "date", date: "2026-12-18", days: nil, includeCompleted: false)
        XCTAssertTrue(reply.contains("Buy gifts"), reply)
        XCTAssertEqual(state.lastRequest?.range, .day(TestClock.date(2026, 12, 18)))
        XCTAssertTrue(summary.contains("range date, date 2026-12-18"), summary)
        XCTAssertTrue(summary.contains("Friday, December 18, 2026"), summary)
    }

    func testANewRangeKeepsAskingForCompletedOnesWhenTheLastListingDid() async {
        _ = await list.perform(range: "today", date: nil, days: nil, includeCompleted: true)
        XCTAssertTrue(summary.contains("Last request: listReminders with range today, includeCompleted true (due today)."), summary)
    }

    // MARK: "move it to 5pm" / "delete it" after a create or a single match

    func testMoveItAfterACreateMovesTheNewReminderOnYes() async throws {
        _ = try await create.perform(title: "Call mom", due: "2026-12-15T10:00", notes: nil)
        XCTAssertEqual(state.focus?.id, "new-1")
        XCTAssertTrue(summary.contains("The reminder last talked about (\"it\", \"its\", \"this\" or \"that\"): Call mom"), summary)
        XCTAssertTrue(summary.contains("(10:00 on a 24-hour clock)"), summary)
        nextMessage()

        // "move it to 5pm"
        _ = await move.perform(title: nil, time: nil, newDate: nil, newTime: "17:00")
        XCTAssertEqual(state.pending?.reminder.id, "new-1")
        XCTAssertEqual(state.pending?.kind, .move(to: DueDate(date: TestClock.date(2026, 12, 15, 17, 0), hasTime: true)))
        XCTAssertTrue(store.rescheduled.isEmpty, "Nothing moves before Yes")

        let done = await changes.confirm(try XCTUnwrap(state.pending?.id))
        XCTAssertEqual(store.rescheduled, ["new-1"])
        XCTAssertTrue(done.hasPrefix("Moved \"Call mom\""), done)
        XCTAssertEqual(state.focus?.due, DueDate(date: TestClock.date(2026, 12, 15, 17, 0), hasTime: true),
                       "\"it\" still means the moved reminder, as it is now")
    }

    func testDeleteItAfterACreateDeletesTheNewReminderOnYes() async throws {
        _ = try await create.perform(title: "Call mom", due: "2026-12-15T10:00", notes: nil)
        nextMessage()

        // "delete it" - the model may pass "it" or nothing as the title.
        _ = await delete.perform(title: "it", time: nil)
        XCTAssertEqual(state.pending?.reminder.id, "new-1")
        XCTAssertEqual(state.pending?.kind, .delete)
        XCTAssertTrue(store.deleted.isEmpty, "Nothing is deleted before Yes")

        _ = await changes.confirm(try XCTUnwrap(state.pending?.id))
        XCTAssertEqual(store.deleted, ["new-1"])
        XCTAssertNil(state.focus, "A deleted reminder is no longer \"it\"")
    }

    func testMoveItAfterASingleMatchMeansThatReminder() async throws {
        await showToday()
        _ = await delete.perform(title: "dentist", time: nil)
        _ = changes.cancel(try XCTUnwrap(state.pending?.id))
        nextMessage()

        // "actually, move it to 5pm instead"
        _ = await move.perform(title: nil, time: nil, newDate: nil, newTime: "17:00")
        XCTAssertEqual(state.pending?.reminder.id, "d")
        XCTAssertEqual(state.pending?.kind, .move(to: DueDate(date: TestClock.date(2026, 12, 14, 17, 0), hasTime: true)))
    }

    func testAListOfOneMakesThatReminderIt() async {
        _ = await list.perform(range: "tomorrow", date: nil, days: nil, includeCompleted: false)
        nextMessage()
        _ = await delete.perform(title: nil, time: nil)
        XCTAssertEqual(state.pending?.reminder.id, "r")
    }

    func testDeleteItWithNothingTalkedAboutChangesNothing() async {
        await showToday() // two shown, so "it" is not clear
        _ = await delete.perform(title: "it", time: nil)
        XCTAssertTrue(board.take().joined().hasPrefix("I couldn't find a reminder"))
        XCTAssertNil(state.pending)
        XCTAssertFalse(store.changedAnything)
    }

    // MARK: "the second one" / "the 1pm one" after a list

    func testTheSecondOneMeansTheSecondLineShown() async throws {
        await showToday()
        _ = await delete.perform(title: "the second one", time: nil)
        XCTAssertEqual(state.pending?.reminder.id, "d")
        XCTAssertTrue(board.take().joined().hasPrefix("Delete this reminder?\n• Call the dentist"))
        XCTAssertFalse(store.changedAnything)
        _ = await changes.confirm(try XCTUnwrap(state.pending?.id))
        XCTAssertEqual(store.deleted, ["d"])
        nextMessage()

        // Positions do not shift once one is deleted: "the second one" is gone, the first is still first.
        _ = await delete.perform(title: nil, time: nil, position: 2)
        XCTAssertTrue(board.take().joined().contains("\"Call the dentist\" was already deleted"))
        XCTAssertNil(state.pending)
        nextMessage()
        _ = await move.perform(title: nil, time: nil, newDate: "2026-12-16", newTime: nil, position: 1)
        XCTAssertEqual(state.pending?.reminder.id, "g")
        XCTAssertTrue(summary.contains("2. (deleted since) Call the dentist"), summary)
    }

    func testPositionArgumentAndLastOne() async {
        await showToday()
        _ = await move.perform(title: nil, time: nil, newDate: nil, newTime: "18:00", position: 2)
        XCTAssertEqual(state.pending?.reminder.id, "d")
        nextMessage()
        _ = await delete.perform(title: "the last one", time: nil)
        XCTAssertEqual(state.pending?.reminder.id, "d")
    }

    func testTheOnePmOneAfterAListIsTheOneShown() async {
        // Pay rent is also at 1pm, tomorrow; the list shown was today's.
        await showToday()
        _ = await delete.perform(title: nil, time: "13:00")
        XCTAssertEqual(state.pending?.reminder.id, "g")
    }

    func testAPositionBeyondTheListChangesNothing() async {
        await showToday()
        _ = await delete.perform(title: "the fifth one", time: nil)
        XCTAssertTrue(board.take().joined().hasPrefix("The list I last showed has 2 reminders, so there is no number 5."))
        XCTAssertNil(state.pending)

        let fresh = ReminderConversationState()
        let tool = DeleteReminderTool(store: store, state: fresh, calendar: TestClock.calendar,
                                      locale: TestClock.locale, now: { TestClock.now }, board: board)
        _ = await tool.perform(title: "the second one", time: nil)
        XCTAssertTrue(board.take().joined().hasPrefix("I haven't shown a list to count from yet."))
        XCTAssertFalse(store.changedAnything)
    }

    func testAPositionThatDisagreesWithTheTitleIsIgnored() async {
        // The model filled in a position, but the owner named the groceries one.
        await showToday()
        _ = await delete.perform(title: "groceries", time: nil, position: 2)
        XCTAssertEqual(state.pending?.reminder.id, "g")
    }

    func testATitleThatHappensToCountIsStillATitle() {
        XCTAssertEqual(ReminderMatcher.ordinal("second", count: 3), 2)
        XCTAssertEqual(ReminderMatcher.ordinal("2nd", count: 3), 2)
        XCTAssertEqual(ReminderMatcher.ordinal("last", count: 3), 3)
        XCTAssertNil(ReminderMatcher.ordinal("groceries", count: 3))
        // "first aid kit" has more than one word, so it is matched as a title.
        XCTAssertEqual(ReminderMatcher.words("the first aid kit"), ["first", "aid", "kit"])
    }

    // MARK: Fitting the window

    func testTurnsAreTrimmedOldestFirstAndTheListIsAlwaysKept() {
        let many = (1...30).map { index in
            ReminderItem(id: "i\(index)", title: "A fairly long reminder title, number \(index), with extra words on the end",
                         due: DueDate(date: TestClock.date(2026, 12, 20, 9, 0), hasTime: true))
        }
        state.setLastListed(many, request: ListedRequest(range: .all, includeCompleted: false))
        let long = String(repeating: "word ", count: 60)
        for index in 1...8 {
            state.recordTurn(owner: "message \(index) \(long)", reply: "reply \(index) \(long)")
        }
        XCTAssertEqual(state.turns.count, ReminderConversationState.maximumTurns)
        XCTAssertEqual(state.turns.first?.owner.hasPrefix("message 3 "), true, "Beyond six, the oldest go first")

        let text = summary
        XCTAssertLessThanOrEqual(text.count, ConversationSummary.characterBudget, text)
        for position in 1...ConversationSummary.maximumListedLines {
            XCTAssertTrue(text.contains("\n\(position). "), "Position \(position) is always kept: \(text)")
        }
        XCTAssertTrue(text.contains("...and 20 more, up to position 30."), text)
        XCTAssertTrue(text.contains("Owner: message 8 "), "The newest turn is kept: \(text)")
        XCTAssertFalse(text.contains("Owner: message 3 "), "The oldest turn goes first: \(text)")
        XCTAssertFalse(text.contains(long), "Each turn is cut short")

        // Positions past those written out still resolve in code.
        XCTAssertEqual(state.item(atPosition: 25), .item(many[24]))
    }

    func testShortTurnsAllFitAndRepliesBecomeOneLine() {
        state.recordTurn(owner: "show today", reply: "2 reminders today:\n• 1:00 PM - Buy groceries")
        state.recordTurn(owner: "thanks", reply: "You're welcome.")
        let text = summary
        XCTAssertTrue(text.contains("Owner: show today\nFriday: 2 reminders today: / • 1:00 PM - Buy groceries"), text)
        XCTAssertTrue(text.contains("Owner: thanks\nFriday: You're welcome."), text)
    }

    func testNothingSaidMeansNoSummary() {
        XCTAssertNil(ConversationSummary.text(state, now: TestClock.now, calendar: TestClock.calendar, locale: TestClock.locale))
        let instructions = SessionInstructions.text(now: TestClock.now, timeZone: TestClock.toronto, locale: TestClock.locale)
        XCTAssertFalse(instructions.contains("What has been said so far, kept by the app:"))
    }

    func testEachSessionsInstructionsCarryTheSummaryAndTheFollowUpRule() async {
        await showToday()
        let instructions = SessionInstructions.text(
            now: TestClock.now, timeZone: TestClock.toronto, locale: TestClock.locale, summary: summary)
        XCTAssertTrue(instructions.hasSuffix(summary), instructions)
        XCTAssertTrue(instructions.contains("\"What about tomorrow?\" or \"and Friday?\" right after a list"), instructions)
        XCTAssertTrue(instructions.contains("\"Delete it\" or \"move it to 5pm\" means the reminder"), instructions)
        XCTAssertTrue(instructions.contains("\"The second one\" means position 2"), instructions)
    }

    // MARK: Starting fresh

    func testAGapOfThreeHoursStartsFresh() async {
        await showToday()
        state.recordTurn(owner: "show today", reply: "Here they are.")
        _ = await delete.perform(title: "groceries", time: nil)
        let start = TestClock.now
        XCTAssertFalse(state.noteMessage(at: start))

        XCTAssertFalse(state.noteMessage(at: start.addingTimeInterval(3 * 3600 - 60)), "Just under three hours keeps the thread")
        XCTAssertEqual(state.lastListed.count, 2)
        XCTAssertNotNil(state.pending)

        XCTAssertTrue(state.noteMessage(at: start.addingTimeInterval(6 * 3600)), "Three hours since the last message starts fresh")
        XCTAssertTrue(state.lastListed.isEmpty)
        XCTAssertNil(state.lastRequest)
        XCTAssertNil(state.focus)
        XCTAssertNil(state.topic)
        XCTAssertTrue(state.turns.isEmpty)
        XCTAssertNil(state.pending, "A change still waiting can no longer be confirmed")
        XCTAssertNil(ConversationSummary.text(state, now: TestClock.now, calendar: TestClock.calendar, locale: TestClock.locale))
    }

    func testATapCountsAsActivityButNeverStartsFresh() {
        let start = TestClock.now
        state.noteMessage(at: start)
        state.noteTap(at: start.addingTimeInterval(2 * 3600))
        XCTAssertFalse(state.noteMessage(at: start.addingTimeInterval(4 * 3600)), "Two hours since the tap")
    }

    func testNewTopicAndStartOverAreRecognised() {
        XCTAssertEqual(FreshStart.request(in: "start over"), "")
        XCTAssertEqual(FreshStart.request(in: "New topic."), "")
        XCTAssertEqual(FreshStart.request(in: "  Let\u{2019}s start over!  "), "")
        XCTAssertEqual(FreshStart.request(in: "Start over, what's due today?"), "what's due today?")
        XCTAssertEqual(FreshStart.request(in: "new topic: remind me to call mom at 6pm"), "remind me to call mom at 6pm")
        XCTAssertNil(FreshStart.request(in: "start overdue list"))
        XCTAssertNil(FreshStart.request(in: "what's on today"))
        XCTAssertNil(FreshStart.request(in: "can we start over later"))
    }

    @MainActor
    func testSayingStartOverClearsTheThreadWithoutAskingTheModel() async {
        await showToday()
        state.recordTurn(owner: "show today", reply: "Here they are.")
        let clock = Clock(TestClock.now)
        let session = AideSession(dependencies: dependencies(clock))

        let reply = await session.reply(to: "Start over")
        XCTAssertEqual(reply, AideReply(text: FreshStart.reply, confirmation: nil, startedFresh: true))
        XCTAssertTrue(state.lastListed.isEmpty)
        XCTAssertTrue(state.turns.isEmpty)
        XCTAssertNil(state.topic)
    }

    @MainActor
    func testTheNewConversationButtonClearsTheThread() async {
        await showToday()
        _ = await delete.perform(title: "groceries", time: nil)
        let session = AideSession(dependencies: dependencies(Clock(TestClock.now)))
        session.startOver()
        XCTAssertTrue(state.lastListed.isEmpty)
        XCTAssertNil(state.pending)
        XCTAssertNil(state.focus)
    }

    // MARK: Create's access text

    func testCreateWhenDeniedNamesFridayAndItsSettingsPath() async throws {
        let denied = FakeReminderStore(access: .denied)
        let tool = CreateReminderTool(store: denied, calendar: TestClock.calendar, locale: TestClock.locale,
                                      now: { TestClock.now })
        let reply = try await tool.perform(title: "Call mom", due: nil, notes: nil)
        XCTAssertTrue(reply.hasPrefix("Not created: Friday is not allowed to use Reminders."), reply)
        XCTAssertTrue(reply.contains("Settings > Privacy & Security > Reminders > Friday"), reply)
        XCTAssertFalse(reply.contains("Aide"), reply)
        XCTAssertEqual(CreateReminderTool.ownerText(reply), reply, "The owner sees how to allow it")
        XCTAssertTrue(denied.saved.isEmpty)
    }

    func testCreateWhenRestrictedNamesTheSettingsPath() async throws {
        let restricted = FakeReminderStore(access: .restricted)
        let tool = CreateReminderTool(store: restricted, calendar: TestClock.calendar, locale: TestClock.locale,
                                      now: { TestClock.now })
        let reply = try await tool.perform(title: "Call mom", due: nil, notes: nil)
        XCTAssertTrue(reply.hasPrefix("Not created: access to Reminders is restricted"), reply)
        XCTAssertTrue(reply.contains("Settings > Privacy & Security > Reminders > Friday"), reply)
        XCTAssertFalse(reply.contains("Aide"), reply)
    }

    // MARK: Support

    private final class Clock: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private func dependencies(_ clock: Clock) -> ToolRegistry.Dependencies {
        ToolRegistry.Dependencies(
            reminderStore: store,
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { clock.now },
            replyBoard: board,
            reminderState: state
        )
    }
}
