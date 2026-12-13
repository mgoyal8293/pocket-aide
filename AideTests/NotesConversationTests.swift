import XCTest
@testable import Aide

/// Notes through the whole session, on the fast path so no model is needed: saving, "when did I
/// last", "when was that?" after a note answer, Share and Undo, Yes on a note delete, the running
/// summary, and reminders read by code. Now is Monday 14 December 2026, 09:05 in Toronto.
@MainActor
final class NotesConversationTests: XCTestCase {
    private let reminders = FakeReminderStore(items: [
        ReminderItem(id: "g", title: "Buy groceries", due: DueDate(date: TestClock.date(2026, 12, 14, 13, 0), hasTime: true)),
    ])
    private let notes = MemoryNoteStore()
    private let noteState = NoteConversationState()
    private let state = ReminderConversationState()

    private func session() -> AideSession {
        AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: reminders,
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            reminderState: state,
            noteStore: notes,
            noteState: noteState
        ))
    }

    func testANoteIsSavedByCodeWithShareAndUndo() async throws {
        let reply = await session().reply(to: "Note: paid gas bill 1250 on 3rd")
        XCTAssertEqual(reply.text, "Saved your note, dated Thursday, December 3, 2026 (from \"on 3rd\"):\n\"paid gas bill 1250 on 3rd\"")
        let saved = try XCTUnwrap(try notes.all().first)
        XCTAssertEqual(saved.text, "paid gas bill 1250 on 3rd")
        XCTAssertEqual(reply.undoNote, saved.id)
        XCTAssertEqual(reply.sharedNotes.map(\.id), [saved.id])
        XCTAssertEqual(reply.sharedNotes.first?.text, "paid gas bill 1250 on 3rd\n(Thursday, December 3, 2026)")
        XCTAssertNil(reply.confirmation)
    }

    func testRememberThatSavesANoteAndRememberToDoesNot() async throws {
        let aide = session()
        XCTAssertTrue(aide.answersWithoutModel("remember that the plumber is Ravi"))
        _ = await aide.reply(to: "remember that the plumber is Ravi")
        XCTAssertEqual(try notes.all().map(\.text), ["the plumber is Ravi"])
        XCTAssertFalse(aide.answersWithoutModel("remember to call the plumber"), "That one is for the model")
    }

    func testWhenDidILastThenWhenWasThat() async throws {
        let aide = session()
        _ = await aide.reply(to: "note paid gas bill 1250 on 3rd")
        _ = await aide.reply(to: "note bought engine oil")

        let answer = await aide.reply(to: "When did we last pay the gas bill?")
        XCTAssertEqual(answer.text, "Last time: Thursday, December 3, 2026\n\"paid gas bill 1250 on 3rd\"\nAmount in the note: 1250")
        XCTAssertEqual(answer.sharedNotes.count, 1)
        XCTAssertNil(answer.undoNote)

        let followUp = await aide.reply(to: "when was that?")
        XCTAssertEqual(followUp.text, "That note is dated Thursday, December 3, 2026\n\"paid gas bill 1250 on 3rd\"\nAmount in the note: 1250")
    }

    func testAfterTheConversationMovesOnToAReminderThatIsNoLongerTheNote() async {
        let aide = session()
        _ = await aide.reply(to: "note bought engine oil")
        XCTAssertNotNil(noteState.noteJustShown)
        _ = await aide.reply(to: "remind me to call the plumber tomorrow at 7pm")

        XCTAssertNil(noteState.noteJustShown, "The last reply was about a reminder")
        XCTAssertFalse(aide.answersWithoutModel("when was that?"))
        let fast = await aide.fastReply(to: "when was that?")
        XCTAssertNil(fast, "Left to the model, which has the reminder in the running summary")
        XCTAssertEqual(state.focus?.title, "call the plumber")
        XCTAssertNil(NoteSummary.adding(noteState.noteJustShown, to: nil, locale: TestClock.locale))
    }

    func testAYesOnAReminderAlsoMovesOnFromTheNote() async throws {
        let aide = session()
        _ = await aide.reply(to: "note bought engine oil")
        let dependencies = aide.dependencies
        _ = await DeleteReminderTool(store: reminders, state: state, calendar: TestClock.calendar, locale: TestClock.locale,
                                     now: { TestClock.now }, board: dependencies.replyBoard).perform(title: "groceries", time: nil)
        _ = await aide.confirm(try XCTUnwrap(state.pending).id)
        XCTAssertNil(noteState.noteJustShown)
    }

    func testWhenWasThatWithNoNoteShownIsLeftToTheModel() async {
        let aide = session()
        XCTAssertFalse(aide.answersWithoutModel("when was that?"))
        let reply = await aide.fastReply(to: "when was that?")
        XCTAssertNil(reply)
    }

    func testTheNoteLastShownIsInTheSummaryTheModelIsGiven() async throws {
        let aide = session()
        _ = await aide.reply(to: "note paid gas bill 1250 on 3rd")
        let summary = try XCTUnwrap(NoteSummary.adding(
            noteState.noteJustShown,
            to: ConversationSummary.text(state, now: TestClock.now, calendar: TestClock.calendar, locale: TestClock.locale),
            locale: TestClock.locale))
        XCTAssertTrue(summary.contains("The note last shown (\"that\"): dated Thursday, December 3, 2026 - \"paid gas bill 1250 on 3rd\"."), summary)
        XCTAssertTrue(summary.contains("Owner: note paid gas bill 1250 on 3rd"), "The fast-path turn is in the running summary: \(summary)")
    }

    func testUndoRemovesTheNoteJustSaved() async throws {
        let aide = session()
        let reply = await aide.reply(to: "note: bought engine oil")
        let text = aide.undoNote(try XCTUnwrap(reply.undoNote))
        XCTAssertEqual(text, "Undone - the note \"bought engine oil\" is no longer saved.")
        XCTAssertTrue(try notes.all().isEmpty)
    }

    func testYesOnANoteDeleteDeletesIt() async throws {
        let aide = session()
        _ = await aide.reply(to: "note paid gas bill 1250 on 3rd")
        let dependencies = aide.dependencies
        let offered = DeleteNoteTool(book: dependencies.noteBook, state: noteState, board: dependencies.replyBoard).perform(words: "gas bill")
        XCTAssertTrue(offered.offered)
        let pending = try XCTUnwrap(noteState.pending)

        let text = await aide.confirm(pending.id)
        XCTAssertEqual(text, "Deleted the note dated Thursday, December 3, 2026: \"paid gas bill 1250 on 3rd\".")
        XCTAssertTrue(try notes.all().isEmpty)
        XCTAssertTrue(reminders.deleted.isEmpty, "Yes on a note never touches Reminders")
    }

    func testStartingOverForgetsTheNoteLastShown() async {
        let aide = session()
        _ = await aide.reply(to: "note paid gas bill")
        XCTAssertNotNil(noteState.focus)
        aide.startOver()
        XCTAssertNil(noteState.focus)
    }

    func testRemindersOnTheFastPath() async throws {
        let aide = session()
        let created = await aide.reply(to: "remind me to call mom at 6pm")
        XCTAssertTrue(created.text.hasPrefix("Created the reminder \"call mom\""), created.text)
        XCTAssertEqual(reminders.saved.first?.due, DueDate(date: TestClock.date(2026, 12, 14, 18, 0), hasTime: true))
        XCTAssertEqual(state.focus?.title, "call mom", "\"Move it\" next means this one")

        let listed = await aide.reply(to: "show today's reminders")
        XCTAssertTrue(listed.text.hasPrefix("2 reminders today:"), listed.text)
        XCTAssertEqual(state.lastRequest, ListedRequest(range: .today, includeCompleted: false))
    }

    func testTheSelfTestFindsItsNoteAndLeavesTheOwnersNotesAlone() async throws {
        _ = await session().reply(to: "note bought milk")
        let runner = SelfTestRunner(dependencies: session().dependencies)
        await runner.run()
        let roundTrip = try XCTUnwrap(runner.checks.first { $0.name == "Note round trip" })
        XCTAssertEqual(roundTrip.result, .passed, roundTrip.detail)
        let parse = try XCTUnwrap(runner.checks.first { $0.name == "Reminder parse" })
        XCTAssertTrue(parse.detail.contains("Fast path (code):"), parse.detail)
        XCTAssertTrue(parse.detail.contains("read it right"), parse.detail)
        XCTAssertEqual(try notes.all().map(\.text), ["bought milk"])
    }
}
