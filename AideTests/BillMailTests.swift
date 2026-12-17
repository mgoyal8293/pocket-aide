import XCTest
@testable import Aide

/// Card statements, bills and payment mail read in code, and the reminders they set, update and
/// complete. Made-up mail only.
@MainActor
final class BillMailTests: XCTestCase {
    private var calendar: Calendar { ScenarioWorld.calendar }
    private var now: Date { ScenarioWorld.date("2026-12-15T10:00")! }
    /// A new settings suite for each test.
    private lazy var defaults: UserDefaults = UserDefaults(suiteName: "bills-\(UUID().uuidString)")!

    private func day(_ text: String) -> Date {
        ScenarioWorld.date(text)!
    }

    // MARK: Reading

    func testAStatementGivesItsTotalMinimumDueDateAndLastFour() throws {
        let facts = try XCTUnwrap(BillMailReader.read(
            "Your HDFC Bank Credit Card statement. Statement for card ending 4421. Total amount due ₹12,340. Minimum amount due ₹620. Payment due date 18 Jan 2027.",
            received: now, calendar: calendar))
        XCTAssertEqual(facts.kind, .statement)
        XCTAssertEqual(facts.lastFour, "4421")
        XCTAssertEqual(facts.amount?.shown, "Rs 12,340", "The total, never the minimum")
        XCTAssertEqual(facts.minimum?.shown, "Rs 620")
        XCTAssertEqual(facts.due, day("2027-01-18"))
    }

    func testDueDatesInTheShapesBanksWriteThem() {
        func due(_ text: String) -> Date? {
            BillMailReader.dueDate(text, received: now, calendar: calendar)
        }
        XCTAssertEqual(due("Payment Due Date: 18-Jan-2027"), day("2027-01-18"))
        XCTAssertEqual(due("payment due on 18/01/2027"), day("2027-01-18"), "Day first")
        XCTAssertEqual(due("please pay by Jan 5, 2027"), day("2027-01-05"))
        XCTAssertEqual(due("Total amount due ₹8,200 by 10 Jan."), day("2027-01-10"), "No year: the next 10 Jan")
        XCTAssertNil(due("due 18 Jun 2027"), "Months away from the mail: not read as its due date")
        XCTAssertNil(due("due 31 Feb 2027"), "Not a real day")
        XCTAssertNil(due("Your statement is ready."))
    }

    func testAPaymentMailGivesWhatWasPaid() throws {
        let facts = try XCTUnwrap(BillMailReader.read(
            "Payment received. Thank you for your payment of Rs. 5,000.00 towards your card ending 4421.",
            received: now, calendar: calendar))
        XCTAssertEqual(facts.kind, .payment)
        XCTAssertEqual(facts.amount?.shown, "Rs 5,000.00")
        XCTAssertEqual(facts.amount?.value, Decimal(5000))
        XCTAssertEqual(facts.lastFour, "4421")
        XCTAssertEqual(BillMailReader.kind("₹1,500 has been credited to your card"), .payment)
    }

    func testAnAmountThatDoesNotReadIsLeftOut() {
        XCTAssertNil(BillMailReader.amount("₹1,2"))
        XCTAssertNil(BillMailReader.amount("Rs 0"))
        XCTAssertNil(BillMailReader.totalDue("Rs 500 or Rs 700, whichever is lower"), "Two amounts and no label: not guessed")
        XCTAssertEqual(BillMailReader.amount("INR 1,23,456.50")?.shown, "Rs 1,23,456.50")
    }

    func testAFullCardNumberGivesOnlyItsLastFour() {
        XCTAssertEqual(BillMailReader.lastFour("Card No. 4111 1111 1111 4421 statement"), "4421")
        XCTAssertEqual(BillMailReader.lastFour("card ending 9876"), "9876")
        XCTAssertNil(BillMailReader.lastFour("Your statement is ready."))
    }

    func testTheSenderNamesTheBankOrBiller() {
        func message(_ from: String) -> MailMessage {
            let sender = MailFacts.sender(from)
            return MailMessage(id: "x", account: "first@example.com", fromName: sender.name, fromAddress: sender.address,
                               subject: "", snippet: "", date: now, labels: ["INBOX"])
        }
        XCTAssertEqual(BillSenders.bank(sending: message("HDFC Bank <alerts@hdfcbank.example>"))?.name, "HDFC")
        XCTAssertEqual(BillSenders.bank(sending: message("<statements@aexp.example>"))?.name, "American Express")
        XCTAssertNil(BillSenders.bank(sending: message("Rahul Verma <rahul@example.com>")))
        XCTAssertEqual(BillSenders.biller(sending: message("Airtel <ebill@airtel.example>"))?.kind, .phone)
        let amex = StoredDocument(kind: .card, person: "me", title: "Platinum", fields: ["bank": "Amex"], addedAt: now)
        XCTAssertTrue(BillSenders.card(amex, isFrom: message("American Express <alerts@americanexpress.example>")))
        XCTAssertFalse(BillSenders.card(amex, isFrom: message("HDFC Bank <alerts@hdfcbank.example>")))
    }

    func testHisWordsForBillsAreMailRequests() {
        for text in ["check my bills", "anything about card bills", "any bills in my mail", "did my card bills come",
                     "check bills from my mail", "are my card bills paid"] {
            XCTAssertEqual(MailWords.request(text), .bills, text)
        }
        for text in ["show my bills", "save this in bills", "remind me to pay the bill"] {
            XCTAssertNotEqual(MailWords.request(text), .bills, text)
        }
    }

    /// His words from the phone, and the same question put other ways: bills from mail, never
    /// a missing document. Asking to see a card stays with Documents.
    func testHisUnpaidCardBillQuestionAndItsParaphrasesAreBillsFromMail() {
        for text in ["can you check if any of credit card bill that I have not paid in emails?",
                     "any credit card bill pending?", "did I pay my HDFC card", "unpaid bills in my mail",
                     "which bills are due this week", "check my email for card bills", "have I paid all my cards",
                     "credit card dues pending?", "is my icici card bill paid or not", "which card bill is due this week",
                     "kindly check card bill payment status in gmail", "any unpaid card bills?"] {
            XCTAssertEqual(MailWords.request(text), .bills, text)
        }
        for text in ["show my HDFC card", "what is my Amex card number", "show my hdfc card number",
                     "what's the cvv of my icici card", "hdfc card number", "give me my icici card details",
                     "paid the hdfc bill", "add new card", "remind me to pay credit card bill tomorrow at 9am",
                     "hdfc payment done mail came?", "what's due tomorrow", "show my bills", "water bill for November",
                     "When did we last pay the gas bill?", "last time I paid the electricity bill"] {
            XCTAssertNotEqual(MailWords.request(text), .bills, text)
        }
    }

    func testDocumentsLeaveHisBillQuestionToMailButStillShowACard() throws {
        let vault = try vault()
        let clock = now
        let documents = DocumentDesk(vault: vault, people: DocumentPeople(defaults: defaults), calendar: calendar,
                                     locale: Locale(identifier: "en_IN"), now: { clock })
        XCTAssertNil(documents.direct("can you check if any of credit card bill that I have not paid in emails?"))
        XCTAssertNil(documents.direct("did I pay my HDFC card"))
        let shown = try XCTUnwrap(documents.direct("show my HDFC card"))
        XCTAssertTrue(shown.text.contains("HDFC Regalia"), shown.text)
        XCTAssertFalse(shown.text.contains("4111"), shown.text)
    }

    func testEachCardBillIsListedWithBankLastFourAmountDueAndWhetherPaid() async throws {
        let reminders = store()
        let cards = try vault(cards: [("HDFC Regalia", "4111 1111 1111 4421"), ("HDFC Millennia", "5500 0000 0000 5678")])
        let bills = desk([
            stored("s1", subject: "Your credit card statement is ready",
                   snippet: "Statement for card ending 4421. Total amount due ₹12,340. Payment due date 22 Dec 2026.", minutesAgo: 14400),
            stored("s2", subject: "Your credit card statement is ready",
                   snippet: "Statement for card ending 5678. Total amount due ₹8,200. Payment due date 25 Dec 2026.", minutesAgo: 14000),
            stored("p2", subject: "Payment received", snippet: "We have received your payment of ₹3,000 towards your card ending 5678.",
                   minutesAgo: 600),
        ], vault: cards, reminders: reminders)
        // Read on opening Friday; then he asks.
        _ = await bills.check()
        let reply = await bills.reply()
        XCTAssertTrue(reply.text.contains("HDFC card ending 4421 - Rs 12,340 due 22 Dec: unpaid"), reply.text)
        XCTAssertTrue(reply.text.contains("HDFC card ending 5678 - Rs 8,200 due 25 Dec: part paid - Rs 3,000 paid of Rs 8,200"), reply.text)
        XCTAssertFalse(reply.text.contains("4111"), reply.text)
        XCTAssertFalse(reply.text.contains("5500"), reply.text)
        XCTAssertTrue(reply.spoken?.contains("1 card bill unpaid") == true, reply.spoken ?? "")
    }

    func testDueThisWeekOrTomorrowListsOnlyTheBillsDueThen() async throws {
        let cards = try vault(cards: [("HDFC Regalia", "4111 1111 1111 4421"), ("HDFC Millennia", "5500 0000 0000 5678")])
        let mail = [
            stored("s1", subject: "Your credit card statement is ready",
                   snippet: "Statement for card ending 4421. Total amount due ₹12,340. Payment due date 18 Jan 2027.", minutesAgo: 120),
            stored("s2", subject: "Your credit card statement is ready",
                   snippet: "Statement for card ending 5678. Total amount due ₹8,200. Payment due date 16 Dec 2026.", minutesAgo: 4320),
        ]
        let bills = desk(mail, vault: cards, reminders: store())
        _ = await bills.check()
        let week = await bills.reply(due: BillDesk.askedDue("which bills are due this week", now: now, calendar: calendar))
        XCTAssertTrue(week.text.contains("Card bills due this week:"), week.text)
        XCTAssertTrue(week.text.contains("ending 5678 - Rs 8,200 due 16 Dec: unpaid"), week.text)
        XCTAssertFalse(week.text.contains("due 18 Jan: unpaid"), week.text)
        let tomorrow = await bills.reply(due: BillDesk.askedDue("which card is due tomorrow", now: now, calendar: calendar))
        XCTAssertTrue(tomorrow.text.contains("ending 5678"), tomorrow.text)
        let today = await bills.reply(due: BillDesk.askedDue("which card bill is due today", now: now, calendar: calendar))
        XCTAssertTrue(today.text.contains("No card bill in your mail is due today."), today.text)
        XCTAssertNil(BillDesk.askedDue("any credit card bill pending?", now: now, calendar: calendar))
        XCTAssertNil(BillDesk.askedDue("credit card dues pending?", now: now, calendar: calendar), "Dues owed, no days named")
        let all = await bills.reply()
        XCTAssertTrue(all.text.contains("due 18 Jan: unpaid") && all.text.contains("due 16 Dec: unpaid"), all.text)
    }

    func testNoBillFoundAndNoAccountSignedInAreSaidPlainly() async throws {
        let empty = desk([], vault: try vault(), reminders: store())
        let none = await empty.reply()
        XCTAssertTrue(none.text.contains("No credit card bill found in your mail"), none.text)

        let clock = now
        let signedOut = BillDesk(service: MemoryMailService(accounts: [MailAccount(address: "first@example.com", needsSignIn: true)], messages: []),
                                 vault: try vault(), reminders: store(), ledger: BillLedger(defaults: defaults, now: { clock }),
                                 state: MailConversationState(), calendar: calendar, locale: Locale(identifier: "en_IN"),
                                 now: { clock }, limits: .standard)
        let out = await signedOut.reply()
        XCTAssertTrue(out.text.contains("no mail account is signed in"), out.text)
        XCTAssertTrue(out.text.contains("first@example.com"), out.text)
    }

    // MARK: Reminders from mail

    private func stored(_ id: String, subject: String, snippet: String, minutesAgo: Int,
                        from: String = "HDFC Bank <alerts@hdfcbank.example>") -> MemoryMailService.Stored {
        let sender = MailFacts.sender(from)
        return MemoryMailService.Stored(
            message: MailMessage(id: id, account: "first@example.com", fromName: sender.name, fromAddress: sender.address,
                                 subject: subject, snippet: snippet, date: now.addingTimeInterval(-Double(minutesAgo) * 60),
                                 labels: ["INBOX", "CATEGORY_UPDATES"]),
            body: snippet)
    }

    private func vault(dueDay: String = "22", cards: [(String, String)] = [("HDFC Regalia", "4111 1111 1111 4421")]) throws -> DocumentVault {
        let vault = DocumentVault.temporary()
        for (title, number) in cards {
            try vault.save(StoredDocument(kind: .card, person: "me", title: title, fields: ["bank": "HDFC", "dueDay": dueDay],
                                          addedAt: now), secrets: ["cardNumber": number])
        }
        return vault
    }

    private func desk(_ messages: [MemoryMailService.Stored], vault: DocumentVault, reminders: ScenarioReminderStore,
                      state: MailConversationState = MailConversationState()) -> BillDesk {
        let clock = now
        return BillDesk(service: MemoryMailService(accounts: [MailAccount(address: "first@example.com")], messages: messages),
                        vault: vault, reminders: reminders, ledger: BillLedger(defaults: defaults, now: { clock }), state: state,
                        calendar: calendar, locale: Locale(identifier: "en_IN"), now: { clock }, limits: .standard)
    }

    private func store(_ items: [ReminderItem] = []) -> ScenarioReminderStore {
        ScenarioReminderStore(items: items, access: .granted, writeFails: false)
    }

    func testAStatementThenItsPaymentCompletesTheReminderAndNeverDeletesIt() async throws {
        let reminders = store()
        let bills = desk([
            stored("s1", subject: "Your credit card statement is ready",
                   snippet: "Statement for card ending 4421. Total amount due ₹12,340. Payment due date 22 Dec 2026.", minutesAgo: 14400),
            stored("p1", subject: "Payment received", snippet: "We have received your payment of ₹12,340 towards your card ending 4421.",
                   minutesAgo: 60),
        ], vault: try vault(), reminders: reminders)

        let result = await bills.check()
        XCTAssertEqual(reminders.saved.map(\.title), ["HDFC card ending 4421 - Rs 12,340 due 22 Dec"])
        XCTAssertEqual(reminders.saved.first?.due, DueDate(date: day("2026-12-19T09:00"), hasTime: true), "9 AM three days before")
        XCTAssertEqual(reminders.items.map(\.title), ["HDFC card ending 4421 - Rs 12,340 due 22 Dec - paid Rs 12,340"])
        XCTAssertEqual(reminders.items.first?.isCompleted, true)
        XCTAssertEqual(reminders.deleted, [], "Completed, never deleted")
        XCTAssertEqual(result.lines.filter(\.changed).count, 2, "On opening Friday it acts by itself")

        // Read once: a second check changes nothing.
        let again = await bills.check()
        XCTAssertEqual(again.lines, [])
        XCTAssertEqual(reminders.saved.count, 1)
    }

    func testPartPaymentKeepsTheReminderOpenAndSaysSo() async throws {
        let reminders = store()
        let bills = desk([
            stored("s1", subject: "Your credit card statement is ready",
                   snippet: "Statement for card ending 4421. Total amount due ₹12,340. Payment due date 22 Dec 2026.", minutesAgo: 14400),
            stored("p1", subject: "Payment received", snippet: "We have received your payment of ₹5,000 towards your card ending 4421.",
                   minutesAgo: 60),
        ], vault: try vault(), reminders: reminders)
        let result = await bills.check()
        XCTAssertEqual(reminders.items.first?.isCompleted, false)
        XCTAssertEqual(reminders.items.first?.title, "HDFC card ending 4421 - Rs 12,340 due 22 Dec - part paid Rs 5,000")
        XCTAssertTrue(result.lines.last?.text.contains("less than the amount due") == true, result.lines.last?.text ?? "")
    }

    func testTheDueDayReminderIsUpdatedByTheStatementNotDoubled() async throws {
        let reminders = store()
        let cardVault = try vault()
        let clock = now
        let cards = CardDueReminders(vault: cardVault, reminders: reminders, defaults: defaults, calendar: calendar,
                                     locale: Locale(identifier: "en_IN"), now: { clock })
        let made = await cards.sync()
        XCTAssertEqual(made, ["HDFC Regalia card payment due in 3 days"])

        let bills = desk([stored("s1", subject: "Your credit card statement is ready",
                                 snippet: "Statement for card ending 4421. Total amount due ₹12,340, payment due 22 Dec 2026.",
                                 minutesAgo: 600)], vault: cardVault, reminders: reminders)
        _ = await bills.check()
        XCTAssertEqual(reminders.saved.count, 1, "The statement updated the due-day reminder")
        XCTAssertEqual(reminders.items.map(\.title), ["HDFC card ending 4421 - Rs 12,340 due 22 Dec"])
        let second = await cards.sync()
        XCTAssertEqual(second, [], "The cycle has its reminder")
        XCTAssertEqual(bills.summaryLine(), "1 card bill due this week")
    }

    func testTwoCardsAtOneBankWithNoLastFourAskWhichNeverGuess() async throws {
        let reminders = store()
        let state = MailConversationState()
        let bills = desk([stored("u1", subject: "Your credit card statement",
                                 snippet: "Your statement is ready. Total amount due ₹8,200 by 10 Jan.", minutesAgo: 300)],
                         vault: try vault(cards: [("HDFC Regalia", "4111 1111 1111 1234"), ("HDFC Millennia", "5500 0000 0000 5678")]),
                         reminders: reminders, state: state)
        let reply = await bills.reply()
        XCTAssertTrue(reply.text.contains("Which card is it?"), reply.text)
        XCTAssertEqual(reply.choices.map(\.title), ["HDFC Regalia (ending 1234)", "HDFC Millennia (ending 5678)", "None of these"])
        XCTAssertEqual(reminders.saved.count, 0)

        let picked = await bills.choose(reply.choices[1].id)
        XCTAssertEqual(reminders.saved.map(\.title), ["HDFC card ending 5678 - Rs 8,200 due 10 Jan"])
        XCTAssertTrue(picked?.text.contains("ending 5678") == true, picked?.text ?? "")
        XCTAssertNil(state.billQuestion)
    }

    func testOnlyTheLastFourEverShows() async throws {
        let reminders = store()
        let bills = desk([stored("s1", subject: "Credit card statement 4111 1111 1111 4421",
                                 snippet: "Card No. 4111 1111 1111 4421. Total amount due ₹12,340. Payment due date 18 Jan 2027.",
                                 minutesAgo: 120)], vault: try vault(dueDay: "18"), reminders: reminders)
        let reply = await bills.reply()
        for text in [reply.text, reply.spoken ?? ""] + reply.links.map(\.title) + reminders.saved.map { $0.title + " " + ($0.notes ?? "") } {
            XCTAssertFalse(text.contains("4111"), text)
        }
        XCTAssertEqual(reminders.saved.first?.title, "HDFC card ending 4421 - Rs 12,340 due 18 Jan")
    }

    func testTwoChecksAtOnceCountAPartPaymentOnce() async throws {
        let reminders = store()
        let bills = desk([
            stored("s1", subject: "Your credit card statement is ready",
                   snippet: "Statement for card ending 4421. Total amount due ₹10,000. Payment due date 22 Dec 2026.", minutesAgo: 14400),
            stored("p1", subject: "Payment received", snippet: "We have received your payment of ₹5,000 towards your card ending 4421.",
                   minutesAgo: 60),
        ], vault: try vault(), reminders: reminders)
        // The check on opening Friday and the morning one, overlapping.
        async let first = bills.check()
        async let second = bills.check()
        _ = await (first, second)
        XCTAssertEqual(reminders.saved.count, 1, "One reminder for one bill")
        XCTAssertEqual(reminders.items.map(\.title), ["HDFC card ending 4421 - Rs 10,000 due 22 Dec - part paid Rs 5,000"])
        XCTAssertEqual(reminders.items.first?.isCompleted, false, "Rs 5,000 of Rs 10,000 is not paid, however many checks run")
    }

    func testAskedInTheChatAChangeToAReminderWaitsForYes() async throws {
        let reminders = store([ReminderItem(id: "hdfc", title: "HDFC Regalia card payment due in 3 days",
                                            due: DueDate(date: day("2026-12-19T09:00"), hasTime: true))])
        let state = MailConversationState()
        let bills = desk([stored("s1", subject: "Your credit card statement is ready",
                                 snippet: "Statement for card ending 4421. Total amount due ₹12,340, payment due 22 Dec 2026.",
                                 minutesAgo: 600)], vault: try vault(), reminders: reminders, state: state)
        let reply = await bills.reply()
        let card = try XCTUnwrap(reply.confirmation, reply.text)
        XCTAssertEqual(reminders.items.map(\.title), ["HDFC Regalia card payment due in 3 days"], "Nothing changes before Yes")
        XCTAssertEqual(reminders.renamed, [])

        let done = await bills.answer(card, yes: true)
        XCTAssertTrue(done?.text.contains("reminder updated") == true, done?.text ?? "")
        XCTAssertEqual(reminders.items.map(\.title), ["HDFC card ending 4421 - Rs 12,340 due 22 Dec"])
        XCTAssertEqual(reminders.saved.count, 0)
        XCTAssertNil(state.billChanges)
    }

    func testCancelLeavesTheReminderAndTheMailIsNotOfferedAgain() async throws {
        let reminders = store([ReminderItem(id: "hdfc", title: "HDFC card ending 4421 - Rs 12,340 due 22 Dec",
                                            due: DueDate(date: day("2026-12-19T09:00"), hasTime: true))])
        let bills = desk([stored("p1", subject: "Payment received", snippet: "Thank you for your payment of ₹12,340 towards your card ending 4421.",
                                 minutesAgo: 60)], vault: try vault(), reminders: reminders)
        let reply = await bills.reply()
        let card = try XCTUnwrap(reply.confirmation, reply.text)
        _ = await bills.answer(card, yes: false)
        XCTAssertEqual(reminders.items.first?.isCompleted, false)
        let later = await bills.check()
        XCTAssertEqual(later.lines, [], "Left as he said, even by the check on opening Friday")
        XCTAssertEqual(reminders.items.first?.isCompleted, false)
    }

    func testThePickedDueDaySetsTheReminder() async throws {
        let reminders = store()
        let bills = desk([stored("s1", subject: "Your credit card statement is ready",
                                 snippet: "Statement for card ending 4421. Total amount due ₹12,340.", minutesAgo: 120)],
                         vault: try vault(dueDay: "18"), reminders: reminders)
        let reply = await bills.reply()
        XCTAssertEqual(reply.choices.map(\.title), ["Use the 18th", "Leave it"], reply.text)
        let picked = await bills.choose(reply.choices[0].id)
        XCTAssertEqual(reminders.saved.map(\.title), ["HDFC card ending 4421 - Rs 12,340 due 18 Dec"], picked?.text ?? "")
    }

    func testOldCyclesGoByFridaysClockNotTheWallClock() {
        let entry = BillEntry(key: "card:x", label: "HDFC card ending 4421", isCard: true, cycle: "2026-12", reminderID: "r1",
                              title: "HDFC card ending 4421 - due 22 Dec", due: day("2026-12-22"))
        let december = day("2026-12-15T10:00")
        BillLedger(defaults: defaults, now: { december }).save(entry)
        XCTAssertNotNil(BillLedger(defaults: defaults, now: { december }).entry(key: "card:x", cycle: "2026-12"))
        let later = day("2028-06-01T10:00")
        let ledger = BillLedger(defaults: defaults, now: { later })
        ledger.update { _ in }
        XCTAssertNil(ledger.entry(key: "card:x", cycle: "2026-12"), "A year and more past its clock, the cycle goes")
    }

    func testTheMorningNoticeCarriesTheBillsLine() {
        XCTAssertEqual(MailNotice.body(needYou: 2, bills: "2 card bills due this week, 1 paid"),
                       "Mail summary ready - 2 need you. 2 card bills due this week, 1 paid")
        XCTAssertEqual(MailNotice.body(needYou: 2), "Mail summary ready - 2 need you")
    }
}
