import XCTest
@testable import Aide

/// Reading a contact request, and the check that no field is made up. All synthetic data.
final class ContactWordsTests: XCTestCase {
    private func parse(_ text: String) throws -> ContactParse {
        guard case .save(let parse) = try XCTUnwrap(ContactWords.command(text), text) else {
            XCTFail("Not a save: \(text)")
            return ContactParse()
        }
        return parse
    }

    func testNameNumberAndNoteAreReadFromHisWords() throws {
        let parse = try parse("save Rahul 98765 43210, plumber")
        XCTAssertEqual(parse.name, "Rahul")
        XCTAssertEqual(parse.phones, ["98765 43210"])
        XCTAssertEqual(parse.note, "plumber")
        XCTAssertEqual(parse.company, "")
    }

    func testEmailCompanyAndOtherWordings() throws {
        let full = try parse("save contact Rahul Sharma, rahul@example.com, at Acme Plumbing")
        XCTAssertEqual(full.name, "Rahul Sharma")
        XCTAssertEqual(full.emails, ["rahul@example.com"])
        XCTAssertEqual(full.company, "Acme Plumbing")
        XCTAssertTrue(full.explicit)

        XCTAssertEqual(try parse("save Rahul's number 98765 43210").name, "Rahul")
        XCTAssertEqual(try parse("save 98765 43210 as Rahul").name, "Rahul")
        XCTAssertEqual(try parse("add Rahul +91 98765-43210 to my contacts").phones, ["+91 98765-43210"])
        let withCompany = try parse("save Priya from Acme 555 123 4567")
        XCTAssertEqual(withCompany.name, "Priya")
        XCTAssertEqual(withCompany.company, "Acme")
    }

    func testAnUnclearNameIsLeftToAQuestion() throws {
        XCTAssertNil(try parse("save it 98765 43210").name)
        XCTAssertNil(try parse("save 98765 43210").name)
    }

    func testOtherAreasAreNotTakenForContacts() {
        for text in ["add a medicine", "add Metformin, 60 tablets, 1 morning 1 dinner", "add news from BBC",
                     "save the date", "remind me to call Rahul at 5pm", "who is Bill Gates", "who is the plumber"] {
            if case .save = ContactWords.command(text) { XCTFail(text) }
            if case .ask = ContactWords.command(text) { XCTFail(text) }
        }
    }

    func testAskFindAndFollowUpWordings() {
        XCTAssertEqual(ContactWords.command("What's Rahul's number?"), .ask(query: "Rahul", field: .phone))
        XCTAssertEqual(ContactWords.command("Rahul's email"), .ask(query: "Rahul", field: .email))
        XCTAssertEqual(ContactWords.command("what is the number for the plumber"), .ask(query: "plumber", field: .phone))
        XCTAssertEqual(ContactWords.command("find the plumber"), .find(query: "plumber", explicit: false))
        XCTAssertEqual(ContactWords.command("search contacts for Acme"), .find(query: "Acme", explicit: true))
        XCTAssertEqual(ContactWords.command("who is my dentist"), .find(query: "dentist", explicit: true))
        XCTAssertEqual(ContactWords.command("add his email too: rahul@example.com"), .addDetail(.email, value: "rahul@example.com"))
        XCTAssertEqual(ContactWords.command("add his email too"), .addDetail(.email, value: nil))
        XCTAssertEqual(ContactWords.command("her number is 98765 11111"), .addDetail(.phone, value: "98765 11111"))
    }

    func testTheCheckFindsEveryFieldInHisWordsOrNamesIt() {
        let said = "save Rahul Sharma 98765 43210, rahul@example.com, at Acme, plumber"
        let honest = ContactDraft(name: "Rahul Sharma", phones: ["98765 43210"], emails: ["rahul@example.com"],
                                  company: "Acme", note: "plumber")
        XCTAssertEqual(ContactCheck.unsupported(honest, in: said), [])

        let invented = ContactDraft(name: "Rahul Verma", phones: ["+91 98765 43210", "98765 43211"],
                                    emails: ["rahul@sample.org"], company: "Acme Ltd", note: "electrician")
        XCTAssertEqual(ContactCheck.unsupported(invented, in: said),
                       ["Rahul Verma", "+91 98765 43210", "98765 43211", "rahul@sample.org", "Acme Ltd", "electrician"])
    }

    func testNumbersAreStoredWithoutSpacingAndNothingAdded() {
        XCTAssertEqual(ContactNumber.stored("98765 43210"), "9876543210")
        XCTAssertEqual(ContactNumber.stored("+1 (555) 123-4567"), "+15551234567")
        XCTAssertEqual(ContactNumber.spoken("9876543210"), "9 8 7 6 5, 4 3 2 1 0")
    }
}

/// Contacts inside the running conversation, against a fake store: save at once with a card and
/// Undo, never invent, find by each field, limited and denied access, and follow-ups.
@MainActor
final class ContactConversationTests: XCTestCase {
    private let reminderState = ReminderConversationState()
    private let contactState = ContactConversationState()

    private func session(_ store: MemoryContactStore) -> AideSession {
        AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(),
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            reminderState: reminderState,
            contactStore: store,
            contactState: contactState
        ))
    }

    private static let people = [
        SavedContact(id: "a", givenName: "Asha", familyName: "Kapoor", phones: [ContactPhone("5551234567", label: "mobile")],
                     company: "Sample Clinic", note: "dentist"),
        SavedContact(id: "b", givenName: "Rahul", familyName: "Verma", phones: [ContactPhone("5559876543", label: "home")]),
        SavedContact(id: "c", givenName: "Bina", familyName: "Shah", emails: ["bina@example.com"], company: "Acme"),
    ]

    func testSaveCreatesAtOnceWithEveryFieldOnTheCardAndUndoDeletesIt() async throws {
        let store = MemoryContactStore()
        let aide = session(store)
        XCTAssertTrue(aide.answersWithoutModel("save Rahul 98765 43210, plumber"))

        let reply = await aide.reply(to: "save Rahul 98765 43210, plumber")
        XCTAssertEqual(reply.text, "Saved Rahul to your Contacts.")
        XCTAssertNil(reply.confirmation, "Created at once, no confirm")
        let card = try XCTUnwrap(reply.contacts.first)
        XCTAssertEqual(card.fields, [
            .init(label: "Name", value: "Rahul"),
            .init(label: "Phone (mobile)", value: "98765 43210"),
            .init(label: "Note (job title)", value: "plumber"),
        ])
        XCTAssertEqual(store.everything.map(\.phones), [[ContactPhone("9876543210", label: "mobile")]])
        XCTAssertEqual(store.everything.first?.note, "plumber")
        XCTAssertEqual(reminderState.topic, "contacts")

        let token = try XCTUnwrap(reply.undoContact)
        XCTAssertEqual(aide.undoContact(token), "Undone: Rahul was deleted from your Contacts.")
        XCTAssertEqual(store.deleted, [card.id])
        XCTAssertEqual(store.everything, [])
        XCTAssertEqual(aide.undoContact(token), "That was already undone.")
    }

    func testUndoNeverTouchesAContactFridayDidNotCreate() async {
        let store = MemoryContactStore(Self.people)
        let aide = session(store)
        _ = await aide.reply(to: "what's Rahul's number?")
        XCTAssertEqual(aide.undoContact(UUID()), "That was already undone.")
        XCTAssertEqual(store.deleted, [])
        XCTAssertEqual(store.everything.count, 3)
    }

    func testAFieldNotInHisWordsIsNeverSaved() async throws {
        let store = MemoryContactStore()
        let desk = ContactDesk(store: store, state: contactState)
        // What a model might hand over: a country code added, a name and a note that were never said.
        let parse = ContactParse(name: "Rahul", phones: ["+91 98765 43210", "98765 43210"], emails: [],
                                 company: "Acme", note: "plumber", explicit: true)
        let output = await desk.save(parse, said: "save Rahul 98765 43210")
        let saved = try XCTUnwrap(store.everything.first)
        XCTAssertEqual(saved.phones.map(\.number), ["9876543210"])
        XCTAssertEqual(saved.company, "")
        XCTAssertEqual(saved.note, "")
        XCTAssertTrue(output.text.contains("Left out \"+91 98765 43210\", \"Acme\", \"plumber\": not in what you said."), output.text)

        let invented = await desk.save(ContactParse(name: "Vikram", phones: ["98765 43210"], explicit: true),
                                       said: "save 98765 43210")
        XCTAssertEqual(invented.text, "What name should I save 98765 43210 under?")
        XCTAssertEqual(store.everything.count, 1, "A name he did not say is asked for, not saved")
    }

    func testAMissingNameOrNumberIsAskedInOneShortQuestion() async throws {
        let store = MemoryContactStore()
        let aide = session(store)
        let ask = await aide.reply(to: "save 98765 43210")
        XCTAssertEqual(ask.text, "What name should I save 98765 43210 under?")
        XCTAssertTrue(store.everything.isEmpty)
        let done = await aide.reply(to: "Rahul Sharma")
        XCTAssertEqual(done.text, "Saved Rahul Sharma to your Contacts.")
        XCTAssertEqual(store.everything.first?.familyName, "Sharma")

        let askNumber = await aide.reply(to: "save contact Priya")
        XCTAssertEqual(askNumber.text, "What is Priya's number?")
        let cancelled = await aide.reply(to: "cancel")
        XCTAssertEqual(cancelled.text, "Cancelled. Nothing was saved to Contacts.")
        XCTAssertEqual(store.everything.count, 1)
    }

    func testWhatsHisNumberAnswersWithTheNumberSpokenDigitByDigit() async throws {
        let aide = session(MemoryContactStore(Self.people))
        let reply = await aide.reply(to: "What's Rahul's number?")
        XCTAssertEqual(reply.text, "Rahul Verma's number is 5559876543.")
        XCTAssertEqual(reply.spoken, "Rahul Verma's number is 5 5 5 9 8, 7 6 5 4 3.")
        XCTAssertEqual(reply.contacts.first?.phones.first?.number, "5559876543")
        XCTAssertEqual(SpokenReply.line(for: try XCTUnwrap(reply.spoken)), reply.spoken)
    }

    func testFindByNamePartCompanyAndNote() async {
        let aide = session(MemoryContactStore(Self.people))
        let byPart = await aide.reply(to: "find Rah")
        XCTAssertEqual(byPart.contacts.map(\.name), ["Rahul Verma"])
        let byNote = await aide.reply(to: "find the dentist")
        XCTAssertEqual(byNote.contacts.map(\.name), ["Asha Kapoor"])
        XCTAssertTrue(byNote.text.hasPrefix("1 contact matches \"dentist\":\n• Asha Kapoor - 5551234567 (Sample Clinic, dentist)"), byNote.text)
        let byCompany = await aide.reply(to: "search contacts for Acme")
        XCTAssertEqual(byCompany.contacts.map(\.name), ["Bina Shah"])
        let byFullName = await aide.reply(to: "find contact Asha Kapoor")
        XCTAssertEqual(byFullName.contacts.map(\.name), ["Asha Kapoor"])
        let none = await aide.reply(to: "find contact plumber")
        XCTAssertEqual(none.text, "No contact matches \"plumber\".")
        XCTAssertFalse(aide.answersWithoutModel("find a pharmacy"), "A bare find with no contact match is not taken")
    }

    func testGeneralQuestionsAndNotesAreNotTakenForContacts() async {
        let store = MemoryContactStore(Self.people, access: .notDetermined, grants: .full)
        let aide = session(store)
        XCTAssertNil(ContactWords.command("what is the number of moons of Jupiter"))
        XCTAssertNotNil(ToolRouter.webQuestion(in: "what is the number of moons of Jupiter"))
        XCTAssertNotNil(ToolRouter.webQuestion(in: "when was the first phone call made"))
        XCTAssertFalse(aide.answersWithoutModel("find my keys"))
        XCTAssertEqual(store.accessRequests, 0, "No Contacts alert for a question that is not about contacts")

        // A contact talked about, then a notes request worded with "the": it stays a note.
        XCTAssertNil(ContactWords.command("save the note that the gate code is 4321"))
        XCTAssertNil(ContactWords.command("the number is 98765 43210"))
    }

    func testLimitedAccessSaysWhichContactsItCanSee() async {
        let store = MemoryContactStore(Self.people, access: .limited, shared: ["a"])
        let aide = session(store)
        let none = await aide.reply(to: "find contact Bina")
        XCTAssertTrue(none.text.hasPrefix("No contact matches \"Bina\".\n\nFriday can see only the 1 contact you shared with it: Asha Kapoor. To share more, go to Settings > Privacy & Security > Contacts > Friday"), none.text)

        _ = await aide.reply(to: "save Rahul 98765 43210")
        let found = await aide.reply(to: "find Rahul")
        XCTAssertEqual(found.contacts.map(\.name), ["Rahul"], "A contact Friday saved joins the ones it can see; Rahul Verma stays hidden")
        XCTAssertTrue(found.text.contains("Friday can see only the 2 contacts you shared with it: Asha Kapoor, Rahul."), found.text)
    }

    func testAccessIsAskedOnceAndADenialSaysHowToAllowIt() async {
        let store = MemoryContactStore(access: .notDetermined, grants: .denied)
        let aide = session(store)
        let reply = await aide.reply(to: "save Rahul 98765 43210")
        XCTAssertEqual(reply.text, "Friday isn't allowed to use your contacts. To allow it, go to Settings > Privacy & Security > Contacts > Friday and choose Full Access.")
        XCTAssertEqual(store.accessRequests, 1)
        _ = await aide.reply(to: "find Rahul")
        XCTAssertEqual(store.accessRequests, 1)
        XCTAssertTrue(store.everything.isEmpty)
    }

    func testAddHisEmailTooUsesTheContactLastTalkedAbout() async throws {
        let store = MemoryContactStore()
        let aide = session(store)
        _ = await aide.reply(to: "save Rahul 98765 43210")

        let summary = ConversationSummary.text(reminderState, now: TestClock.now, calendar: TestClock.calendar,
                                               locale: TestClock.locale, contacts: contactState) ?? ""
        XCTAssertTrue(summary.contains("The contact last talked about (\"he\", \"she\", \"his\", \"her\" while the topic is contacts): Rahul."), summary)

        let ask = await aide.reply(to: "add his email too")
        XCTAssertEqual(ask.text, "What is Rahul's email?")
        let added = await aide.reply(to: "rahul@example.com")
        XCTAssertEqual(added.text, "Added an email to Rahul: rahul@example.com.")
        XCTAssertEqual(store.everything.first?.emails, ["rahul@example.com"])
        XCTAssertTrue(added.contacts.first?.fields.contains(.init(label: "Email", value: "rahul@example.com")) ?? false)

        let undone = aide.undoContact(try XCTUnwrap(added.undoContact))
        XCTAssertEqual(undone, "Undone: Rahul is back as it was.")
        XCTAssertEqual(store.everything.first?.emails, [])
        XCTAssertEqual(store.everything.count, 1)
    }

    func testTheSameContactIsNotSavedTwice() async {
        let store = MemoryContactStore()
        let aide = session(store)
        _ = await aide.reply(to: "save Rahul 98765 43210")
        let again = await aide.reply(to: "save Rahul 98765 43210")
        XCTAssertEqual(again.text, "Rahul is already in your Contacts with that number, so nothing was added.")
        XCTAssertNil(again.undoContact)
        XCTAssertEqual(store.everything.count, 1)
    }

    func testContactQuestionsNeverGoToTheWebAndRouteToContactTools() {
        XCTAssertNil(ToolRouter.webQuestion(in: "what is Rahul's phone number"))
        XCTAssertEqual(ToolRouter.domains(for: "what's Rahul's number"), [.contacts])
        XCTAssertFalse(ToolDomain.all.contains(.contacts), "Contacts take room only when named")
        XCTAssertTrue(ToolRouter.namesOtherArea("what is the number of tablets left"))
    }

    func testTheLookupTheNextSliceUsesReturnsNumbers() async {
        let lookup = ContactLookup(store: MemoryContactStore(Self.people))
        let found = await lookup.numbers(for: "Rahul")
        XCTAssertEqual(found.map(\.name), ["Rahul Verma"])
        XCTAssertEqual(found.first?.phones.map(\.number), ["5559876543"])
        let noNumber = await lookup.numbers(for: "Bina")
        XCTAssertEqual(noNumber, [], "A contact with no number is not offered for messaging")
        let search = await lookup.contacts(named: "Bina")
        XCTAssertEqual(search.matches.map(\.id), ["c"])
    }
}
