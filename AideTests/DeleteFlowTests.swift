import XCTest
@testable import Aide

/// What the on-device model said on the owner's phone, send-time line and all.
enum PhoneReplies {
    static let echoedSentLine = "[Sent: Monday, 14 December 2026 at 11:48 PM, 2026-12-14T23:48 Asia/Kolkata UTC+05:30]"
    static let madeUp = echoedSentLine + "\nThe reminder titled buy medicine with the due date Monday, 14 December 2026 at 2:27 AM was not created. Please tell me what you need to change."
    static let tapYesWithNoButtons = echoedSentLine + "\nTo confirm, I'll delete it. Please tap Yes to proceed."
}

/// Records every model call: its instructions and the prompt it was given.
final class RecordingModel: @unchecked Sendable {
    private let lock = NSLock()
    private var _prompts: [String] = []
    private var _instructions: [String] = []
    var prompts: [String] { lock.lock(); defer { lock.unlock() }; return _prompts }
    var instructions: [String] { lock.lock(); defer { lock.unlock() }; return _instructions }

    func record(_ instructions: String, _ prompt: String) {
        lock.lock(); defer { lock.unlock() }
        _prompts.append(prompt)
        _instructions.append(instructions)
    }
}

/// The owner's phone test: after "Can you show me reminders?" listed "2:27 AM - buy medicine",
/// "Can you delete this?" got a made-up "was not created", "Want to delete it?" got "tap Yes" with
/// no buttons, and every model reply began with a "[Sent: ...]" line, shown and spoken.
/// Now is Monday 14 December 2026, 09:05 in Toronto.
@MainActor
final class DeleteFlowTests: XCTestCase {
    typealias FakeModel = RecordingModel
    static let echoedSentLine = PhoneReplies.echoedSentLine
    static let madeUp = PhoneReplies.madeUp
    static let tapYesWithNoButtons = PhoneReplies.tapYesWithNoButtons

    private let medicine = ReminderItem(id: "m", title: "buy medicine",
                                        due: DueDate(date: TestClock.date(2026, 12, 14, 2, 27), hasTime: true))
    private var suite = ""

    override func setUp() async throws {
        suite = "DeleteFlowTests-\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    /// A session whose model answers a request to see reminders with listReminders, as the model
    /// does, and anything else with `otherwise`.
    private func session(_ items: [ReminderItem], model: FakeModel, otherwise: String = PhoneReplies.madeUp)
        -> (AideSession, FakeReminderStore) {
        let store = FakeReminderStore(items: items)
        var dependencies = ToolRegistry.Dependencies(
            reminderStore: store, calendar: TestClock.calendar, locale: TestClock.locale, now: { TestClock.now })
        let board = dependencies.replyBoard
        let state = dependencies.reminderState
        dependencies.model = ModelCall { instructions, _, prompt in
            model.record(instructions, prompt)
            if prompt.lowercased().contains("show me reminders") {
                _ = await ListRemindersTool(store: store, calendar: TestClock.calendar, locale: TestClock.locale,
                                            now: { TestClock.now }, board: board, state: state)
                    .perform(range: "today", date: nil, days: nil, includeCompleted: false)
                return PhoneReplies.echoedSentLine + "\nHere they are."
            }
            return otherwise
        }
        return (AideSession(dependencies: dependencies), store)
    }

    // MARK: Reproduction 1 - "Can you delete this?" after a list of one

    func testDeleteThisAfterAListOfOneShowsTheCardAtOnceWithNoModelTurn() async throws {
        let model = FakeModel()
        let (aide, store) = session([medicine], model: model)

        // The listing is read in code now, so no model turn at all.
        let list = await aide.reply(to: "Can you show me reminders?")
        XCTAssertTrue(list.text.contains("buy medicine"), list.text)
        XCTAssertEqual(model.prompts.count, 0)

        let asking = await aide.reply(to: "Can you delete this?")
        XCTAssertEqual(model.prompts.count, 0, "No model turn between \"delete this\" and the card")
        XCTAssertNotNil(asking.confirmation, "Yes and Cancel at once")
        XCTAssertTrue(asking.text.hasPrefix("Delete this reminder?\n• buy medicine"), asking.text)
        XCTAssertFalse(asking.text.contains("created"), asking.text)
        XCTAssertEqual(asking.spoken, "buy medicine, today at 2:27 AM. Delete it?")
        XCTAssertFalse(store.changedAnything, "Nothing is deleted before Yes")

        let done = await aide.confirmReply(try XCTUnwrap(asking.confirmation))
        XCTAssertEqual(store.deleted, ["m"])
        XCTAssertTrue(done.text.hasPrefix("Deleted \"buy medicine\""), done.text)
        XCTAssertEqual(done.spoken, "buy medicine, today at 2:27 AM. Deleted.")
    }

    // MARK: Reproduction 2 - "Want to delete it?" got "tap Yes" with no buttons

    func testWantToDeleteItShowsTheCardInOneStep() async throws {
        let model = FakeModel()
        let (aide, store) = session([medicine], model: model, otherwise: Self.tapYesWithNoButtons)
        _ = await aide.reply(to: "Can you show me reminders?")

        let asking = await aide.reply(to: "Want to delete it?")
        XCTAssertNotNil(asking.confirmation, "The card comes now, not after a typed Yes")
        XCTAssertEqual(model.prompts.count, 0)
        XCTAssertFalse(asking.text.localizedCaseInsensitiveContains("tap yes"), asking.text)
        XCTAssertFalse(store.changedAnything)
    }

    // MARK: Reproduction 3 - the model's words, when it is still asked

    func testAMadeUpWasNotCreatedIsReplacedWhenNoToolRan() async {
        let model = FakeModel()
        let (aide, _) = session([medicine], model: model)
        // Nothing shown just before, so the model is asked - and makes something up.
        let reply = await aide.reply(to: "what about that thing")
        XCTAssertEqual(model.prompts.count, 1)
        XCTAssertEqual(reply.text, ReplyCleanup.unbackedClaim)
        XCTAssertNil(reply.confirmation)
    }

    func testTapYesWithNothingWaitingIsReplaced() async {
        let model = FakeModel()
        let (aide, _) = session([medicine], model: model, otherwise: Self.tapYesWithNoButtons)
        let reply = await aide.reply(to: "what about that thing")
        XCTAssertEqual(reply.text, ReplyCleanup.noButtons)
    }

    func testTapYesIsKeptWhileACardIsWaiting() {
        XCTAssertEqual(ReplyCleanup.checked("Please tap the Yes button above.", reminderToolAnswered: false, waitingForYes: true),
                       "Please tap the Yes button above.")
        XCTAssertEqual(ReplyCleanup.checked("Created the reminder \"call mom\".", reminderToolAnswered: true, waitingForYes: false),
                       "Created the reminder \"call mom\".")
        XCTAssertEqual(ReplyCleanup.checked("The capital of France is Paris.", reminderToolAnswered: false, waitingForYes: false),
                       "The capital of France is Paris.")
    }

    // MARK: The working path it is compared with

    func testNamingTheReminderStillGoesThroughItsTool() async throws {
        // "delete the buy medicine one" names it, so the model's deleteReminder call finds it.
        let state = ReminderConversationState()
        let store = FakeReminderStore(items: [medicine])
        let board = ToolReplyBoard()
        let tool = DeleteReminderTool(store: store, state: state, calendar: TestClock.calendar, locale: TestClock.locale,
                                      now: { TestClock.now }, board: board)
        _ = await tool.perform(title: "buy medicine", time: nil)
        XCTAssertEqual(state.pending?.reminder.id, "m")
        XCTAssertEqual(state.takeSpoken(), ["buy medicine, today at 2:27 AM. Delete it?"])
        XCTAssertNil(ReminderFollowUp.parse("delete the buy medicine one", now: TestClock.now, calendar: TestClock.calendar),
                     "A named reminder is left to its tool")
    }

    // MARK: Several shown, and moves

    func testDeleteThisAfterSeveralAsksWhichWithButtons() async throws {
        let model = FakeModel()
        let dentist = ReminderItem(id: "d", title: "Call the dentist",
                                   due: DueDate(date: TestClock.date(2026, 12, 14, 16), hasTime: true))
        let (aide, store) = session([medicine, dentist], model: model)
        _ = await aide.reply(to: "Can you show me reminders?")

        let which = await aide.reply(to: "delete this")
        XCTAssertEqual(which.text, ReminderFollowUps.whichOne)
        XCTAssertNil(which.confirmation)
        XCTAssertEqual(which.messageChoices.count, 2)
        XCTAssertTrue(which.messageChoices[1].title.hasPrefix("Call the dentist ("), which.messageChoices[1].title)
        XCTAssertEqual(model.prompts.count, 0)

        let asking = await aide.choose(which.messageChoices[1])
        XCTAssertNotNil(asking.confirmation)
        XCTAssertTrue(asking.text.contains("Call the dentist"), asking.text)
        _ = await aide.confirmReply(try XCTUnwrap(asking.confirmation))
        XCTAssertEqual(store.deleted, ["d"])
    }

    func testMoveItToFivePmAfterAListOfOneOffersTheMove() async throws {
        let model = FakeModel()
        let (aide, store) = session([medicine], model: model)
        _ = await aide.reply(to: "Can you show me reminders?")

        let asking = await aide.reply(to: "move it to 5pm")
        XCTAssertEqual(model.prompts.count, 0)
        XCTAssertNotNil(asking.confirmation)
        XCTAssertEqual(asking.spoken, "buy medicine, today at 2:27 AM. Move it to today at 5:00 PM?")
        let done = await aide.confirmReply(try XCTUnwrap(asking.confirmation))
        XCTAssertEqual(store.rescheduled, ["m"])
        XCTAssertEqual(store.items.first?.due, DueDate(date: TestClock.date(2026, 12, 14, 17), hasTime: true))
        XCTAssertEqual(done.spoken, "buy medicine, moved to today at 5:00 PM.")
    }

    func testCancelItWhileACardWaitsClosesTheCardAndNeverOffersADelete() async throws {
        let model = FakeModel()
        let (aide, store) = session([medicine], model: model, otherwise: "OK.")
        _ = await aide.reply(to: "Can you show me reminders?")
        let move = await aide.reply(to: "move it to 5pm")
        let moveID = try XCTUnwrap(move.confirmation)

        // "cancel it" answers the card on screen, as its Cancel button would.
        let reply = await aide.reply(to: "cancel it")
        XCTAssertNil(reply.confirmation, "No new card: \(reply.text)")
        XCTAssertFalse(reply.text.hasPrefix("Delete this reminder?"), reply.text)
        XCTAssertEqual(reply.answeredCard, moveID)
        XCTAssertNil(aide.dependencies.reminderState.pending, "The move is closed, not done")
        XCTAssertFalse(store.changedAnything)
    }

    func testDeleteItLongAfterTheListIsLeftToTheModel() async {
        let model = FakeModel()
        let (aide, _) = session([medicine], model: model, otherwise: "OK.")
        _ = await aide.reply(to: "Can you show me reminders?")
        _ = await aide.reply(to: "note: bought engine oil")
        _ = await aide.reply(to: "delete it")
        XCTAssertEqual(model.prompts, ["delete it"], "The list is read in code; \"it\" may be the note now, so code does not guess")
    }

    func testFollowUpWordings() {
        func parse(_ text: String) -> ReminderFollowUp? {
            ReminderFollowUp.parse(text, now: TestClock.now, calendar: TestClock.calendar)
        }
        for text in ["Can you delete this?", "Want to delete it?", "delete it", "Delete that one.", "please remove it",
                     "ok, delete this reminder", "Could you remove it please", "get rid of it",
                     "cancel it", "cancel that", "Could you cancel it please"] {
            XCTAssertEqual(parse(text), .delete, text)
        }
        XCTAssertEqual(parse("move it to 5pm"), .move(newDate: nil, newTime: "17:00"))
        XCTAssertEqual(parse("Can you move this to 5:30 pm?"), .move(newDate: nil, newTime: "17:30"))
        XCTAssertEqual(parse("move it to tomorrow"), .move(newDate: "2026-12-15", newTime: nil))
        XCTAssertEqual(parse("push it to tomorrow at the same time"), .move(newDate: "2026-12-15", newTime: nil))
        XCTAssertEqual(parse("move it to tomorrow 6pm"), .move(newDate: "2026-12-15T18:00", newTime: nil))
        XCTAssertEqual(parse("reschedule that to friday at 18:00"), .move(newDate: "2026-12-18T18:00", newTime: nil))
        for text in ["delete the buy medicine one", "delete", "move it", "move it somewhere nice", "delete the news",
                     "delete my Uber coupon", "cancel", "clear it"] {
            XCTAssertNil(parse(text), text)
        }
    }

    // MARK: The send time never reaches the screen or the voice

    func testTheSendTimeIsInTheInstructionsNotBeforeHisMessage() async {
        let model = FakeModel()
        let (aide, _) = session([medicine], model: model, otherwise: "Hello!")
        _ = await aide.reply(to: "hello there")
        XCTAssertEqual(model.prompts, ["hello there"], "His words only")
        let instructions = model.instructions.first ?? ""
        XCTAssertTrue(instructions.contains("2026-12-14T09:05"), instructions)
        XCTAssertFalse(instructions.contains("[Sent"), instructions)
    }

    func testNoReplyContainsTheSendTimeLine() async throws {
        let model = FakeModel()
        let (aide, _) = session([medicine], model: model, otherwise: Self.echoedSentLine + "\nHello! How can I help?")
        var replies: [AideReply] = []
        for text in ["hello there", "Can you show me reminders?", "tell me a joke", "what about that thing"] {
            replies.append(await aide.reply(to: text))
        }
        for reply in replies {
            XCTAssertFalse(reply.text.contains("[Sent:"), reply.text)
            XCTAssertFalse((reply.spoken ?? "").contains("[Sent:"), reply.spoken ?? "")
            XCTAssertFalse((SpokenReply.line(for: reply.spoken ?? reply.text) ?? "").contains("[Sent:"))
        }
        XCTAssertEqual(replies[0].text, "Hello! How can I help?")
        // Even text that somehow still carries it is never read aloud with it.
        XCTAssertEqual(SpokenReply.line(for: Self.echoedSentLine + "\nHere they are."), "Here they are.")
        XCTAssertEqual(ReplyCleanup.checked(Self.echoedSentLine, reminderToolAnswered: false, waitingForYes: false),
                       ReplyCleanup.nothingSaid)
    }

    // MARK: Spoken replies start with the thing

    func testSpokenReminderIsTitleFirstWithAShortTime() {
        func when(_ date: Date, time: Bool = true) -> String {
            SpokenReminder.line(ReminderItem(title: "buy medicine", due: DueDate(date: date, hasTime: time)),
                                now: TestClock.now, calendar: TestClock.calendar, locale: TestClock.locale)
        }
        XCTAssertEqual(when(TestClock.date(2026, 12, 14, 2, 27)), "buy medicine, today at 2:27 AM")
        XCTAssertEqual(when(TestClock.date(2026, 12, 15, 9)), "buy medicine, tomorrow at 9:00 AM")
        XCTAssertEqual(when(TestClock.date(2026, 12, 18, 18)), "buy medicine, Friday at 6:00 PM")
        XCTAssertEqual(when(TestClock.date(2026, 12, 28), time: false), "buy medicine, December 28")
        XCTAssertEqual(when(TestClock.date(2026, 12, 13, 8)), "buy medicine, yesterday at 8:00 AM")
        for line in [when(TestClock.date(2027, 1, 20, 7)), when(TestClock.date(2026, 12, 14, 2, 27))] {
            XCTAssertFalse(line.contains("2026") || line.contains("2027"), line)
            XCTAssertFalse(line.contains("T0") || line.contains("Toronto") || line.contains("UTC"), line)
        }
    }

    func testAListOfOneIsReadAsTheReminderItself() async {
        let model = FakeModel()
        let (aide, _) = session([medicine], model: model)
        let list = await aide.reply(to: "Can you show me reminders?")
        XCTAssertEqual(list.spoken, "buy medicine, today at 2:27 AM.")
        XCTAssertTrue(list.text.contains("2:27"), "The screen keeps the list: \(list.text)")
    }

    func testAReminderCreatedIsReadTitleFirst() async {
        let model = FakeModel()
        let (aide, _) = session([], model: model)
        let reply = await aide.reply(to: "remind me to buy medicine tomorrow at 9am")
        XCTAssertTrue(reply.text.contains("December 15, 2026"), "The screen keeps the full date: \(reply.text)")
        XCTAssertEqual(reply.spoken, "buy medicine, tomorrow at 9:00 AM. Reminder set.")
        XCTAssertEqual(model.prompts.count, 0, "The fast path made it")
    }

    func testSpokenTextNeverSaysTheYearIsoTimeOrTimeZone() {
        XCTAssertEqual(SpokenText.tidy("Delete this reminder?\n• Call mom\nDue: Monday, December 14, 2026 at 10:00 AM"),
                       "Delete this reminder?\n• Call mom\nDue: Monday, December 14 at 10:00 AM")
        XCTAssertEqual(SpokenText.tidy("Due Monday, 14 December 2026 at 2:27 AM."), "Due Monday, 14 December at 2:27 AM.")
        XCTAssertEqual(SpokenText.tidy("It is 2026-12-14T23:48 Asia/Kolkata UTC+05:30 now."), "It is now.")
    }

    // MARK: Through the chat screen, as the phone runs it

    func testTheChatSpeaksTitleFirstAndShowsTheCardForDeleteThis() async throws {
        let store = FakeReminderStore(items: [medicine])
        let speaker = RecordingSpeaker()
        let aide = AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: store, calendar: TestClock.calendar, locale: TestClock.locale, now: { TestClock.now }))
        let chat = ChatViewModel(session: aide, preferences: Preferences(defaults: UserDefaults(suiteName: suite)!),
                                 speaker: speaker, inbox: MemoryChatInbox())

        // The fast path's list: answered with the model unavailable too, as on the CI simulator.
        chat.draft = "what's due today"
        await chat.send()
        XCTAssertEqual(speaker.spoken.last, "buy medicine, today at 2:27 AM.")

        chat.draft = "Can you delete this?"
        await chat.send()
        let asking = try XCTUnwrap(chat.messages.last)
        XCTAssertEqual(asking.confirmation?.state, .waiting, "Yes and Cancel are on the reply")
        XCTAssertEqual(speaker.spoken.last, "buy medicine, today at 2:27 AM. Delete it?")

        await chat.answer(messageID: asking.id, yes: true)
        XCTAssertEqual(store.deleted, ["m"])
        XCTAssertEqual(speaker.spoken.last, "buy medicine, today at 2:27 AM. Deleted.")
        XCTAssertFalse(chat.messages.contains { $0.text.contains("[Sent:") })
        XCTAssertFalse(speaker.spoken.contains { $0.contains("[Sent:") || $0.contains("2026") })
    }
}
