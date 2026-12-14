import XCTest
@testable import Aide

/// Text a test gives as what was read from the picture.
struct FixedPictureText: PictureTextReading {
    let reading: String
    func text(in image: Data) async throws -> String { reading }
}

/// A reader that never answers, as a stuck Vision request would.
struct StuckPictureText: PictureTextReading {
    let never = NeverAnswers()
    func text(in image: Data) async throws -> String { await never.wait() }
}

/// Screenshots given to Friday with his words: the box holds them until send, the text read from
/// them is searched in code for a code, an amount and a date, one note is saved with a linked
/// reminder, and it is found, shown and deleted again - every fact checked against what was read
/// or said.
@MainActor
final class PictureNotesTests: XCTestCase {
    static let coupon = """
        9:41
        Uber
        Get 50% off your next 3 rides
        Use code UBER50 at checkout
        Expires 31 Dec
        """
    static let undatedCoupon = """
        Uber
        Use code UBER50 at checkout
        """

    private var notes = MemoryNoteStore()
    private var reminders = FakeReminderStore()
    private var images = NoteImageStore.temporary()
    private var suite = ""
    private let screenshot = DroppedPicture(assetID: nil, data: Data("screenshot".utf8), thumbnail: nil)
    private var today: NoteDay { NoteDay(TestClock.now, calendar: TestClock.calendar) }

    override func setUp() async throws {
        notes = MemoryNoteStore()
        reminders = FakeReminderStore()
        images = NoteImageStore.temporary()
        suite = "PictureNotesTests-\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: images.folder)
    }

    private func session(reading: String = PictureNotesTests.coupon, reader: (any PictureTextReading)? = nil,
                         waits: WaitLimits = .standard, photoStore: any PhotoStore = MemoryPhotoStore()) -> AideSession {
        var dependencies = ToolRegistry.Dependencies(
            reminderStore: reminders,
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            noteStore: notes,
            photoStore: photoStore,
            waits: waits
        )
        dependencies.noteImages = images
        dependencies.pictureReader = reader ?? FixedPictureText(reading: reading)
        return AideSession(dependencies: dependencies)
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> NoteDay {
        NoteDay(year: year, month: month, day: day)!
    }

    // MARK: The box

    func testAPictureWaitsInTheBoxUntilSendAndGoesWithHisWords() async throws {
        let chat = ChatViewModel(session: session(), preferences: Preferences(defaults: UserDefaults(suiteName: suite)!),
                                 speaker: RecordingSpeaker(), inbox: MemoryChatInbox())
        chat.attach([screenshot])
        XCTAssertEqual(chat.attachments.count, 1)
        XCTAssertTrue(chat.messages.isEmpty, "Attaching sends nothing")
        XCTAssertTrue(chat.canSend, "A picture alone can be sent")

        let second = DroppedPicture(assetID: nil, data: Data("second".utf8), thumbnail: nil)
        chat.attach([second])
        chat.removeAttachment(second.id)
        XCTAssertEqual(chat.attachments.map(\.id), [screenshot.id], "The x takes one out")
        XCTAssertTrue(chat.messages.isEmpty)

        chat.draft = "save it and remind me 3 days before expiry"
        await chat.send()
        XCTAssertTrue(chat.attachments.isEmpty, "Sent with his words")
        let owner = try XCTUnwrap(chat.messages.first)
        XCTAssertEqual(owner.role, .owner)
        XCTAssertEqual(owner.text, "save it and remind me 3 days before expiry")
        XCTAssertEqual(owner.photos?.total, 1)
        let reply = try XCTUnwrap(chat.messages.last)
        XCTAssertEqual(reply.pictureNotes.first?.code, "UBER50")
        XCTAssertNotNil(reply.undo)
        XCTAssertEqual(try notes.all().count, 1)
    }

    func testTheActionButtonLeavesPicturesInTheBox() async throws {
        let chat = ChatViewModel(session: session(), preferences: Preferences(defaults: UserDefaults(suiteName: suite)!),
                                 speaker: RecordingSpeaker(), inbox: MemoryChatInbox())
        chat.attach([screenshot])
        _ = await chat.ask("note: the plumber is Ravi")
        XCTAssertEqual(chat.attachments.count, 1, "Still waiting for his own send")
        XCTAssertEqual(try notes.all().map(\.text), ["the plumber is Ravi"])
    }

    func testTheBoxHoldsAtMostTenPictures() {
        let chat = ChatViewModel(session: session(), preferences: Preferences(defaults: UserDefaults(suiteName: suite)!),
                                 speaker: RecordingSpeaker(), inbox: MemoryChatInbox())
        chat.attach((0..<12).map { _ in DroppedPicture(assetID: nil, data: Data([1]), thumbnail: nil) })
        XCTAssertEqual(chat.attachments.count, ChatViewModel.mostAttachments)
    }

    // MARK: Finding the code, amount and date

    func testTheCodeAmountAndExpiryAreFoundInTheText() {
        let facts = PictureNoteFacts.find(picture: Self.coupon, words: "", today: today, dayFirst: false)
        XCTAssertEqual(facts.code, FoundText(text: "UBER50", source: .picture))
        XCTAssertEqual(facts.amount, FoundText(text: "50% off", source: .picture))
        XCTAssertEqual(facts.date, FoundDate(day: day(2026, 12, 31), kind: .expires, phrase: "31 Dec", source: .picture))
    }

    func testDatesAreReadInTheirCommonForms() {
        XCTAssertEqual(PictureNoteFacts.itemDate(in: "expires 31 Dec", source: .picture, today: today, dayFirst: true),
                       FoundDate(day: day(2026, 12, 31), kind: .expires, phrase: "31 Dec", source: .picture))
        XCTAssertEqual(PictureNoteFacts.itemDate(in: "Valid till 31/12/2026", source: .picture, today: today, dayFirst: false),
                       FoundDate(day: day(2026, 12, 31), kind: .validTill, phrase: "31/12/2026", source: .picture))
        XCTAssertEqual(PictureNoteFacts.itemDate(in: "Payment due Jan 5, 2027", source: .picture, today: today, dayFirst: true)?.day,
                       day(2027, 1, 5))
        XCTAssertEqual(PictureNoteFacts.itemDate(in: "Payment due Jan 5, 2027", source: .picture, today: today, dayFirst: true)?.kind,
                       .due)
        // No year: the next one still to come.
        XCTAssertEqual(PictureNoteFacts.itemDate(in: "Use by 10 Jan", source: .picture, today: today, dayFirst: true)?.day,
                       day(2027, 1, 10))
        // 05/06 follows the region; a day over 12 settles it either way.
        XCTAssertEqual(PictureNoteFacts.dates(in: "05/06/2027", today: today, dayFirst: true).first?.day, day(2027, 6, 5))
        XCTAssertEqual(PictureNoteFacts.dates(in: "05/06/2027", today: today, dayFirst: false).first?.day, day(2027, 5, 6))
        XCTAssertEqual(PictureNoteFacts.dates(in: "2026-12-31", today: today, dayFirst: false).first?.day, day(2026, 12, 31))
        // A time is not a date.
        XCTAssertTrue(PictureNoteFacts.dates(in: "9:41 12:30", today: today, dayFirst: true).isEmpty)
    }

    func testTheExpiryWinsOverOtherDatesOnThePicture() {
        let text = "Order placed 01/12/2026\nCoupon code SAVE20\nValid till 31/12/2026"
        let date = PictureNoteFacts.itemDate(in: text, source: .picture, today: today, dayFirst: true)
        XCTAssertEqual(date?.day, day(2026, 12, 31))
        XCTAssertEqual(date?.kind, .validTill)
        XCTAssertEqual(PictureNoteFacts.code(in: text), "SAVE20")
    }

    func testHisWordsFillWhatThePictureLacks() {
        let facts = PictureNoteFacts.find(picture: "Uber\nGet 50% off", words: "the code is UBER50 and it expires on dec 31",
                                          today: today, dayFirst: false)
        XCTAssertEqual(facts.code, FoundText(text: "UBER50", source: .words))
        XCTAssertEqual(facts.date, FoundDate(day: day(2026, 12, 31), kind: .expires, phrase: "dec 31", source: .words))
    }

    func testOrdinaryWordsAfterCodeAreNotACode() {
        XCTAssertNil(PictureNoteFacts.code(in: "Apply the code below at checkout"))
        XCTAssertNil(PictureNoteFacts.code(in: "Thank you for shopping"))
        XCTAssertEqual(PictureNoteFacts.code(in: "Promo code: FRIDAY"), "FRIDAY")
    }

    // MARK: The reminder

    func testTheReminderIsTheExpiryLessTheDaysAskedAtNine() throws {
        let ask = try XCTUnwrap(ReminderAsk.read("save it and remind me 3 days before expiry", today: today, dayFirst: true))
        XCTAssertEqual(ask.daysBefore, 3)
        XCTAssertEqual(ask.hour, 9)
        XCTAssertFalse(ask.timeGiven)
        XCTAssertEqual(ask.moment(for: day(2026, 12, 31), calendar: TestClock.calendar), TestClock.date(2026, 12, 28, 9, 0))
        XCTAssertEqual(ask.whenWords(.expires), "3 days before it expires")

        let evening = try XCTUnwrap(ReminderAsk.read("remind me a week before at 6 pm", today: today, dayFirst: true))
        XCTAssertEqual(evening.daysBefore, 7)
        XCTAssertEqual(evening.moment(for: day(2026, 12, 31), calendar: TestClock.calendar), TestClock.date(2026, 12, 24, 18, 0))

        let onTheDay = try XCTUnwrap(ReminderAsk.read("add a reminder", today: today, dayFirst: true))
        XCTAssertEqual(onTheDay.daysBefore, 0)
        XCTAssertNil(ReminderAsk.read("save it", today: today, dayFirst: true))
    }

    func testSavingMakesOneNoteWithItsPictureAndALinkedReminder() async throws {
        let aide = session()
        let reply = await aide.reply(to: "save it and remind me 3 days before expiry", pictures: [screenshot])

        let note = try XCTUnwrap(try notes.all().first)
        XCTAssertEqual(try notes.all().count, 1)
        XCTAssertEqual(note.text, "Uber coupon")
        let picture = try XCTUnwrap(note.picture)
        XCTAssertEqual(picture.words, "save it and remind me 3 days before expiry")
        XCTAssertEqual(picture.recognisedText, Self.coupon)
        XCTAssertEqual(picture.code, "UBER50")
        XCTAssertEqual(picture.date, day(2026, 12, 31))
        XCTAssertEqual(picture.kind, "coupon")
        XCTAssertEqual(picture.images.count, 1)
        XCTAssertEqual(images.data(picture.images[0]), Data("screenshot".utf8), "Kept in the app's own storage")

        let draft = try XCTUnwrap(reminders.saved.first)
        XCTAssertEqual(reminders.saved.count, 1)
        XCTAssertEqual(draft.due, DueDate(date: TestClock.date(2026, 12, 28, 9, 0), hasTime: true))
        XCTAssertEqual(draft.title, "Uber coupon (code UBER50) - expires Thu, Dec 31")
        XCTAssertTrue(try XCTUnwrap(draft.notes).contains("Belongs to the note \"Uber coupon\" saved in Friday with its picture."))
        XCTAssertEqual(picture.reminder?.id, "new-1", "Linked by its Reminders id")

        XCTAssertTrue(reply.text.hasPrefix("Saved as a note with the picture: Uber coupon."), reply.text)
        XCTAssertTrue(reply.text.contains("Code: UBER50"))
        XCTAssertTrue(reply.text.contains("Expires: Thursday, December 31, 2026 (read from the picture: \"31 Dec\")"))
        XCTAssertTrue(reply.text.contains("Reminder: Monday, December 28, 2026"), reply.text)
        XCTAssertTrue(reply.text.contains("3 days before it expires"))
        XCTAssertEqual(reply.undoNote, note.id)
        let card = try XCTUnwrap(reply.pictureNotes.first)
        XCTAssertEqual(card.code, "UBER50")
        XCTAssertEqual(card.images, picture.images)
        XCTAssertTrue(card.lines.contains { $0.hasPrefix("Reminder Mon, Dec 28") }, "\(card.lines)")
    }

    func testNoDateAsksOneShortQuestionAndTheAnswerSetsTheReminder() async throws {
        let aide = session(reading: Self.undatedCoupon)
        let reply = await aide.reply(to: "save it and remind me 3 days before expiry", pictures: [screenshot])
        XCTAssertTrue(reply.text.hasSuffix("When does it expire? Say the date, like 31 Dec, and I'll set the reminder."), reply.text)
        XCTAssertTrue(reminders.saved.isEmpty, "Nothing guessed")
        XCTAssertEqual(try notes.all().count, 1, "The note is kept while the date is asked")
        XCTAssertTrue(aide.answersWithoutModel("31 Dec"))
        XCTAssertFalse(aide.answersWithoutModel("tell me a joke"), "Not an answer to the question, so not promised without the model")

        let answered = await aide.reply(to: "31 Dec")
        XCTAssertTrue(answered.text.hasPrefix("Uber coupon: expires Thursday, December 31, 2026."), answered.text)
        XCTAssertEqual(reminders.saved.first?.due, DueDate(date: TestClock.date(2026, 12, 28, 9, 0), hasTime: true))
        let note = try XCTUnwrap(try notes.all().first)
        XCTAssertEqual(note.picture?.datePhrase, "31 Dec")
        XCTAssertEqual(note.picture?.dateFrom, .words)
        XCTAssertNotNil(note.picture?.reminder)
    }

    func testAReminderDayAlreadyPastIsNotSet() async throws {
        let aide = session(reading: "Coupon code SAVE20\nExpires 15 Dec")
        let reply = await aide.reply(to: "save it and remind me 3 days before", pictures: [screenshot])
        XCTAssertTrue(reply.text.contains("No reminder was set"), reply.text)
        XCTAssertTrue(reminders.saved.isEmpty)
    }

    // MARK: Never invented

    func testFactsNotInTheTextOrHisWordsAreThrownOut() {
        let made = ItemFacts(code: FoundText(text: "FAKE99", source: .picture),
                             amount: FoundText(text: "$500", source: .picture),
                             date: FoundDate(day: day(2027, 1, 15), kind: .expires, phrase: "15 Jan", source: .picture))
        XCTAssertEqual(PictureNoteFacts.checked(made, picture: Self.coupon, words: "save it", savedDay: today, dayFirst: false), ItemFacts())

        // The words are there but the day is not what they say.
        let shifted = ItemFacts(date: FoundDate(day: day(2026, 12, 30), kind: .expires, phrase: "31 Dec", source: .picture))
        XCTAssertNil(PictureNoteFacts.checked(shifted, picture: Self.coupon, words: "", savedDay: today, dayFirst: false).date)

        // A code he said is checked against his words, not the picture.
        let said = ItemFacts(code: FoundText(text: "UBER50", source: .words))
        XCTAssertNil(PictureNoteFacts.checked(said, picture: Self.coupon, words: "save it", savedDay: today, dayFirst: false).code)

        let real = PictureNoteFacts.find(picture: Self.coupon, words: "", today: today, dayFirst: false)
        XCTAssertEqual(PictureNoteFacts.checked(real, picture: Self.coupon, words: "", savedDay: today, dayFirst: false), real)
    }

    func testAStoredFactThatNoLongerChecksOutIsNotShown() async throws {
        let aide = session()
        _ = await aide.reply(to: "save my Uber coupon", pictures: [screenshot])
        var note = try XCTUnwrap(try notes.all().first)
        var picture = try XCTUnwrap(note.picture)
        picture.code = "FAKE99"
        note = note.with(picture: picture)
        try notes.update(note)

        let shown = await aide.reply(to: "my Uber coupon")
        XCTAssertFalse(shown.text.contains("FAKE99"), shown.text)
        XCTAssertNil(shown.pictureNotes.first?.code)
        XCTAssertFalse(NoteSummary.line(note, locale: TestClock.locale).contains("FAKE99"))
    }

    // MARK: Finding

    func testMyUberCouponBringsItBackWithItsPictureCodeAndReminder() async throws {
        let aide = session()
        _ = await aide.reply(to: "save it and remind me 3 days before expiry", pictures: [screenshot])
        XCTAssertTrue(aide.answersWithoutModel("my Uber coupon"))

        let shown = await aide.reply(to: "my Uber coupon")
        XCTAssertTrue(shown.text.hasPrefix("Here's Uber coupon"), shown.text)
        XCTAssertTrue(shown.text.contains("Code: UBER50"))
        XCTAssertTrue(shown.text.contains("Reminder: Monday, December 28, 2026"), shown.text)
        let card = try XCTUnwrap(shown.pictureNotes.first)
        XCTAssertEqual(card.code, "UBER50")
        XCTAssertEqual(card.images.count, 1)
        XCTAssertNotNil(aide.notePicture(card.images[0]))
    }

    func testCouponsExpiringThisMonth() async throws {
        let aide = session()
        _ = await aide.reply(to: "save it", pictures: [screenshot])
        let thisMonth = await aide.reply(to: "coupons expiring this month")
        XCTAssertEqual(thisMonth.pictureNotes.map(\.title), ["Uber coupon"])

        let nextMonth = await aide.reply(to: "coupons expiring next month")
        XCTAssertTrue(nextMonth.pictureNotes.isEmpty)
        XCTAssertTrue(nextMonth.text.hasPrefix("No saved coupon notes expire in January 2027."), nextMonth.text)
    }

    func testAWordOnlyInTheReceiptTextDoesNotBringItBack() async throws {
        let aide = session(reading: "Coffee House\nThank you for your visit\nTotal $4.50")
        _ = await aide.reply(to: "save my coffee receipt", pictures: [screenshot])
        // ("thank you" alone is now answered in code as a thank-you, so a longer line from the receipt is used.)
        XCTAssertFalse(aide.answersWithoutModel("thank you for your visit"), "Left to the rest of Friday")
        XCTAssertTrue(aide.answersWithoutModel("my coffee receipt"))
    }

    // MARK: Deleting and Undo

    func testDeletingAsksYesThenOffersToDeleteTheLinkedReminder() async throws {
        let aide = session()
        _ = await aide.reply(to: "save it and remind me 3 days before expiry", pictures: [screenshot])
        let name = try XCTUnwrap(try notes.all().first?.picture?.images.first)

        let asking = await aide.reply(to: "delete my Uber coupon")
        XCTAssertTrue(asking.text.hasPrefix("Delete this note and its picture?"), asking.text)
        XCTAssertTrue(asking.text.contains("It has a reminder"))
        let id = try XCTUnwrap(asking.confirmation)
        XCTAssertEqual(try notes.all().count, 1, "Nothing deleted before Yes")

        let answered = await aide.confirmNote(id)
        let deleted = try XCTUnwrap(answered)
        XCTAssertTrue(try notes.all().isEmpty)
        XCTAssertNil(images.data(name), "Its picture goes with it")
        XCTAssertTrue(deleted.text.hasSuffix("Delete that reminder too?"), deleted.text)
        XCTAssertTrue(reminders.deleted.isEmpty, "The reminder waits for its own Yes")

        let reminderYes = await aide.confirm(try XCTUnwrap(deleted.confirmation))
        XCTAssertTrue(reminderYes.hasPrefix("Deleted \"Uber coupon (code UBER50)"), reminderYes)
        XCTAssertEqual(reminders.deleted, ["new-1"])
    }

    func testCancelKeepsTheNote() async throws {
        let aide = session()
        _ = await aide.reply(to: "save it", pictures: [screenshot])
        let asking = await aide.reply(to: "delete my Uber coupon")
        _ = aide.cancel(try XCTUnwrap(asking.confirmation))
        XCTAssertEqual(try notes.all().count, 1)
    }

    func testUndoRemovesTheNoteItsPictureAndItsReminder() async throws {
        let aide = session()
        let saved = await aide.reply(to: "save it and remind me 3 days before expiry", pictures: [screenshot])
        let id = try XCTUnwrap(saved.undoNote)
        let name = try XCTUnwrap(try notes.all().first?.picture?.images.first)
        XCTAssertTrue(aide.noteHasReminder(id))

        let text = await aide.undoPictureNote(id)
        XCTAssertTrue(text.contains("is deleted too"), text)
        XCTAssertTrue(try notes.all().isEmpty)
        XCTAssertNil(images.data(name))
        XCTAssertEqual(reminders.deleted, ["new-1"])
    }

    // MARK: Limits, albums, the copy and the summary

    func testReadingThatNeverFinishesStopsWithAPlainMessage() async throws {
        let aide = session(reader: StuckPictureText(), waits: quickWaits)
        let started = Date()
        let reply = await aide.reply(to: "save my Uber coupon", pictures: [screenshot])
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertTrue(reply.text.contains("I couldn't read the text in the picture (reading it took too long, so I stopped)"), reply.text)
        XCTAssertEqual(try notes.all().first?.text, "Uber coupon", "Saved with his words all the same")
    }

    func testWordsThatNameAnAlbumStillSaveToTheAlbum() async throws {
        let library = MemoryPhotoStore([], albums: [.init(id: "goa", title: "Goa", members: [])])
        let aide = session(photoStore: library)
        let reply = await aide.reply(to: "save it to Goa", pictures: [screenshot])
        XCTAssertEqual(reply.text, "Save this picture to Goa? It will be added to your library too.")
        XCTAssertNotNil(reply.confirmation)
        XCTAssertTrue(try notes.all().isEmpty)
    }

    func testNoWordsAsksNoteOrAlbumAndSaveItMakesTheNote() async throws {
        let aide = session()
        let question = await aide.reply(to: "", pictures: [screenshot])
        XCTAssertEqual(question.text, PictureNoteWords.noteOrAlbum(1))
        let saved = await aide.reply(to: "save it")
        XCTAssertTrue(saved.text.hasPrefix("Saved as a note with the picture"), saved.text)
    }

    func testTheWeeklyCopyCarriesThePictures() async throws {
        let aide = session()
        _ = await aide.reply(to: "save it and remind me 3 days before expiry", pictures: [screenshot])
        let name = try XCTUnwrap(try notes.all().first?.picture?.images.first)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let exporter = NotesExporter(store: notes, images: images, defaults: UserDefaults(suiteName: suite)!, defaultFolder: folder)

        XCTAssertEqual(exporter.export(now: TestClock.now, calendar: TestClock.calendar, locale: TestClock.locale),
                       .exported(count: 1, place: "Files > On My iPhone > Friday"))
        let text = try String(contentsOf: folder.appendingPathComponent(NotesExportText.fileName(for: today)), encoding: .utf8)
        XCTAssertTrue(text.contains("Picture: Friday note pictures/\(name)"), text)
        XCTAssertTrue(text.contains("Code: UBER50"))
        XCTAssertTrue(text.contains("Expires: Thursday, December 31, 2026"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Friday note pictures/\(name)").path))
    }

    // MARK: Card and ID numbers in a picture

    static let cardShot = """
        HDFC BANK
        Millennia Credit Card
        4111 1111 1111 1111
        VALID THRU 08/29
        """

    func testACardNumberIsKeptMaskedAndDocumentsIsOfferedOnce() async throws {
        let aide = session(reading: Self.cardShot)
        let reply = await aide.reply(to: "save this", pictures: [screenshot])
        XCTAssertTrue(reply.text.contains("This looks like a card - save it in Documents instead?"), reply.text)
        XCTAssertNotNil(reply.confirmation, "Yes and Cancel under the offer")
        XCTAssertFalse(reply.text.contains("4111 1111 1111 1111"), reply.text)
        XCTAssertFalse((reply.spoken ?? "").contains("4111"), reply.spoken ?? "")

        let note = try XCTUnwrap(try notes.all().first)
        let picture = try XCTUnwrap(note.picture)
        XCTAssertEqual(picture.heldBack, .card)
        XCTAssertFalse(note.searchableText.contains("4111"), note.searchableText)
        XCTAssertTrue(picture.recognisedText.contains("•••• 1111"), picture.recognisedText)

        let copy = NotesExportText.render(try notes.all(), exportedAt: TestClock.now, calendar: TestClock.calendar, locale: TestClock.locale)
        XCTAssertFalse(copy.contains("4111"), copy)
        XCTAssertFalse(copy.contains("Text in the picture"), copy)
        XCTAssertFalse(copy.contains("Picture: "), copy)
        XCTAssertTrue(copy.contains("left out of this copy: it shows a card number"), copy)
        XCTAssertEqual(NotesExportText.copiedPictures(try notes.all()), [], "The picture of the card is not copied")

        // Cancel keeps the note as it is; the offer is not made again.
        let card = try XCTUnwrap(reply.confirmation)
        let kept = await aide.answer(card, yes: false)
        XCTAssertEqual(kept.text, AideSession.keptAsNote)
        XCTAssertEqual(try notes.all().count, 1)
        let again = await aide.answer(card, yes: true)
        XCTAssertFalse(again.text.contains("Saved"), again.text)
        XCTAssertEqual(try notes.all().count, 1)
    }

    func testYesMovesTheCardIntoDocumentsWithTheFullNumberSealed() async throws {
        let aide = session(reading: Self.cardShot)
        let reply = await aide.reply(to: "save this", pictures: [screenshot])
        let card = try XCTUnwrap(reply.confirmation)
        let moved = await aide.answer(card, yes: true)
        XCTAssertTrue(moved.text.contains("in Documents"), moved.text)
        XCTAssertTrue(moved.text.contains("Face ID"), moved.text)
        XCTAssertFalse(moved.text.contains("4111"), moved.text)
        XCTAssertEqual(moved.documents.count, 1)
        XCTAssertEqual(try notes.all().count, 0, "The note and its picture are gone")

        let vault = aide.dependencies.documentVault
        let document = try XCTUnwrap(try vault.all().first)
        XCTAssertEqual(document.kind, .card)
        XCTAssertFalse(document.readText.contains("4111 1111 1111 1111"), document.readText)
        let secrets = try await vault.reveal(document.id, reason: "test")
        XCTAssertEqual(secrets[FieldKey.cardNumber.rawValue]?.filter(\.isNumber), "4111111111111111")
    }

    func testEachKindOfNumberIsFoundAndMasked() {
        XCTAssertEqual(SensitiveText.found(in: Self.cardShot), .card)
        XCTAssertEqual(SensitiveText.found(in: "Aadhaar\n2345 6789 0124"), .aadhaar)
        XCTAssertEqual(SensitiveText.found(in: "INCOME TAX DEPARTMENT\nABCDE1234F"), .pan)
        XCTAssertEqual(SensitiveText.found(in: "REPUBLIC OF INDIA\nPASSPORT\nPassport No. W7654321"), .passport)
        XCTAssertEqual(SensitiveText.found(in: "SBI\nAccount No: 30112345678"), .bankAccount)
        XCTAssertNil(SensitiveText.found(in: Self.coupon))
        // A code of a passport number's shape is not one without the word.
        XCTAssertNil(SensitiveText.found(in: "Use code W7654321 at checkout"))

        XCTAssertFalse(SensitiveText.redactedForNote("Passport No. W7654321").contains("W7654321"))
        XCTAssertTrue(SensitiveText.redactedForNote("Passport No. W7654321").contains("4321"))
        XCTAssertFalse(SensitiveText.redactedForNote("Account No: 30112345678").contains("30112345678"))
        XCTAssertEqual(SensitiveText.redactedForNote(Self.coupon), Self.coupon, "A coupon is left as it is")
    }

    func testACardNumberMisreadByOneDigitIsStillMaskedAndLeftOut() async throws {
        let misread = Self.cardShot.replacingOccurrences(of: "4111 1111 1111 1111", with: "4111 1111 1111 1112")
        XCTAssertFalse(Luhn.isValid("4111 1111 1111 1112"), "The misread number fails its check")
        let aide = session(reading: misread)
        let reply = await aide.reply(to: "save this", pictures: [screenshot])
        XCTAssertFalse(reply.text.contains("1111 1112"), reply.text)
        let note = try XCTUnwrap(try notes.all().first)
        XCTAssertFalse(note.searchableText.contains("4111"), note.searchableText)
        XCTAssertTrue(note.searchableText.contains("•••• 1112"), note.searchableText)
        let copy = NotesExportText.render(try notes.all(), exportedAt: TestClock.now, calendar: TestClock.calendar, locale: TestClock.locale)
        XCTAssertFalse(copy.contains("4111"), copy)
        XCTAssertEqual(NotesExportText.copiedPictures(try notes.all()), [])
        // Its own words say it is a credit card, so Documents is offered as well.
        XCTAssertTrue(reply.text.contains("This looks like a card"), reply.text)
    }

    func testANumberShapedLikeAnIDWithNoWordsIsMaskedButNotOffered() async throws {
        let aide = session(reading: "Ref 5432 9876 1234\nThanks for visiting")
        let reply = await aide.reply(to: "save this", pictures: [screenshot])
        XCTAssertNil(reply.confirmation, reply.text)
        let note = try XCTUnwrap(try notes.all().first)
        XCTAssertFalse(note.searchableText.contains("5432 9876"), note.searchableText)
        XCTAssertEqual(NotesExportText.copiedPictures(try notes.all()), [])
    }

    func testAnOlderNoteWithANumberInItsTextIsStillLeftOutOfTheCopy() throws {
        let details = PictureNoteDetails(images: ["old.jpg"], words: "save this", recognisedText: Self.cardShot)
        let note = Note(text: "HDFC card", savedAt: TestClock.now, savedDay: today, about: nil, picture: details)
        let copy = NotesExportText.render([note], exportedAt: TestClock.now, calendar: TestClock.calendar, locale: TestClock.locale)
        XCTAssertFalse(copy.contains("4111"), copy)
        XCTAssertEqual(NotesExportText.copiedPictures([note]), [])
    }

    func testTheSummaryCarriesThePictureNoteLastShown() async throws {
        let aide = session()
        _ = await aide.reply(to: "save it", pictures: [screenshot])
        let note = try XCTUnwrap(try notes.all().first)
        let line = NoteSummary.line(note, locale: TestClock.locale)
        XCTAssertTrue(line.contains("\"Uber coupon\""), line)
        XCTAssertTrue(line.contains("code UBER50"), line)
        XCTAssertTrue(line.contains("expires Thursday, December 31, 2026"), line)
    }

    func testPlainNotesAreUnchanged() throws {
        let old = """
            {"notes":[{"id":"6F0C3C49-0F3B-4F7B-9D2B-7E0C0B7E1A11","savedAt":"2026-12-03T14:00:00Z","savedDay":{"day":3,"month":12,"year":2026},"text":"paid the gas bill 1250"}],"version":1}
            """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(old.utf8).write(to: url)
        let stored = try FileNoteStore(url: url).all()
        XCTAssertEqual(stored.map(\.text), ["paid the gas bill 1250"])
        XCTAssertNil(stored.first?.picture, "A note saved before pictures still reads")
        XCTAssertEqual(stored.first?.searchableText, "paid the gas bill 1250")
    }

    func testTheDescriptionIsHisWordsWithoutTheRequest() {
        XCTAssertEqual(PictureNoteDescription.make(words: "save my Uber coupon and remind me 3 days before expiry",
                                                   picture: "", kind: "coupon"), "Uber coupon")
        XCTAssertEqual(PictureNoteDescription.make(words: "save it and remind me 3 days before expiry",
                                                   picture: Self.coupon, kind: "coupon"), "Uber coupon")
        XCTAssertEqual(PictureNoteDescription.make(words: "save this with the info", picture: "", kind: nil), "Picture note")
    }
}
