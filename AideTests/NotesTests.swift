import XCTest
@testable import Aide

/// Saving notes in his words with a pinned date, and answering "when did I last", the range
/// question and "nothing matches" from them. Today is Monday 14 December 2026 in Toronto.
final class NotesTests: XCTestCase {
    private let store = MemoryNoteStore()
    private let state = NoteConversationState()
    private let board = ToolReplyBoard()

    private func book(at date: Date = TestClock.now) -> NoteBook {
        NoteBook(store: store, calendar: TestClock.calendar, locale: TestClock.locale, now: { date })
    }

    private func day(_ y: Int, _ m: Int, _ d: Int) -> NoteDay { NoteDay(year: y, month: m, day: d)! }

    @discardableResult
    private func save(_ text: String, at date: Date = TestClock.now) -> Note {
        guard case .saved(let note, _) = book(at: date).save(text) else {
            XCTFail("not saved: \(text)")
            return Note(text: "", savedAt: date, savedDay: day(2000, 1, 1), about: nil)
        }
        return note
    }

    // MARK: Saving

    func testANoteIsSavedVerbatimWithTodaysDate() throws {
        let note = save("Bought engine oil for the car")
        XCTAssertEqual(note.text, "Bought engine oil for the car")
        XCTAssertEqual(note.savedDay, day(2026, 12, 14))
        XCTAssertNil(note.about)
        XCTAssertEqual(note.when, NoteSpan(day: day(2026, 12, 14)))
        XCTAssertEqual(try store.all(), [note])
    }

    func testANamedDateIsPinnedBesideHisWords() {
        let note = save("paid gas bill 1250 on 3rd")
        XCTAssertEqual(note.text, "paid gas bill 1250 on 3rd", "The words stay exactly as he gave them")
        XCTAssertEqual(note.about, NoteSpan(day: day(2026, 12, 3)))
        XCTAssertEqual(note.savedDay, day(2026, 12, 14))
    }

    func testTheClockTimeANoteIsWrittenAtNeverMovesItsDate() {
        // The defect the earlier app had: a time late in the day pulled the date back a week.
        let early = save("paid the gas bill yesterday", at: TestClock.date(2026, 12, 14, 0, 30))
        let late = save("paid the gas bill yesterday", at: TestClock.date(2026, 12, 14, 23, 55))
        XCTAssertEqual(early.about, NoteSpan(day: day(2026, 12, 13)))
        XCTAssertEqual(late.about, NoteSpan(day: day(2026, 12, 13)))
        let today = save("paid the gas bill today", at: TestClock.date(2026, 12, 14, 7, 30))
        XCTAssertEqual(today.about, NoteSpan(day: day(2026, 12, 14)))
    }

    func testASavedReplyQuotesTheNoteAndSaysTheDate() {
        let tool = SaveNoteTool(book: book(), state: state, board: board)
        let reply = tool.perform(text: "paid gas bill 1250 on 3rd")
        XCTAssertEqual(reply, "Saved your note, dated Thursday, December 3, 2026 (from \"on 3rd\"):\n\"paid gas bill 1250 on 3rd\"")
        XCTAssertEqual(board.take(), [reply])
        XCTAssertEqual(state.focus?.text, "paid gas bill 1250 on 3rd")
        XCTAssertEqual(state.takeTurn().saved?.text, "paid gas bill 1250 on 3rd")
    }

    func testAFutureDateIsNotUsedAndTheReplySaysSo() {
        let tool = SaveNoteTool(book: book(), state: state, board: board)
        let reply = tool.perform(text: "gas bill due tomorrow")
        XCTAssertTrue(reply.hasPrefix("Saved your note, dated today, Monday, December 14, 2026. \"tomorrow\" isn't a day that has been"), reply)
        XCTAssertNil(try store.all().first?.about)
    }

    func testTheModelsRewordingIsReplacedByHisOwnWords() {
        state.beginTurn(message: "note: paid the GAS bill 1250 on 3rd")
        let tool = SaveNoteTool(book: book(), state: state, board: board)
        _ = tool.perform(text: "Gas bill was paid")
        XCTAssertEqual(try store.all().first?.text, "paid the GAS bill 1250 on 3rd")

        XCTAssertEqual(NoteWords.verbatim("paid the gas bill 1250", message: "note: paid the GAS bill 1250 on 3rd"),
                       "paid the GAS bill 1250", "A part of his message is kept in his spelling")
        XCTAssertEqual(NoteWords.verbatim("\"the plumber is Ravi\"", message: "remember that the plumber is Ravi"),
                       "the plumber is Ravi")
    }

    func testAnEmptyNoteIsNotSaved() {
        XCTAssertEqual(book().save("   "), .empty)
        XCTAssertTrue(try store.all().isEmpty)
    }

    func testTheFileStoreKeepsNotesAcrossLaunches() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("notes.json")
        let first = FileNoteStore(url: url)
        let note = Note(text: "paid gas bill 1250 on 3rd", savedAt: TestClock.now, savedDay: day(2026, 12, 14),
                        about: NoteSpan(day: day(2026, 12, 3)))
        try first.add(note)

        let reopened = FileNoteStore(url: url)
        XCTAssertEqual(try reopened.all(), [note])
        XCTAssertTrue(try reopened.delete(id: note.id))
        XCTAssertFalse(try reopened.delete(id: note.id))
        XCTAssertTrue(try FileNoteStore(url: url).all().isEmpty)
    }

    // MARK: Matching

    func testMatchingFoldsHisWordingAndNeedsEveryNamingWord() {
        let buyOil = NoteMatcher.queryWords("when did I last buy oil")
        XCTAssertEqual(buyOil, ["buy", "oil"])
        XCTAssertTrue(NoteMatcher.matches(query: buyOil, noteText: "bought engine oil for the car"))
        XCTAssertFalse(NoteMatcher.matches(query: buyOil, noteText: "bought milk"))

        let water = NoteMatcher.queryWords("when did we last pay the water bill")
        XCTAssertFalse(NoteMatcher.matches(query: water, noteText: "paid gas bill 1250 on 3rd"), "Not the gas note dressed up as a water one")
        let gas = NoteMatcher.queryWords("when did we last pay the gas bill")
        XCTAssertTrue(NoteMatcher.matches(query: gas, noteText: "paid gas bill 1250 on 3rd"))

        let electricity = NoteMatcher.queryWords("what was the electricity consumption")
        XCTAssertTrue(NoteMatcher.matches(query: electricity, noteText: "electricity 212 units last month"))
    }

    // MARK: When did I last

    func testWhenDidILastAnswersWithTheDateAndQuotesTheNote() {
        save("paid gas bill 1250 on 3rd")
        let tool = FindNotesTool(book: book(), state: state, board: board)
        let reply = tool.perform(subject: "pay the gas bill", period: nil)
        XCTAssertEqual(reply, """
            Last time: Thursday, December 3, 2026
            "paid gas bill 1250 on 3rd"
            Amount in the note: 1250
            """)
        XCTAssertEqual(state.takeTurn().shown.map(\.text), ["paid gas bill 1250 on 3rd"], "The note shown gets a Share button")
    }

    func testSeveralMatchesAnswerWithTheMostRecentAndListTheEarlierOnes() {
        save("bought engine oil", at: TestClock.date(2026, 9, 2, 10))
        save("bought oil for the car on 5th", at: TestClock.date(2026, 11, 20, 10))
        save("bought sunflower oil 5 litres", at: TestClock.date(2026, 10, 1, 10))
        save("bought milk", at: TestClock.date(2026, 12, 10, 10))

        guard case .latest(let latest, let earlier, let total) = book().find(subject: "buy oil", period: nil) else {
            return XCTFail("expected an answer")
        }
        XCTAssertEqual(latest.text, "bought oil for the car on 5th")
        XCTAssertEqual(latest.when, NoteSpan(day: day(2026, 11, 5)), "Dated by the day he named, not the day he saved it")
        XCTAssertEqual(earlier.map(\.text), ["bought sunflower oil 5 litres", "bought engine oil"])
        XCTAssertEqual(total, 3)

        let reply = NoteReply.answer(.latest(latest, earlier: earlier, total: total), book: book()).text
        XCTAssertTrue(reply.hasPrefix("Last time: Thursday, November 5, 2026\n\"bought oil for the car on 5th\""), reply)
        XCTAssertTrue(reply.contains("Earlier:\n• Thu, Oct 1, 2026 - \"bought sunflower oil 5 litres\"\n• Wed, Sep 2, 2026 - \"bought engine oil\""), reply)
        XCTAssertFalse(reply.contains("Amount in the note: 5"), "The 5th is a date, not an amount: \(reply)")
    }

    func testANoteWithNoNamedDateSaysItIsTheDayItWasSaved() {
        save("bought engine oil", at: TestClock.date(2026, 12, 1, 10))
        let reply = NoteReply.answer(book().find(subject: "oil", period: nil), book: book()).text
        XCTAssertTrue(reply.hasPrefix("Last time: Tuesday, December 1, 2026 (the day it was saved)"), reply)
    }

    func testNothingMatchingSaysSoAndNeverGuesses() {
        save("paid gas bill 1250 on 3rd")
        let outcome = book().find(subject: "pay the water bill", period: nil)
        XCTAssertEqual(outcome, .nothing(subject: "pay water bill", period: nil))
        let reply = NoteReply.answer(outcome, book: book())
        XCTAssertEqual(reply.text, "I have no note about \"pay water bill\". I only answer from the notes you've saved, so I won't guess.")
        XCTAssertTrue(reply.shown.isEmpty)
    }

    // MARK: Ranges

    func testWhatWasItLastMonthAnswersFromTheNotesInThatMonth() {
        save("electricity 205 units", at: TestClock.date(2026, 10, 5, 9))
        save("electricity 212 units last month")
        let tool = FindNotesTool(book: book(), state: state, board: board)
        let reply = tool.perform(subject: "electricity consumption", period: "last month")
        XCTAssertEqual(reply, """
            One note from November 2026, dated November 2026
            "electricity 212 units last month"
            Amount in the note: 212 units
            """)
    }

    func testTheTimeLeftInTheSubjectIsStillRead() {
        save("electricity 212 units last month")
        guard case .inPeriod(let notes, let period, _) = book().find(subject: "electricity consumption last month", period: nil) else {
            return XCTFail("expected notes from last month")
        }
        XCTAssertEqual(notes.map(\.text), ["electricity 212 units last month"])
        XCTAssertEqual(period, NoteSpan(first: day(2026, 11, 1), last: day(2026, 11, 30)))
    }

    func testSeveralNotesInARangeAreListedNewestFirst() {
        save("paid gas bill 1100", at: TestClock.date(2026, 11, 3, 9))
        save("paid gas bill 1250", at: TestClock.date(2026, 11, 28, 9))
        save("paid gas bill 900", at: TestClock.date(2026, 10, 3, 9))
        let reply = NoteReply.answer(book().find(subject: "gas bill", period: "in November"), book: book()).text
        XCTAssertEqual(reply, """
            2 notes about "gas bill" from November 2026:
            • Sat, Nov 28, 2026 - "paid gas bill 1250"
            • Tue, Nov 3, 2026 - "paid gas bill 1100"
            """)
        XCTAssertEqual(SpokenReply.line(for: reply), "You have 2 notes about \"gas bill\" from November 2026.")
    }

    func testARangeWithNothingInItSaysSo() {
        save("electricity 212 units last month")
        let outcome = book().find(subject: "electricity", period: "in October")
        XCTAssertEqual(outcome, .nothing(subject: "electricity", period: NoteSpan(first: day(2026, 10, 1), last: day(2026, 10, 31))))
        XCTAssertEqual(NoteReply.answer(outcome, book: book()).text,
                       "I have no note about \"electricity\" from October 2026. I only answer from the notes you've saved, so I won't guess.")
    }

    func testTimeWordsThatAreNotPastDaysAreNotGuessed() {
        save("paid gas bill")
        XCTAssertEqual(book().find(subject: "gas bill", period: "next week"), .unreadablePeriod("next week"))
        XCTAssertEqual(book().find(subject: "gas bill", period: "sometime around then"), .unreadablePeriod("sometime around then"))
    }

    // MARK: Facts checked in code

    func testACitationCopiesTheDateAndAmountsAndIsCheckedAgainstTheStoredNote() {
        let note = save("paid gas bill 1250 on 3rd")
        let citation = book().citation(note)
        XCTAssertEqual(citation.dateLabel, "Thursday, December 3, 2026")
        XCTAssertEqual(citation.amounts, ["1250"])
        XCTAssertTrue(citation.isFaithful(to: note, locale: TestClock.locale))

        let wrongAmount = NoteCitation(note: note, quote: note.text, dateLabel: citation.dateLabel, amounts: ["1350"])
        XCTAssertFalse(wrongAmount.isFaithful(to: note, locale: TestClock.locale))
        let wrongDate = NoteCitation(note: note, quote: note.text, dateLabel: "Friday, December 4, 2026", amounts: [])
        XCTAssertFalse(wrongDate.isFaithful(to: note, locale: TestClock.locale))
        let reworded = NoteCitation(note: note, quote: "gas bill paid", dateLabel: citation.dateLabel, amounts: [])
        XCTAssertFalse(reworded.isFaithful(to: note, locale: TestClock.locale))
        let dateAsAmount = NoteCitation(note: note, quote: note.text, dateLabel: citation.dateLabel, amounts: ["3"])
        XCTAssertFalse(dateAsAmount.isFaithful(to: note, locale: TestClock.locale), "The 3 is the date's, not an amount")

        // The stored note is what is checked: a citation of a note since changed fails.
        let changed = Note(id: note.id, text: "paid gas bill 1350 on 3rd", savedAt: note.savedAt, savedDay: note.savedDay, about: note.about)
        XCTAssertFalse(citation.isFaithful(to: changed, locale: TestClock.locale))
    }

    func testADateWrittenWithACommaIsNeverAnAmount() {
        let note = save("paid gas bill 1250 on December 3, 2026")
        XCTAssertEqual(note.about, NoteSpan(day: day(2026, 12, 3)))
        XCTAssertEqual(book().citation(note).amounts, ["1250"])
        let other = save("bought rice 5 kg on 3 December, 2025")
        XCTAssertEqual(other.about, NoteSpan(day: day(2025, 12, 3)))
        XCTAssertEqual(book().citation(other).amounts, ["5 kg"])

        let reply = NoteReply.answer(book().find(subject: "gas bill", period: nil), book: book()).text
        XCTAssertEqual(reply, "Last time: Thursday, December 3, 2026\n\"paid gas bill 1250 on December 3, 2026\"\nAmount in the note: 1250")
    }

    func testAFailedCheckFallsBackToTheStoredWordsAndDateAlone() {
        let note = save("bought 3 kg rice on the 3rd")
        // "3 kg" is written outside the date words, so it stands; a bare "3" would not.
        XCTAssertEqual(book().checkedCitation(note).amounts, ["3 kg"])
        let bare = save("bought 3 on the 3rd")
        XCTAssertEqual(book().citation(bare).amounts, ["3"])
        let checked = book().checkedCitation(bare)
        XCTAssertEqual(checked.amounts, [], "A bare 3 beside the 3rd cannot be told from the date, so it is left out")
        XCTAssertEqual(checked.quote, "bought 3 on the 3rd")
        XCTAssertEqual(checked.dateLabel, "Thursday, December 3, 2026")
    }

    func testAmountsAreTheQuantitiesNotTheDatesOrTimes() {
        func amounts(_ text: String) -> [String] {
            NoteAmounts.amounts(in: text, excluding: NoteDateReader.locate(text, today: day(2026, 12, 14)).range)
        }
        XCTAssertEqual(amounts("electricity 212 units last month"), ["212 units"])
        XCTAssertEqual(amounts("paid $40.50 for 5 litres on 2026-12-03"), ["$40.50", "5 litres"])
        XCTAssertEqual(amounts("called at 7pm on the 3rd"), [])
        XCTAssertEqual(amounts("changed the filter 3 days ago"), [])
        XCTAssertEqual(amounts("paid 1,250 on Dec 3, 2026"), ["1,250"])
    }

    // MARK: Deleting

    func testDeleteAsksFirstAndOnlyYesDeletes() throws {
        save("paid gas bill 1250 on 3rd")
        save("bought engine oil")
        let tool = DeleteNoteTool(book: book(), state: state, board: board)
        let result = tool.perform(words: "gas bill")
        XCTAssertTrue(result.offered)
        XCTAssertEqual(result.text, "Delete this note?\nThursday, December 3, 2026 - \"paid gas bill 1250 on 3rd\"")
        XCTAssertEqual(try store.all().count, 2, "Nothing is deleted before Yes")

        let changes = NoteChanges(book: book(), state: state)
        let pending = try XCTUnwrap(state.pending)
        XCTAssertNil(changes.confirm(UUID()), "Another id is not this delete")
        XCTAssertEqual(changes.confirm(pending.id), "Deleted the note dated Thursday, December 3, 2026: \"paid gas bill 1250 on 3rd\".")
        XCTAssertEqual(try store.all().map(\.text), ["bought engine oil"])
        XCTAssertNil(changes.confirm(pending.id), "A delete is carried out once")
    }

    func testCancelDeletesNothing() throws {
        save("paid gas bill 1250 on 3rd")
        _ = DeleteNoteTool(book: book(), state: state, board: board).perform(words: "gas")
        let changes = NoteChanges(book: book(), state: state)
        XCTAssertEqual(changes.cancel(try XCTUnwrap(state.pending).id), "Cancelled. Nothing was changed.")
        XCTAssertEqual(try store.all().count, 1)
    }

    func testDeleteWithSeveralMatchesAsksWhichAndOffersNothing() throws {
        save("paid gas bill 1100", at: TestClock.date(2026, 11, 3, 9))
        save("paid gas bill 1250")
        let result = DeleteNoteTool(book: book(), state: state, board: board).perform(words: "gas bill")
        XCTAssertFalse(result.offered)
        XCTAssertTrue(result.text.hasPrefix("More than one note matches \"gas bill\". Which one?"), result.text)
        XCTAssertNil(state.pending)
    }

    func testDeleteWithNoMatchSaysSo() {
        save("paid gas bill")
        let result = DeleteNoteTool(book: book(), state: state, board: board).perform(words: "water bill")
        XCTAssertEqual(result.text, "I have no note about \"water bill\", so nothing was deleted.")
        XCTAssertFalse(result.offered)
    }

    func testUndoDeletesTheSavedNoteByItsId() throws {
        let note = save("bought engine oil")
        let changes = NoteChanges(book: book(), state: state)
        XCTAssertEqual(changes.undo(note.id), "Undone - the note \"bought engine oil\" is no longer saved.")
        XCTAssertTrue(try store.all().isEmpty)
        XCTAssertEqual(changes.undo(note.id), NoteReply.alreadyGone)
    }
}
