import XCTest
@testable import Aide

/// Counting mail by sender, and clearing it by sender, category and age: always counted and shown
/// first, done only on Yes, to Trash or the archive, with Undo - never deleted for good.
final class MailCleanupWordsTests: XCTestCase {
    func testHisOwnSentenceIsACountThenAClear() {
        let said = "list down 5 senders brands of most numbers of mails from promotion, then delete all mails from myntra in promotion.. etc"
        XCTAssertEqual(MailCleanupWords.request(said),
                       .countThenClear(top: 5, MailCleanupAsk(category: .promotions), .trash,
                                       MailCleanupAsk(from: "myntra", category: .promotions)))
    }

    func testCountsAreRead() {
        XCTAssertEqual(MailCleanupWords.request("top 5 senders in Promotions"), .count(top: 5, MailCleanupAsk(category: .promotions)))
        XCTAssertEqual(MailCleanupWords.request("who sends me most mail this month"),
                       .count(top: 5, MailCleanupAsk(age: .period(.thisMonth))))
        XCTAssertEqual(MailCleanupWords.request("top 3 senders in promotions in my second account"),
                       .count(top: 3, MailCleanupAsk(category: .promotions, account: "second")))
    }

    func testClearsAreRead() {
        XCTAssertEqual(MailCleanupWords.request("trash all Myntra mails in Promotions"),
                       .clear(.trash, MailCleanupAsk(from: "myntra", category: .promotions)))
        XCTAssertEqual(MailCleanupWords.request("archive promotions older than a month"),
                       .clear(.archive, MailCleanupAsk(category: .promotions, age: .olderThan(1, .month))))
        XCTAssertEqual(MailCleanupWords.request("clear social from last year"),
                       .clear(.trash, MailCleanupAsk(category: .social, age: .lastYear)))
        XCTAssertEqual(MailCleanupWords.request("delete all mails from myntra.example in promotions"),
                       .clear(.trash, MailCleanupAsk(from: "myntra.example", category: .promotions)))
        XCTAssertEqual(MailCleanupWords.request("delete all mails"), .clear(.trash, MailCleanupAsk()))
        XCTAssertEqual(MailCleanupWords.request("undo the cleanup"), .undo)
    }

    func testOtherAreasAreLeftAlone() {
        for text in ["delete gym", "delete the gym reminder", "clear todays reminders", "delete that note", "remove eggs from it",
                     "delete all reminders", "remind me to delete old photos sunday", "top 5 news", "what's Rahul's email?",
                     "delete Rahul's email", "show my notes", "what did I miss?", "mails from HDFC this week"] {
            XCTAssertNil(MailCleanupWords.request(text), text)
        }
    }

    func testTheGmailSearchNamesTheCategoryAndLeavesOutHisOwnMail() {
        var query = MailQuery(from: "myntra")
        query.category = .promotions
        query.notFromMe = true
        let q = GmailQuery.q(query)
        XCTAssertTrue(q.contains("category:promotions"), q)
        XCTAssertTrue(q.contains("-from:me"), q)
        XCTAssertTrue(q.contains("from:(myntra)"), q)
    }

    func testABrandIsTheSendingDomain() {
        XCTAssertEqual(MailDesk.brand("offers@e.myntra.example"), "myntra.example")
        XCTAssertEqual(MailDesk.brand("deals@mail.shop.co.in"), "shop.co.in")
        XCTAssertEqual(MailDesk.brand("Friend@Gmail.com"), "friend@gmail.com")
        XCTAssertEqual(MailDesk.brand("news@shop.example"), "shop.example")
    }
}

/// The progress lines a request posted.
private final class SeenLines: @unchecked Sendable {
    private let lock = NSLock()
    private var _lines: [String] = []

    func add(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        _lines.append(line)
    }

    var lines: [String] {
        lock.lock(); defer { lock.unlock() }
        return _lines
    }
}

@MainActor
final class MailCleanupConversationTests: XCTestCase {
    private func world(_ messages: [MemoryMailService.Stored], pageSize: Int = MailLimits.idPageSize,
                       accounts: [MailAccount] = [MailAccount(address: "first@example.com")],
                       waits: WaitLimits = .standard)
        -> (AideSession, MemoryMailService, RequestProgress) {
        let service = MemoryMailService(accounts: accounts, messages: messages, pageSize: pageSize)
        var dependencies = ToolRegistry.Dependencies(reminderStore: FakeReminderStore(), calendar: TestClock.calendar,
                                                     locale: TestClock.locale, now: { TestClock.now })
        dependencies.model = ScriptedModel.call(nil)
        dependencies.mailService = service
        dependencies.waits = waits
        return (AideSession(dependencies: dependencies), service, dependencies.progress)
    }

    private func many(_ prefix: String, _ count: Int, from: String, labels: [String] = ["INBOX", "CATEGORY_PROMOTIONS"],
                      account: String = "first@example.com", minutesAgo: Int = 0) -> [MemoryMailService.Stored] {
        let sender = MailFacts.sender(from)
        return (0..<count).map { index in
            MemoryMailService.Stored(
                message: MailMessage(id: "\(prefix)-\(index)", account: account, fromName: sender.name, fromAddress: sender.address,
                                     subject: "\(prefix) offer \(index)", snippet: "",
                                     date: TestClock.now.addingTimeInterval(-Double(minutesAgo + index + 1) * 60), labels: labels),
                body: "")
        }
    }

    /// A brand picked in one account is counted in every account, even one where its mail is
    /// older than the newest headers read there.
    func testABrandIsCountedInEveryAccount() async {
        let accounts = [MailAccount(address: "first@example.com"), MailAccount(address: "second@example.com")]
        let mail = many("my", 10, from: "Myntra <news@myntra.example>")
            + many("zo", 160, from: "Zomato <promo@zomato.example>", account: "second@example.com")
            + many("my2", 5, from: "Myntra <offers@e.myntra.example>", account: "second@example.com", minutesAgo: 1000)
        let (session, _, _) = world(mail, accounts: accounts)
        let reply = await session.reply(to: "top 5 senders in promotions")
        XCTAssertTrue(reply.text.contains("1. zomato.example (Zomato) - 160"), reply.text)
        XCTAssertTrue(reply.text.contains("2. myntra.example (Myntra) - 15"), reply.text)
        XCTAssertTrue(reply.text.contains("counted 175 in Promotions"), reply.text)
    }

    /// A page whose answer never came may have moved: it is reported as unknown, and Undo puts it
    /// back too.
    func testAPageWithNoAnswerIsUnknownAndUndoCoversIt() async {
        var waits = WaitLimits.standard
        waits.other = .milliseconds(300)
        let (session, service, _) = world(many("my", 2500, from: "Myntra <news@myntra.example>"), waits: waits)
        service.relabelsBeforeHanging = 2
        let offer = await session.reply(to: "trash all myntra mails in promotions")
        let done = await session.answer(offer.confirmation!, yes: true)
        XCTAssertTrue(done.text.hasPrefix("Moved 2,000 of 2,500 to Trash"), done.text)
        XCTAssertTrue(done.text.contains("500 may or may not have moved"), done.text)
        XCTAssertNotNil(done.undoMail)
        XCTAssertEqual(service.trashed.count, 2500, "Gmail made the change; only its answer was lost")

        service.relabelsBeforeHanging = nil
        _ = await session.undoMailCleanup(done.undoMail!)
        XCTAssertTrue(service.trashed.isEmpty, "Undo puts back the page with no answer as well")
    }

    func testCountingPagesThroughEveryMessage() async {
        let (session, _, _) = world(many("my", 7, from: "Myntra <news@myntra.example>") + many("aj", 4, from: "Ajio <a@ajio.example>"),
                                    pageSize: 3)
        let reply = await session.reply(to: "top 5 senders in promotions")
        XCTAssertTrue(reply.text.contains("counted 11 in Promotions"), reply.text)
        XCTAssertTrue(reply.text.contains("1. myntra.example (Myntra) - 7"), reply.text)
        XCTAssertTrue(reply.text.contains("2. ajio.example (Ajio) - 4"), reply.text)
        XCTAssertNil(reply.confirmation)
    }

    func testOnlyYesMovesAndPagesStayWithinGmailsLimit() async {
        let (session, service, progress) = world(many("my", 2500, from: "Myntra <news@myntra.example>"))
        let seen = SeenLines()
        progress.listen { line in
            if let line { seen.add(line) }
        }
        let offer = await session.reply(to: "trash all myntra mails in promotions")
        XCTAssertNotNil(offer.confirmation, offer.text)
        XCTAssertTrue(offer.text.contains("Move 2,500 mails from myntra in Promotions to Trash?"), offer.text)
        XCTAssertEqual(offer.text.components(separatedBy: "\n• ").count - 1, 3, "three sample subjects: \(offer.text)")
        XCTAssertTrue(service.trashed.isEmpty, "Nothing moves before Yes")

        let done = await session.answer(offer.confirmation!, yes: true)
        XCTAssertEqual(done.text.components(separatedBy: "\n")[0], "Moved 2,500 to Trash - recoverable for 30 days.")
        XCTAssertEqual(service.trashed.count, 2500)
        XCTAssertEqual(service.relabels, 3, "1000 ids a call at most")
        XCTAssertTrue(seen.lines.contains("Moving to Trash: 1,000 of 2,500"), seen.lines.joined(separator: " | "))
        XCTAssertNil(progress.last, "The progress line is cleared at the end")
    }

    func testAPageThatFailsIsReportedAndNeverClaimedAsDone() async {
        let (session, service, _) = world(many("my", 2500, from: "Myntra <news@myntra.example>"))
        service.relabelsBeforeFailing = 2
        let offer = await session.reply(to: "trash all myntra mails in promotions")
        let done = await session.answer(offer.confirmation!, yes: true)
        XCTAssertTrue(done.text.hasPrefix("Moved 2,000 of 2,500 to Trash - recoverable for 30 days."), done.text)
        XCTAssertTrue(done.text.contains("500 were not moved."), done.text)
        XCTAssertFalse(done.text.contains("Moved 2,500"), done.text)
        XCTAssertEqual(service.trashed.count, 2000)

        // Undo puts back exactly the ids it touched.
        service.relabelsBeforeFailing = nil
        let undone = await session.reply(to: "undo")
        XCTAssertTrue(undone.text.hasPrefix("Put back 2,000 mails"), undone.text)
        XCTAssertTrue(service.trashed.isEmpty)
        XCTAssertTrue(service.labels("my-0").contains("INBOX"))
    }

    func testCancelMovesNothing() async {
        let (session, service, _) = world(many("my", 5, from: "Myntra <news@myntra.example>"))
        let offer = await session.reply(to: "trash all myntra mails in promotions")
        let answer = await session.answer(offer.confirmation!, yes: false)
        XCTAssertTrue(answer.text.hasPrefix("Nothing moved."), answer.text)
        XCTAssertTrue(service.trashed.isEmpty)
        XCTAssertEqual(service.relabels, 0)
    }

    func testArchiveTakesOnlyInboxMailAndUndoPutsItBack() async {
        let (session, service, _) = world(many("my", 3, from: "Myntra <news@myntra.example>")
                                          + many("gone", 2, from: "Myntra <news@myntra.example>", labels: ["CATEGORY_PROMOTIONS"]))
        let offer = await session.reply(to: "archive all myntra mails in promotions")
        XCTAssertTrue(offer.text.hasPrefix("Archive 3 mails from myntra in Promotions?"), offer.text)
        _ = await session.answer(offer.confirmation!, yes: true)
        XCTAssertFalse(service.labels("my-0").contains("INBOX"))
        XCTAssertTrue(service.trashed.isEmpty, "Archive never trashes")
        _ = await session.reply(to: "undo the cleanup")
        XCTAssertTrue(service.labels("my-0").contains("INBOX"))
        XCTAssertFalse(service.labels("gone-0").contains("INBOX"), "Only the ids it touched come back")
    }

    func testNothingFoundMovesNothing() async {
        let (session, service, _) = world(many("aj", 3, from: "Ajio <a@ajio.example>"))
        let reply = await session.reply(to: "trash all myntra mails in promotions")
        XCTAssertNil(reply.confirmation)
        XCTAssertTrue(reply.text.contains("I found no mail from myntra in Promotions"), reply.text)
        XCTAssertEqual(service.relabels, 0)
    }

    func testUndoWithNothingToUndoSaysSo() async {
        let (session, _, _) = world([])
        let reply = await session.reply(to: "undo the cleanup")
        XCTAssertEqual(reply.text, "There's no mail cleanup to undo.")
    }
}
