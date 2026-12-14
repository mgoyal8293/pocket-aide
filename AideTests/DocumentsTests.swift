import XCTest
@testable import Aide

/// Records every text the stand-in model is given.
final class ModelInputs: @unchecked Sendable {
    private let lock = NSLock()
    private var _seen: [String] = []

    var seen: [String] { lock.withLock { _seen } }

    func add(_ text: String) {
        lock.withLock { _seen.append(text) }
    }
}

/// A labeler that records what it is shown and answers with a fixed kind.
final class RecordingLabeler: DocumentLabeling, @unchecked Sendable {
    let inputs = ModelInputs()
    let answer: DocumentKind?

    init(answer: DocumentKind? = .other) {
        self.answer = answer
    }

    func kind(fromSafeText text: String) async -> DocumentKind? {
        inputs.add(text)
        return answer
    }
}

/// An item labeler that records what it is shown.
final class RecordingItemLabeler: ItemLabeling, @unchecked Sendable {
    let inputs = ModelInputs()

    func label(_ text: String) async -> String? {
        inputs.add(text)
        return nil
    }
}

/// Documents: numbers found by code in synthetic sample text, nothing kept that was not read or
/// typed, found again with typos, masked until a Face ID reveal of 5 minutes, and never in
/// anything the model is given or anything spoken. Every number here is made up: the card is
/// the well-known test number, the Aadhaar number is built to pass its check digit.
@MainActor
final class DocumentsTests: XCTestCase {
    /// A made-up 12-digit number whose last digit is the Verhoeff check digit, grouped in fours.
    static func aadhaar(_ eleven: String = "23456789012") -> String {
        DocumentFieldFinder.grouped(eleven + String(Verhoeff.checkDigit(for: eleven)))
    }

    static let pan = "ABCPE1234F"
    static let card = "4111 1111 1111 1111"

    private var vault = DocumentVault.temporary()
    private var people = DocumentPeople.temporary(["brother"])

    override func setUp() async throws {
        vault = DocumentVault.temporary()
        people = DocumentPeople.temporary(["brother"])
    }

    override func tearDown() async throws {
        vault.wipe()
    }

    private func makeDesk() -> DocumentDesk {
        DocumentDesk(vault: vault, people: people, calendar: TestClock.calendar, locale: TestClock.locale,
                     now: { TestClock.now })
    }

    @discardableResult
    private func save(_ kind: DocumentKind, person: String = DocumentPeople.me, title: String,
                      plain: [FieldKey: String] = [:], secrets: [FieldKey: String] = [:],
                      expiry: Date? = nil, billDate: Date? = nil, in vault: DocumentVault? = nil) throws -> StoredDocument {
        let target = vault ?? self.vault
        let document = StoredDocument(kind: kind, person: person, title: title,
                                      fields: Dictionary(uniqueKeysWithValues: plain.map { ($0.key.rawValue, $0.value) }),
                                      expiry: expiry, billDate: billDate, addedAt: TestClock.now)
        try target.save(document, secrets: Dictionary(uniqueKeysWithValues: secrets.map { ($0.key.rawValue, $0.value) }))
        return try XCTUnwrap(try target.all().first { $0.id == document.id })
    }

    // MARK: Field finders

    func testTheCheckDigitsAreRight() {
        // Verhoeff's worked example: 236 takes the check digit 3.
        XCTAssertEqual(Verhoeff.checkDigit(for: "236"), 3)
        XCTAssertTrue(Verhoeff.isValid("2363"))
        XCTAssertFalse(Verhoeff.isValid("2364"))
        XCTAssertTrue(Verhoeff.isValid(Self.aadhaar()))
        XCTAssertTrue(Luhn.isValid(Self.card))
        XCTAssertFalse(Luhn.isValid("4111 1111 1111 1112"))
    }

    func testTheFindersReadAnIDCard() {
        let aadhaar = Self.aadhaar()
        let text = """
            GOVERNMENT OF INDIA
            Name: Sample Person
            DOB: 01/02/1990
            \(aadhaar)
            """
        let found = DocumentFieldFinder.find(text: text, words: "")
        XCTAssertEqual(found[.number]?.value, aadhaar)
        XCTAssertEqual(found[.number]?.idType, .aadhaar)
        XCTAssertEqual(found[.number]?.sure, true)
        XCTAssertEqual(found[.name]?.value, "Sample Person")
        XCTAssertEqual(found[.dateOfBirth]?.value, "01/02/1990")
        XCTAssertEqual(DocumentKind.byNumber(found), .aadhaar)

        // Twelve digits without the check digit are asked about, not taken as sure.
        let unsure = DocumentFieldFinder.find(text: "2345 6789 0123", words: "")
        if Verhoeff.isValid("234567890123") {
            XCTAssertEqual(unsure[.number]?.sure, true)
        } else {
            XCTAssertEqual(unsure[.number]?.sure, false)
        }

        let pan = DocumentFieldFinder.find(text: "INCOME TAX DEPARTMENT\nPermanent Account Number\n\(Self.pan)", words: "")
        XCTAssertEqual(pan[.number]?.value, Self.pan)
        XCTAssertEqual(DocumentKind.byNumber(pan), .pan)
    }

    func testTheFindersReadACardABankAccountAPolicyAndABill() {
        let card = DocumentFieldFinder.find(text: "HDFC Bank\n\(Self.card)\nVALID THRU 08/29", words: "cvv 123, statement on 5th, due on the 25th")
        XCTAssertEqual(card[.cardNumber]?.value, Self.card)
        XCTAssertEqual(card[.expiry]?.value, "08/29")
        XCTAssertEqual(card[.cvv]?.value, "123")
        XCTAssertEqual(card[.statementDay]?.value, "5")
        XCTAssertEqual(card[.dueDay]?.value, "25")
        XCTAssertEqual(card[.bank]?.value, "HDFC Bank")
        // A CVV is only ever taken from his own words, never read from a picture.
        XCTAssertNil(DocumentFieldFinder.find(text: "CVV 123", words: "")[.cvv])

        let bank = DocumentFieldFinder.find(text: "State Bank of India\nA/c No: 50100123456788\nIFSC: SBIN0001234", words: "")
        XCTAssertEqual(bank[.accountNumber]?.value, "50100123456788")
        XCTAssertEqual(bank[.ifsc]?.value, "SBIN0001234")
        XCTAssertNil(bank[.cardNumber], "An account number is not a card number")

        let policy = DocumentFieldFinder.find(text: "Star Health\nPolicy No: HLT/2026/00012345\nPremium: Rs. 12,500\nExpiry Date: 31/03/2027", words: "")
        XCTAssertEqual(policy[.policyNumber]?.value, "HLT/2026/00012345")
        XCTAssertEqual(policy[.insurer]?.value, "Star Health")
        XCTAssertEqual(policy[.amount]?.value, "₹12,500")
        XCTAssertEqual(policy[.expiry]?.value, "31/03/2027")

        let bill = DocumentFieldFinder.find(text: "Water Supply\nConsumer No: WB12345\nBill Date: 05/11/2026\nAmount Due: Rs. 1,234.50", words: "")
        XCTAssertEqual(bill[.consumerNumber]?.value, "WB12345")
        XCTAssertEqual(bill[.billDate]?.value, "05/11/2026")
        XCTAssertEqual(bill[.amount]?.value, "₹1,234.50")
        XCTAssertEqual(DocumentIntake.kind(inWords: "Water Supply bill"), .waterBill)
        XCTAssertEqual(DocumentDates.parse("05/11/2026", calendar: TestClock.calendar), TestClock.date(2026, 11, 5))
        XCTAssertEqual(DocumentDates.parse("08/29", calendar: TestClock.calendar), TestClock.date(2029, 8, 31))
    }

    // MARK: Never invent

    func testOnlyFieldsFoundInTheTextOrHisWordsAreKept() throws {
        let checked = DocumentFacts.checked([.number: Self.pan, .name: "Invented Name"],
                                            sources: ["PAN \(Self.pan)", "mine"])
        XCTAssertEqual(checked.kept[.number], Self.pan)
        XCTAssertEqual(checked.dropped, [.name])

        let intake = DocumentIntake(pictures: NoPictureText(), pdfs: NoPDFText(), labeler: NoDocumentLabel(), people: people)
        var draft = DocumentDraft(kind: .pan, kindIsGuess: false, person: DocumentPeople.me, title: "PAN card",
                                  values: [.number: Self.pan, .name: "Somebody Else"], unsure: [],
                                  readText: "Permanent Account Number \(Self.pan)", words: "", files: [], problem: nil, sourceName: nil)
        let (saved, dropped) = try intake.save(draft, into: vault, now: TestClock.now, calendar: TestClock.calendar)
        XCTAssertEqual(dropped, [.name], "A name in neither the text nor his words is left out")
        XCTAssertNil(saved.field(.name))
        XCTAssertEqual(saved.lastFour[FieldKey.number.rawValue], "234F")

        // What he types is his words, so it is kept.
        draft.set(.name, "Sample Person")
        let (typed, none) = try intake.save(draft, into: vault, now: TestClock.now, calendar: TestClock.calendar)
        XCTAssertEqual(none, [])
        XCTAssertEqual(typed.field(.name), "Sample Person")
    }

    func testTheModelOnlyEverSeesTheTextWithEveryDigitHidden() async {
        let labeler = RecordingLabeler(answer: .other)
        let intake = DocumentIntake(pictures: NoPictureText(), pdfs: NoPDFText(), labeler: labeler, people: people)
        let draft = await intake.draft(readText: "Club membership\nMember 9876543210\nRef \(Self.pan) \(Self.aadhaar())", words: "")
        // A PAN is found by code, so the model is not asked at all.
        XCTAssertEqual(draft.kind, .pan)
        XCTAssertTrue(labeler.inputs.seen.isEmpty)

        let unlabelled = await intake.draft(readText: "Club membership\nMember 9876543210\nRenewal 31/12/2027", words: "")
        XCTAssertEqual(unlabelled.kind, .other)
        XCTAssertTrue(unlabelled.kindIsGuess)
        XCTAssertEqual(labeler.inputs.seen.count, 1)
        XCTAssertFalse(labeler.inputs.seen.joined().contains(where: \.isNumber), labeler.inputs.seen.joined())
    }

    // MARK: Finding with typos

    func testDocumentsAreFoundWithTyposPeopleMonthsAndExpiry() throws {
        let aadhaar = try save(.aadhaar, title: "Aadhaar", secrets: [.number: Self.aadhaar()])
        let pan = try save(.pan, person: "brother", title: "PAN card", secrets: [.number: Self.pan])
        let november = try save(.waterBill, title: "Water bill Nov 2026", plain: [.amount: "₹1,234.50"],
                                billDate: TestClock.date(2026, 11, 5))
        try save(.waterBill, title: "Water bill Oct 2026", billDate: TestClock.date(2026, 10, 5))
        let hdfc = try save(.card, title: "HDFC card", plain: [.bank: "HDFC", .expiry: "01/27", .dueDay: "25"],
                            secrets: [.cardNumber: Self.card, .cvv: "123"], expiry: TestClock.date(2027, 1, 31))
        try save(.card, title: "SBI card", plain: [.bank: "SBI", .expiry: "03/27"], expiry: TestClock.date(2027, 3, 31))
        let desk = makeDesk()

        XCTAssertEqual(desk.direct("give me my aadhar details")?.cards.map(\.id), [aadhaar.id])
        XCTAssertEqual(desk.direct("adhaar card")?.cards.map(\.id), [aadhaar.id], "Not every card as well")
        XCTAssertEqual(desk.direct("brothr's pan")?.cards.map(\.id), [pan.id])
        XCTAssertEqual(desk.direct("water bill for November")?.cards.map(\.id), [november.id])
        XCTAssertEqual(desk.direct("wich cards expire next month")?.cards.map(\.id), [hdfc.id])
        XCTAssertEqual(desk.direct("show my hdfc card")?.cards.map(\.id), [hdfc.id])

        // Naming nobody means his own: his brother's PAN is not his.
        let mine = try XCTUnwrap(desk.direct("my pan number"))
        XCTAssertTrue(mine.cards.isEmpty)
        XCTAssertTrue(mine.text.contains("There is one for brother"), mine.text)

        // Not about documents at all.
        XCTAssertNil(desk.direct("frying pan recipe"))
        XCTAssertNil(desk.direct("send a birthday card to mom"))
        XCTAssertNil(desk.direct("when did I last pay the water bill"))
        XCTAssertEqual(FuzzyWords.distance("aadhar", "aadhaar"), 1)
        XCTAssertFalse(FuzzyWords.close("hard", "card"))
    }

    func testFamilyWordsSeveralFoundCardsDueAndExpiryReminders() throws {
        people = DocumentPeople.temporary(["Papa", "Bhaiya"])
        let papa = try save(.aadhaar, person: "Papa", title: "Aadhaar", secrets: [.number: Self.aadhaar()])
        try save(.passport, title: "Passport", secrets: [.number: "K1234567"], expiry: TestClock.date(2026, 8, 10))
        try save(.passport, title: "Passport", secrets: [.number: "W7654321"], expiry: TestClock.date(2036, 7, 1))
        let tomorrow = try save(.card, title: "HDFC Regalia", plain: [.bank: "HDFC", .dueDay: "15"],
                                secrets: [.cardNumber: Self.card])
        try save(.card, title: "ICICI Amazon Pay", plain: [.bank: "ICICI", .dueDay: "5"])
        let desk = makeDesk()

        // "dad" is Papa; a wife nobody is labelled with is still hers, never his own.
        XCTAssertEqual(desk.direct("dad's aadhaar")?.cards.map(\.id), [papa.id])
        let wife = try XCTUnwrap(desk.direct("show wife's passport"))
        XCTAssertTrue(wife.cards.isEmpty)
        XCTAssertTrue(wife.text.hasPrefix("No passport saved for your wife."), wife.text)
        XCTAssertEqual(desk.direct("and his aadhaar", lastPerson: "Papa")?.cards.map(\.id), [papa.id])

        // Two passports: both listed with their expiry, and he is asked which.
        let two = try XCTUnwrap(desk.direct("my passport"))
        XCTAssertEqual(two.cards.count, 2)
        XCTAssertTrue(two.text.contains("expires"), two.text)
        XCTAssertTrue(two.text.hasSuffix("Which one do you mean?"), two.text)

        // Which card is due: by name and last 4 only.
        let due = try XCTUnwrap(desk.cardsDue("which card is due tomorrow"))
        XCTAssertEqual(due.cards.map(\.id), [tomorrow.id])
        XCTAssertTrue(due.text.contains("due tomorrow"), due.text)
        XCTAssertFalse(due.text.contains(Self.card), due.text)
        XCTAssertFalse(due.spoken.contains("1111"), due.spoken)
        XCTAssertNil(desk.cardsDue("show my hdfc card"))

        // Adding is never done in the chat.
        XCTAssertTrue(try XCTUnwrap(desk.direct("scan papa's driving licence")).text.contains("Papa's driving licence"))
        XCTAssertTrue(try XCTUnwrap(desk.direct("add new card")).opensDocuments)

        // An expiry reminder comes from the saved expiry.
        guard case .remind(_, let at, let expiry, _) = desk.expiryReminder("remind me 1 month before my passport expires") else {
            return XCTFail("no reminder")
        }
        XCTAssertEqual(expiry, TestClock.date(2036, 7, 1))
        XCTAssertEqual(at, TestClock.date(2036, 6, 1, 9, 0))
        guard case .cannot = desk.expiryReminder("remind me 2 weeks before papa's licence expires") else {
            return XCTFail("Papa has no licence saved")
        }

        // A PIN is never kept, and is masked wherever it is typed.
        XCTAssertTrue(CardPIN.mentioned("save my sbi card pin 4321"))
        XCTAssertFalse(CardPIN.mentioned("what is the pin code of andheri"))
        XCTAssertFalse(CardPIN.mentioned("remind me to change my atm pin tomorrow at 10"))
        XCTAssertFalse(CardPIN.mentioned("note: debit card pin changed today"))
        XCTAssertFalse(SensitiveText.redacted("my card pin is 4321").contains("4321"))
        XCTAssertFalse(SensitiveText.redacted("my upi pin is 123456").contains("123456"))
        // A postal code is not a PIN: an address stays as written.
        XCTAssertEqual(SensitiveText.redacted("Andheri East, Mumbai PIN 400069"), "Andheri East, Mumbai PIN 400069")
        XCTAssertFalse(SensitiveText.containsSensitive("Mumbai PIN: 400069"))
    }

    // MARK: Masking and the reveal

    func testNumbersAreMaskedUntilARevealThatLastsFiveMinutes() async throws {
        let box = MemorySecretBox()
        vault = DocumentVault.temporary(box: box)
        let aadhaar = Self.aadhaar()
        let document = try save(.aadhaar, title: "Aadhaar", secrets: [.number: aadhaar])

        XCTAssertEqual(SensitiveText.masked("1234 5678 9012"), "•••• •••• 9012")
        XCTAssertEqual(document.shownLines().first?.value, "•••• " + String(aadhaar.suffix(4)))
        let reply = try XCTUnwrap(makeDesk().direct("my aadhaar"))
        XCTAssertFalse(reply.text.contains(aadhaar), reply.text)
        XCTAssertFalse(reply.text.contains(aadhaar.filter(\.isNumber)), reply.text)
        XCTAssertTrue(reply.text.contains("•••• " + String(aadhaar.suffix(4))), reply.text)
        XCTAssertEqual(DocumentShareText.text(document, revealed: nil).contains(aadhaar), false)

        // Face ID every time.
        let secrets = try await vault.reveal(document.id, reason: "test")
        XCTAssertEqual(secrets[FieldKey.number.rawValue], aadhaar)
        _ = try await vault.reveal(document.id, reason: "test")
        XCTAssertEqual(box.opens, 2)
        box.refuse = true
        do {
            _ = try await vault.reveal(document.id, reason: "test")
            XCTFail("A cancelled Face ID shows nothing")
        } catch {
            XCTAssertEqual(error as? SecretBoxError, .cancelled)
        }

        var window = RevealWindow()
        let opened = TestClock.now
        window.open(secrets, at: opened)
        XCTAssertEqual(window.shown(at: opened.addingTimeInterval(299))?[FieldKey.number.rawValue], aadhaar)
        XCTAssertNil(window.shown(at: opened.addingTimeInterval(300)), "Hidden again after 5 minutes")
        XCTAssertEqual(window.remaining(at: opened.addingTimeInterval(60)), 240, accuracy: 0.001)
        XCTAssertTrue(DocumentShareText.text(document, revealed: window.shown(at: opened)).contains(aadhaar))
        window.close()
        XCTAssertNil(window.shown(at: opened))
    }

    func testTheCVVIsNeverShownMaskedOrSharedUnrevealed() throws {
        let card = try save(.card, title: "HDFC card", plain: [.bank: "HDFC"], secrets: [.cardNumber: Self.card, .cvv: "123"])
        XCTAssertEqual(card.lastFour[FieldKey.cvv.rawValue], "")
        XCTAssertTrue(card.shownLines().contains { $0.label == "CVV" && $0.value == SensitiveText.hiddenCVV })
        let shared = DocumentShareText.text(card, revealed: nil)
        XCTAssertFalse(shared.contains("123"), shared)
        XCTAssertFalse(shared.contains("CVV"), shared)
    }

    // MARK: Never to the model, never spoken

    func testSensitiveNumbersNeverReachTheModelTheVoiceOrTheMemory() async throws {
        var dependencies = ToolRegistry.Dependencies(reminderStore: FakeReminderStore(), calendar: TestClock.calendar,
                                                     locale: TestClock.locale, now: { TestClock.now })
        let inputs = ModelInputs()
        dependencies.model = ModelCall { instructions, _, prompt in
            inputs.add(instructions + "\n" + prompt)
            return "OK"
        }
        dependencies.documentVault = vault
        dependencies.documentPeople = people
        let aadhaar = Self.aadhaar()
        try save(.aadhaar, title: "Aadhaar", secrets: [.number: aadhaar])
        try save(.card, title: "HDFC card", plain: [.bank: "HDFC"], secrets: [.cardNumber: Self.card, .cvv: "123"])
        let aide = AideSession(dependencies: dependencies)

        let shown = await aide.reply(to: "give me my aadhar details")
        XCTAssertEqual(shown.documents.count, 1)
        let spoken = try XCTUnwrap(shown.spoken)
        XCTAssertFalse(spoken.contains(where: \.isNumber), spoken)
        XCTAssertFalse(spoken.contains("•"), spoken)

        let card = await aide.reply(to: "show my hdfc card")
        XCTAssertEqual(card.documents.count, 1)
        XCTAssertFalse(card.text.contains(Self.card))
        XCTAssertFalse(card.text.contains("123 "), card.text)

        // A number he types is kept from the model and the web.
        let typed = await aide.reply(to: "what about \(Self.card)")
        XCTAssertEqual(typed.text, AideSession.keptFromModel)
        let searched = await aide.reply(to: "search the web for \(Self.pan)")
        XCTAssertEqual(searched.text, AideSession.keptFromModel)
        XCTAssertTrue(inputs.seen.isEmpty, "None of these reached the model")

        // The next message that does go to the model carries none of it in its instructions.
        _ = await aide.reply(to: "tell me a joke")
        XCTAssertEqual(inputs.seen.count, 1)
        let given = inputs.seen.joined(separator: "\n")
        for secret in [aadhaar, aadhaar.filter(\.isNumber), Self.card, Self.card.filter(\.isNumber), Self.pan, "cvv 123"] {
            XCTAssertFalse(given.lowercased().contains(secret.lowercased()), "\(secret) reached the model")
        }
        XCTAssertFalse(given.contains(String(aadhaar.suffix(4))), "Not even the last 4")

        // The model's own tool tells it only a count.
        let tool = FindDocumentsTool(desk: dependencies.documents, state: DocumentConversationState(), board: ToolReplyBoard())
        let output = tool.perform(kind: "aadhaar", person: nil)
        XCTAssertEqual(FindDocumentsTool.modelLine(output), "1 document shown on screen.")
        XCTAssertFalse(output.spoken.contains(where: \.isNumber))
    }

    /// F-4: a number typed with a picture attached shows masked in the chat, and the text read from
    /// the picture reaches the item labeler with its numbers masked.
    func testANumberTypedWithAPictureIsMaskedInTheChatAndForTheLabeler() async throws {
        let suite = "documents-chat-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        var dependencies = ToolRegistry.Dependencies(reminderStore: FakeReminderStore(), calendar: TestClock.calendar,
                                                     locale: TestClock.locale, now: { TestClock.now })
        let labeler = RecordingItemLabeler()
        dependencies.pictureReader = FixedPictureText(reading: "Member card\n\(Self.card)\nPAN \(Self.pan)")
        dependencies.itemLabeler = labeler
        let speaker = RecordingSpeaker()
        let chat = ChatViewModel(session: AideSession(dependencies: dependencies),
                                 preferences: Preferences(defaults: UserDefaults(suiteName: suite)!),
                                 speaker: speaker, inbox: MemoryChatInbox())
        chat.attach([DroppedPicture(assetID: nil, data: Data("picture".utf8), thumbnail: nil)])
        chat.draft = "keep this \(Self.card) safe"
        await chat.send()

        let owner = try XCTUnwrap(chat.messages.first { $0.role == .owner })
        XCTAssertFalse(owner.text.contains(Self.card), owner.text)
        XCTAssertTrue(owner.text.contains("1111"), "Masked to the last 4, not dropped")
        for seen in labeler.inputs.seen {
            XCTAssertFalse(seen.contains(Self.card), seen)
            XCTAssertFalse(seen.contains(Self.pan), seen)
        }
        for line in speaker.spoken {
            XCTAssertFalse(line.contains(Self.card), line)
        }
    }

    func testDocumentWordsRouteToTheirToolAndAwayFromContactsAndTheWeb() {
        XCTAssertTrue(ToolRouter.domains(for: "show brother's PAN number").contains(.documents))
        XCTAssertFalse(ToolRouter.domains(for: "show brother's PAN number").contains(.contacts))
        XCTAssertNil(ToolRouter.webQuestion(in: "what is the expiry of the passport"))
        XCTAssertFalse(ToolRouter.domains(for: "my amazon gift card").contains(.documents))
        XCTAssertFalse(ToolDomain.all.contains(.documents), "Documents take room only when named")
        // A document word never narrows to documents alone, so it stays an album name for photos.
        XCTAssertGreaterThan(ToolRouter.domains(for: "Bank details").count, 1)
        XCTAssertGreaterThan(ToolRouter.domains(for: "Documents").count, 1)
        XCTAssertEqual(ToolRouter.domains(for: "remind me to renew my passport tomorrow"), [.reminders])
    }

    // MARK: Card reminders

    func testEachCardGetsOneDueReminderPerCycleWithoutItsNumber() async throws {
        let reminders = FakeReminderStore()
        try save(.card, title: "HDFC card", plain: [.bank: "HDFC", .dueDay: "25"], secrets: [.cardNumber: Self.card])
        let suite = "cards-\(UUID().uuidString)"
        let cards = CardDueReminders(vault: vault, reminders: reminders, defaults: UserDefaults(suiteName: suite)!,
                                     calendar: TestClock.calendar, locale: TestClock.locale, now: { TestClock.now })
        let made = await cards.sync()
        XCTAssertEqual(made, ["HDFC card payment due in 3 days"])
        XCTAssertEqual(reminders.saved.first?.due, DueDate(date: TestClock.date(2026, 12, 22, 9, 0), hasTime: true))
        XCTAssertFalse((reminders.saved.first?.notes ?? "").contains("1111"))
        let again = await cards.sync()
        XCTAssertEqual(again, [], "One per card per cycle")
        XCTAssertEqual(reminders.saved.count, 1)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    // MARK: CSV

    func testCSVRowsBecomeDraftsAndEmailPasswordsAndPINsAreSkipped() {
        let aadhaar = Self.aadhaar("34567890123")
        let csv = """
            Type,Whose,Bank,Card number,Expiry,Email,Password,PIN,Number
            Credit card,me,HDFC,\(Self.card),08/29,,,4321,
            Email,me,,,,someone@example.com,hunter2,,
            Gmail account,brother,,,,brother@example.com,,,
            Aadhaar,brother,,,,,,,\(aadhaar)
            """
        let table = try! XCTUnwrap(DocumentCSVImport.table(csv))
        let mapping = DocumentCSVImport.guessMapping(table.headers)
        XCTAssertEqual(mapping[6], .ignore, "A password column is never read")
        XCTAssertEqual(mapping[7], .ignore, "A PIN column is never read")
        let result = DocumentCSVImport.drafts(table, mapping: mapping, defaultKind: nil, people: people.all,
                                              calendar: TestClock.calendar)
        XCTAssertEqual(result.skippedPasswords, 2)
        XCTAssertEqual(result.leftOutColumns, ["Password", "PIN"])
        XCTAssertTrue(result.notes.first?.contains("Passwords app") == true)
        XCTAssertEqual(result.drafts.map(\.kind), [.card, .aadhaar])
        XCTAssertEqual(result.drafts[0].values[.cardNumber], Self.card)
        XCTAssertEqual(result.drafts[1].person, "brother")
        XCTAssertEqual(result.drafts[1].values[.number], aadhaar)
        let everything = result.drafts.map { $0.values.values.joined() + $0.words }.joined()
        XCTAssertFalse(everything.contains("hunter2"))
        XCTAssertFalse(everything.contains("4321"))

        // Saved, each passes the never-invent check against the sheet's own words.
        let intake = DocumentIntake(pictures: NoPictureText(), pdfs: NoPDFText(), labeler: NoDocumentLabel(), people: people)
        for draft in result.drafts {
            XCTAssertEqual(try? intake.save(draft, into: vault, now: TestClock.now, calendar: TestClock.calendar).dropped, [])
        }
        XCTAssertEqual(((try? vault.all()) ?? []).count, 2)
    }
}
