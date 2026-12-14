import XCTest
@testable import Aide

/// Reminders that take a moment to answer, so a request is still running.
final class SlowReminderStore: ReminderStore, @unchecked Sendable {
    let base: FakeReminderStore
    init(_ base: FakeReminderStore) { self.base = base }
    func requestAccess() async -> ReminderAccess { await base.requestAccess() }
    func save(_ draft: ReminderDraft) async throws -> ReminderItem { try await base.save(draft) }
    func reminders(matching query: ReminderQuery) async throws -> [ReminderItem] {
        try? await Task.sleep(for: .milliseconds(300))
        return try await base.reminders(matching: query)
    }
    func reminder(id: String) async throws -> ReminderItem? { try await base.reminder(id: id) }
    func delete(id: String) async throws { try await base.delete(id: id) }
    func reschedule(id: String, to due: DueDate) async throws { try await base.reschedule(id: id, to: due) }
}

/// The owner's second phone test: "Add a reminder to send salary slip on 30th each month" was made
/// for 12:00 AM; "Change its time to 9 AM" then searched for a reminder at 12:00 (noon) and found
/// none; and new messages were answered "Cancelled..." although he cancelled nothing.
/// Now is Monday 14 December 2026, 09:05 in Toronto.
@MainActor
final class SecondPhoneTestTests: XCTestCase {
    static let salaryRequest = "Add a reminder to send salary slip on 30th each month"
    private var suite = ""

    override func setUp() async throws {
        suite = "SecondPhoneTestTests-\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    private func createTool(_ store: FakeReminderStore, state: ReminderConversationState) -> CreateReminderTool {
        CreateReminderTool(store: store, calendar: TestClock.calendar, locale: TestClock.locale,
                           now: { TestClock.now }, board: ToolReplyBoard(), state: state)
    }

    // MARK: A date and no time is 9:00 AM

    func testTheMidnightTheModelWroteForADateWithNoTimeBecomesNineAM() async throws {
        let store = FakeReminderStore()
        let state = ReminderConversationState()
        state.setOwnerMessage(Self.salaryRequest)
        // What the model passed on the phone.
        let reply = try await createTool(store, state: state).perform(title: "send salary slip", due: "2026-12-30T00:00", notes: nil)
        XCTAssertEqual(store.saved.first?.due, DueDate(date: TestClock.date(2026, 12, 30, 9, 0), hasTime: true))
        XCTAssertTrue(reply.contains("9:00"), reply)
        XCTAssertFalse(reply.contains("12:00"), reply)
    }

    func testADateOnlyDueIsNineAM() async throws {
        let store = FakeReminderStore()
        let state = ReminderConversationState()
        state.setOwnerMessage("remind me to pay rent on Friday")
        _ = try await createTool(store, state: state).perform(title: "pay rent", due: "2026-12-18", notes: nil)
        XCTAssertEqual(store.saved.first?.due, DueDate(date: TestClock.date(2026, 12, 18, 9, 0), hasTime: true))
    }

    func testMidnightAskedForStaysMidnight() async throws {
        let store = FakeReminderStore()
        let state = ReminderConversationState()
        state.setOwnerMessage("remind me at midnight on the 30th to send salary slip")
        _ = try await createTool(store, state: state).perform(title: "send salary slip", due: "2026-12-30T00:00", notes: nil)
        XCTAssertEqual(store.saved.first?.due, DueDate(date: TestClock.date(2026, 12, 30, 0, 0), hasTime: true))
    }

    func testTodayAfterNineStaysADateWithNoTime() async throws {
        // It is 09:05, so 9:00 today has passed: the reminder is made for today, with no time.
        let store = FakeReminderStore()
        let state = ReminderConversationState()
        state.setOwnerMessage("remind me to water the plants today")
        let reply = try await createTool(store, state: state).perform(title: "water the plants", due: "2026-12-14", notes: nil)
        XCTAssertTrue(reply.hasPrefix("Created"), reply)
        XCTAssertEqual(store.saved.first?.due, DueDate(date: TestClock.date(2026, 12, 14), hasTime: false))
    }

    func testTheFastPathsDayWithNoTimeIsNineAM() async {
        let store = FakeReminderStore()
        let aide = AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: store, calendar: TestClock.calendar, locale: TestClock.locale, now: { TestClock.now }))
        let reply = await aide.reply(to: "remind me to look at the car tomorrow")
        XCTAssertEqual(store.saved.first?.due, DueDate(date: TestClock.date(2026, 12, 15, 9, 0), hasTime: true))
        XCTAssertEqual(reply.spoken, "look at the car, tomorrow at 9:00 AM. Reminder set.")
    }

    // MARK: "Change its time to 9 AM" right after a create

    func testChangeItsTimeAfterACreateEditsThatReminderByIdAndKeepsTheDate() async throws {
        let model = RecordingModel()
        let store = FakeReminderStore()
        var dependencies = ToolRegistry.Dependencies(
            reminderStore: store, calendar: TestClock.calendar, locale: TestClock.locale, now: { TestClock.now })
        let board = dependencies.replyBoard
        let state = dependencies.reminderState
        dependencies.model = ModelCall { instructions, _, prompt in
            model.record(instructions, prompt)
            let tool = CreateReminderTool(store: store, calendar: TestClock.calendar, locale: TestClock.locale,
                                          now: { TestClock.now }, board: board, state: state)
            // What the tool's call does: its outcome is posted beside the model's words.
            let result = try await tool.perform(title: "send salary slip", due: "2026-12-30T00:00", notes: nil)
            board.postAside(CreateReminderTool.ownerText(result))
            return "Created the reminder \"send salary slip\"."
        }
        let aide = AideSession(dependencies: dependencies)

        // The request is read in code now: every month on the 30th, at 9:00 AM since no time was said.
        _ = await aide.reply(to: Self.salaryRequest)
        XCTAssertEqual(model.prompts.count, 0)
        let created = try XCTUnwrap(store.items.first)
        XCTAssertEqual(store.saved.first?.repeats, .monthly(day: 30))
        XCTAssertEqual(created.due, DueDate(date: TestClock.date(2026, 12, 30, 9, 0), hasTime: true))

        let asking = await aide.reply(to: "Change its time to 10 AM")
        XCTAssertEqual(model.prompts.count, 0, "Resolved in code, with no model turn")
        XCTAssertFalse(asking.text.contains("couldn't find"), asking.text)
        XCTAssertEqual(state.pending?.reminder.id, created.id, "The reminder just created, by its id")
        XCTAssertEqual(state.pending?.kind, .move(to: DueDate(date: TestClock.date(2026, 12, 30, 10, 0), hasTime: true)),
                       "The time changes; the date is kept")
        _ = await aide.confirmReply(try XCTUnwrap(asking.confirmation))
        XCTAssertEqual(store.rescheduled, [created.id])

        XCTAssertEqual(ReminderFollowUp.parse("Change its time to 9 AM", now: TestClock.now, calendar: TestClock.calendar),
                       .move(newDate: nil, newTime: "09:00"))
        XCTAssertEqual(ReminderFollowUp.parse("set the date to friday", now: TestClock.now, calendar: TestClock.calendar),
                       .move(newDate: "2026-12-18", newTime: nil))
    }

    func testTwelveAMReadAsTwelveIsStillTheReminderJustCreated() async throws {
        // The model passed the reminder's own time "12:00 AM" as "12:00" - noon on a 24-hour clock.
        let midnight = ReminderItem(id: "s", title: "send salary slip",
                                    due: DueDate(date: TestClock.date(2026, 12, 30, 0, 0), hasTime: true))
        let store = FakeReminderStore(items: [midnight])
        let state = ReminderConversationState()
        state.setFocus(midnight)
        let move = MoveReminderTool(store: store, state: state, calendar: TestClock.calendar, locale: TestClock.locale,
                                    now: { TestClock.now }, board: ToolReplyBoard())
        let reply = await move.perform(title: nil, time: "12:00", newDate: nil, newTime: "09:00")
        XCTAssertFalse(reply.contains("couldn't find"), reply)
        XCTAssertEqual(state.pending?.reminder.id, "s")
        XCTAssertEqual(state.pending?.kind, .move(to: DueDate(date: TestClock.date(2026, 12, 30, 9, 0), hasTime: true)))

        // And the summary gives the model the 24-hour time it should pass.
        let summary = ConversationSummary.text(state, now: TestClock.now, calendar: TestClock.calendar, locale: TestClock.locale) ?? ""
        XCTAssertTrue(summary.contains("(00:00 on a 24-hour clock)"), summary)
    }

    func testAnotherTimeIsNotTakenForTheReminderJustCreated() {
        let item = ReminderItem(id: "s", title: "x", due: DueDate(date: TestClock.date(2026, 12, 30, 0, 0), hasTime: true))
        XCTAssertTrue(ReminderFinder.sameClockTime(item, "12:00", calendar: TestClock.calendar))
        XCTAssertTrue(ReminderFinder.sameClockTime(item, "00:00", calendar: TestClock.calendar))
        XCTAssertFalse(ReminderFinder.sameClockTime(item, "13:00", calendar: TestClock.calendar))
        XCTAssertFalse(ReminderFinder.sameClockTime(item, "12:30", calendar: TestClock.calendar))
    }

    // MARK: No "Cancelled" he did not ask for

    func testARequestWhoseCallerIsEndedIsNeverAnsweredCancelled() async throws {
        let store = FakeReminderStore(items: [
            ReminderItem(id: "m", title: "buy medicine", due: DueDate(date: TestClock.date(2026, 12, 14, 14), hasTime: true)),
        ])
        let aide = AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: SlowReminderStore(store), calendar: TestClock.calendar, locale: TestClock.locale,
            now: { TestClock.now }))
        let chat = ChatViewModel(session: aide, preferences: Preferences(defaults: UserDefaults(suiteName: suite)!),
                                 speaker: RecordingSpeaker(), inbox: MemoryChatInbox())

        // As when iOS ends an Action Button request part way: the caller's task is cancelled.
        let caller = Task { await chat.ask("what's due today") }
        for _ in 0..<100 where !chat.isResponding {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(chat.isResponding)
        caller.cancel()
        _ = await caller.value

        XCTAssertFalse(chat.messages.contains { $0.text == ChatViewModel.requestCancelled },
                       chat.messages.map(\.text).joined(separator: " | "))
        XCTAssertTrue(chat.messages.last?.text.contains("buy medicine") ?? false,
                      "The request finished and its reply is in the chat")
        XCTAssertFalse(chat.isResponding)

        // A new message afterwards is answered as usual.
        chat.draft = "what's due today"
        await chat.send()
        XCTAssertFalse(chat.messages.contains { $0.text == ChatViewModel.requestCancelled })
    }

    func testTheSpinnersCancelStillSaysCancelled() async throws {
        let aide = AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: SlowReminderStore(FakeReminderStore()), calendar: TestClock.calendar,
            locale: TestClock.locale, now: { TestClock.now }))
        let chat = ChatViewModel(session: aide, preferences: Preferences(defaults: UserDefaults(suiteName: suite)!),
                                 speaker: RecordingSpeaker(), inbox: MemoryChatInbox())
        chat.draft = "what's due today"
        let sending = Task { await chat.send() }
        for _ in 0..<100 where !chat.isResponding {
            try await Task.sleep(for: .milliseconds(10))
        }
        chat.cancelWaiting()
        await sending.value
        XCTAssertTrue(chat.messages.contains { $0.text == ChatViewModel.requestCancelled })
    }
}
