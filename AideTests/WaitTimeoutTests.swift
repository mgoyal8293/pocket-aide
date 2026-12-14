import XCTest
@testable import Aide

/// Short limits, so a stuck fake is given up on in a fraction of a second.
let quickWaits = WaitLimits(model: .milliseconds(300), other: .milliseconds(300), permission: .milliseconds(300),
                            request: .seconds(30))

/// Holds the continuations of calls that never answer, so they stay suspended (as a callback that
/// never comes would) without being reported as leaked.
final class NeverAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [Any] = []

    func wait<T>() async -> T {
        await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            lock.lock()
            held.append(continuation)
            lock.unlock()
        }
    }
}

/// A photo library whose permission question or change block never calls back. With
/// `appliesFirst`, the change is made before the silence - the change block ran but its answer
/// never came.
final class StuckPhotoStore: PhotoStore, @unchecked Sendable {
    let base: MemoryPhotoStore
    let stuckAccess: Bool
    let stuckApply: Bool
    let appliesFirst: Bool
    /// Answers the change block this long after it was asked, ignoring being stopped, as a slow
    /// block does. Nil: never answers.
    let answersAfter: TimeInterval?
    private let never = NeverAnswers()

    init(_ base: MemoryPhotoStore, stuckAccess: Bool = false, stuckApply: Bool = true, appliesFirst: Bool = false,
         answersAfter: TimeInterval? = nil) {
        self.base = base
        self.stuckAccess = stuckAccess
        self.stuckApply = stuckApply
        self.appliesFirst = appliesFirst
        self.answersAfter = answersAfter
    }

    func access() -> PhotoAccess { base.access() }
    func requestAccess() async -> PhotoAccess {
        if stuckAccess { return await never.wait() }
        return await base.requestAccess()
    }
    func albums() throws -> [PhotoAlbum] { try base.albums() }
    func assets(_ query: PhotoQuery) throws -> [PhotoAsset] { try base.assets(query) }
    func members(of albumID: String, among ids: [String]) throws -> Set<String> { try base.members(of: albumID, among: ids) }
    func apply(_ change: PhotoChange) async throws -> PhotoChangeResult {
        guard stuckApply else { return try await base.apply(change) }
        if let answersAfter {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + answersAfter) { continuation.resume() }
            }
            return try await base.apply(change)
        }
        if appliesFirst { _ = try await base.apply(change) }
        return await never.wait()
    }
    func thumbnail(id: String, side: Double) async -> Data? { await never.wait() }
}

/// The owner's report: a picture given in the chat, "save this with the info", and the screen left
/// on loading with only closing the app to get out. Reproduced against the fake library; the phone
/// itself could not be run.
@MainActor
final class ImageSaveHangTests: XCTestCase {
    private static func library(access: PhotoAccess = .full) -> MemoryPhotoStore {
        MemoryPhotoStore([
            MemoryPhotoStore.Item(id: "p3", created: TestClock.date(2026, 12, 14, 8), kinds: []),
        ], albums: [.init(id: "goa", title: "Goa", members: [])], access: access)
    }

    private func session(_ store: any PhotoStore) -> AideSession {
        AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(),
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            photoStore: store,
            waits: quickWaits
        ))
    }

    private let picture = DroppedPicture(assetID: "p3", data: Data([1]), thumbnail: nil)

    /// The regression test. Before the fix, "save this with the info" was taken for an album name
    /// ("Save this picture to save this with the info?"), and Yes then waited on the change block
    /// with no limit, so a block that never answered left the chat on its spinner for good. Now
    /// that pictures are read on the phone, "with the info" saves a note at once, with no Photos
    /// change to wait on.
    func testSavingAPictureWithTheInfoEndsWithAPlainAnswer() async throws {
        let base = Self.library()
        let aide = session(TimedPhotoStore(base: StuckPhotoStore(base), limits: quickWaits))
        _ = aide.receive([picture])

        let info = await aide.reply(to: "save this with the info")
        XCTAssertTrue(info.text.hasPrefix("Saved as a note with the picture"), info.text)
        XCTAssertFalse(info.text.contains("save this with the info?"), "Not taken for an album name")
        XCTAssertNil(info.confirmation)
        XCTAssertNotNil(info.undoNote)
        XCTAssertTrue(base.changeBlocks.isEmpty)

        _ = aide.receive([picture])
        let ask = await aide.reply(to: "Receipts")
        XCTAssertEqual(ask.text, "Save this picture to Receipts? There is no album called Receipts yet; Yes creates it.")
        let id = try XCTUnwrap(ask.confirmation)

        let started = Date()
        let answered = await aide.confirmPhotos(id)
        let done = try XCTUnwrap(answered)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "Given up on at the limit, not waited on for ever")
        // Nothing is there yet, but a change block cannot be stopped, so the reply does not claim
        // nothing was saved; Photos' late answer will say which.
        XCTAssertTrue(done.text.hasPrefix("Saving the picture is taking too long: Photos hasn't answered and nothing is in Receipts yet."), done.text)
        XCTAssertTrue(done.text.contains("please don't try again until then"))
        XCTAssertNil(done.undoPhotos)
        XCTAssertNil(base.album(titled: "Receipts"))
    }

    /// A block that answers after the limit: the reply at the limit says it is still waiting on
    /// Photos, and Photos' answer is passed on when it comes - here, that it was saved.
    func testABlockThatAnswersLateSaysWhatItDidWhenItAnswers() async throws {
        let base = Self.library()
        let notices = LateNotices()
        var dependencies = ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(),
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            photoStore: StuckPhotoStore(base, answersAfter: 0.8),
            waits: quickWaits
        )
        dependencies.lateNotices = notices
        let aide = AideSession(dependencies: dependencies)
        _ = aide.receive([picture])
        let ask = await aide.reply(to: "Receipts")
        let answered = await aide.confirmPhotos(try XCTUnwrap(ask.confirmation))
        XCTAssertTrue(try XCTUnwrap(answered).text.hasPrefix("Saving the picture is taking too long"))
        XCTAssertTrue(notices.posted.isEmpty, "Photos has not answered yet")

        for _ in 0..<300 where notices.posted.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(notices.posted, ["Photos answered at last: saving the picture finished - they're in Receipts. Undo isn't offered for this one; you can change it in the Photos app."])
        XCTAssertEqual(try XCTUnwrap(base.album(titled: "Receipts")).members, ["p3"])
    }

    func testAShortAlbumNameWithADetailsWordIsStillAName() async {
        XCTAssertEqual(PhotoWords.albumAnswer("Bank details"), "Bank details")
        let aide = session(Self.library())
        _ = aide.receive([picture])
        let ask = await aide.reply(to: "Bank details")
        XCTAssertEqual(ask.text, "Save this picture to Bank details? There is no album called Bank details yet; Yes creates it.")
    }

    /// The change block ran but its answer never came: the library is read back and the reply says
    /// it finished, not that nothing happened.
    func testAChangeBlockThatRanButNeverAnsweredIsReportedAsDone() async throws {
        let base = Self.library()
        let aide = session(TimedPhotoStore(base: StuckPhotoStore(base, appliesFirst: true), limits: quickWaits))
        _ = aide.receive([picture])
        let ask = await aide.reply(to: "save it to Goa")
        let answered = await aide.confirmPhotos(try XCTUnwrap(ask.confirmation))
        let done = try XCTUnwrap(answered)
        XCTAssertTrue(done.text.hasPrefix("Saving the picture took a long time, but Photos shows it finished"), done.text)
        XCTAssertEqual(try XCTUnwrap(base.album(titled: "Goa")).members, ["p3"])
    }

    func testTheWholeSentenceIsNoLongerAnAlbumName() {
        XCTAssertNil(PhotoWords.albumAnswer("save this with the info"))
        XCTAssertNil(PhotoWords.albumAnswer("save this"))
        XCTAssertNil(PhotoWords.albumAnswer("save the information in this image"))
        XCTAssertEqual(PhotoWords.albumAnswer("save it to Receipts with the info"), "Receipts")
        XCTAssertEqual(PhotoWords.albumAnswer("Goa"), "Goa")
        XCTAssertTrue(PhotoWords.isSaveWithoutAlbum("save it"))
        XCTAssertTrue(PhotoWords.isSaveWithoutAlbum("yes"))
        XCTAssertFalse(PhotoWords.isSaveWithoutAlbum("Goa"))
    }

    func testAnAlbumNamedWithTheInfoSavesThePictureAndSaysTheRestCannotBeDone() async {
        let base = Self.library()
        let aide = session(TimedPhotoStore(base: base, limits: quickWaits))
        _ = aide.receive([picture])
        let ask = await aide.reply(to: "save it to Receipts with the info")
        XCTAssertEqual(ask.text, "Save this picture to Receipts? There is no album called Receipts yet; Yes creates it. " + PhotoDesk.alsoAsNote)
        XCTAssertNotNil(ask.confirmation)
    }

    func testASaveWithNoAlbumAsksAgain() async {
        let aide = session(Self.library())
        _ = aide.receive([picture])
        let again = await aide.reply(to: "save it")
        XCTAssertEqual(again.text, "Which album should I save this picture to? Say its name, or a new one.")
        let ask = await aide.reply(to: "Goa")
        XCTAssertEqual(ask.text, "Save this picture to Goa?")
    }

    /// Asked to read a picture with none attached, Friday says at once how to give it one rather
    /// than sending the request to a model that cannot see pictures.
    func testReadingWhatIsInAPictureIsAnsweredAtOnce() async {
        let aide = session(Self.library())
        XCTAssertTrue(aide.answersWithoutModel("read the text in this screenshot"))
        let reply = await aide.reply(to: "read the text in this screenshot")
        XCTAssertEqual(reply.text, PhotoDesk.attachToRead)
    }

    func testAPhotosPermissionQuestionThatIsNeverAnsweredTimesOut() async {
        let base = Self.library(access: .notDetermined)
        let aide = session(TimedPhotoStore(base: StuckPhotoStore(base, stuckAccess: true), limits: quickWaits))
        let reply = await aide.reply(to: "show my albums")
        XCTAssertEqual(reply.text, "The Photos permission question took too long to answer, so nothing was changed. Please try again.")
    }

    func testAThumbnailThatNeverComesGivesUp() async {
        let store = TimedPhotoStore(base: StuckPhotoStore(Self.library()), limits: quickWaits)
        let data = await store.thumbnail(id: "p3", side: 64)
        XCTAssertNil(data)
    }
}

/// A limit on every other kind of wait: the model, Contacts, Reminders and the network, each tried
/// against a fake that never answers; and the shared wait itself.
@MainActor
final class WaitLimitTests: XCTestCase {
    func testTheSharedWaitDoesNotWaitForWorkThatIgnoresBeingStopped() async {
        let never = NeverAnswers()
        let started = Date()
        do {
            let _: Int = try await Wait.run(within: .milliseconds(200)) { await never.wait() }
            XCTFail("should have timed out")
        } catch {
            XCTAssertEqual(error as? WaitError, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    func testAnAnswerInTimeIsReturned() async throws {
        let value = try await Wait.run(within: .seconds(5)) { 42 }
        XCTAssertEqual(value, 42)
    }

    func testAStuckModelCallTimesOut() async {
        let never = NeverAnswers()
        let stuck = ModelCall { _, _, _ in await never.wait() }
        let aide = AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(),
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            waits: quickWaits,
            model: stuck
        ))
        let reply = await aide.reply(to: "sing me a song")
        XCTAssertEqual(reply.text, AideSession.modelTookTooLong)
    }

    /// A tool that did its work and then got stuck inside the model's turn: the limit ends the
    /// turn, and what the tool did is what the owner sees.
    func testAStuckToolInsideAModelTurnKeepsWhatItDid() async {
        let never = NeverAnswers()
        var dependencies = ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(),
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            waits: quickWaits
        )
        let board = dependencies.replyBoard
        dependencies.model = ModelCall { _, _, _ in
            board.post("Saved the note.")
            return await never.wait()
        }
        let reply = await AideSession(dependencies: dependencies).reply(to: "sing me a song")
        XCTAssertEqual(reply.text, "Saved the note.")
    }

    /// A tool that finishes its change after the model's limit: the turn ends on the limit, and the
    /// tool's reply is passed on when it comes.
    func testAToolThatFinishesAfterTheLimitIsPassedOn() async throws {
        let notices = LateNotices()
        var dependencies = ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(),
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            waits: quickWaits
        )
        dependencies.lateNotices = notices
        let board = dependencies.replyBoard
        dependencies.model = ModelCall { _, _, _ in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) { continuation.resume() }
            }
            board.post("Created the reminder \"call mom\".")
            return "Done."
        }
        let aide = AideSession(dependencies: dependencies)
        let reply = await aide.reply(to: "sing me a song")
        XCTAssertEqual(reply.text, AideSession.modelTookTooLong)
        for _ in 0..<300 where notices.posted.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(notices.posted, ["Created the reminder \"call mom\"."])
    }

    func testAModelThatAnswersIsShownAsBefore() async {
        let answering = ModelCall { _, _, _ in "La la la." }
        let aide = AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(),
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            waits: quickWaits,
            model: answering
        ))
        let reply = await aide.reply(to: "sing me a song")
        XCTAssertEqual(reply.text, "La la la.")
    }

    func testAStuckContactsPermissionQuestionTimesOut() async {
        final class StuckContacts: ContactStore, @unchecked Sendable {
            let never = NeverAnswers()
            func access() -> ContactAccess { .notDetermined }
            func requestAccess() async -> ContactAccess { await never.wait() }
            func all() throws -> [SavedContact] { [] }
            func contact(id: String) throws -> SavedContact? { nil }
            func add(_ draft: ContactDraft) throws -> SavedContact { throw ContactStoreError.noAccess }
            func update(_ contact: SavedContact) throws -> SavedContact { throw ContactStoreError.noAccess }
            func delete(id: String) throws {}
        }
        let desk = ContactDesk(store: TimedContactStore(base: StuckContacts(), limits: quickWaits),
                               state: ContactConversationState())
        let problem = await desk.accessProblem()
        XCTAssertEqual(problem?.text, "The Contacts permission question took too long to answer, so nothing was changed. Please try again.")
    }

    func testStuckRemindersCallsTimeOut() async {
        final class StuckReminders: ReminderStore, @unchecked Sendable {
            let never = NeverAnswers()
            func requestAccess() async -> ReminderAccess { await never.wait() }
            func save(_ draft: ReminderDraft) async throws -> ReminderItem { await never.wait() }
            func reminders(matching query: ReminderQuery) async throws -> [ReminderItem] { await never.wait() }
            func reminder(id: String) async throws -> ReminderItem? { await never.wait() }
            func delete(id: String) async throws {}
            func reschedule(id: String, to due: DueDate) async throws {}
        }
        let store = TimedReminderStore(base: StuckReminders(), limits: quickWaits)
        let access = await store.requestAccess()
        XCTAssertEqual(access, .unanswered)
        XCTAssertTrue(ReminderAccessText.reason(access).contains("took too long"))
        do {
            _ = try await store.reminders(matching: ReminderQuery())
            XCTFail("should have timed out")
        } catch {
            XCTAssertEqual(error as? WaitError, .timedOut)
        }
    }

    func testAStuckWebSearchTimesOut() async {
        struct StuckSearch: WebSearching {
            let never = NeverAnswers()
            func search(_ query: String) async throws -> [WebSource] { await never.wait() }
        }
        let tool = WebAnswerTool(search: StuckSearch(), summarizer: NoWebSummary(), limits: quickWaits)
        let answer = await tool.answer("who wrote the theory of relativity")
        XCTAssertEqual(answer.text, WebAnswer.tookTooLong)
    }

    func testAStuckNewsDownloadTimesOut() async {
        struct StuckLoader: NewsLoader {
            let never = NeverAnswers()
            func data(from url: URL) async throws -> Data { await never.wait() }
        }
        let loader = TimedNewsLoader(base: StuckLoader(), limits: quickWaits)
        do {
            _ = try await loader.data(from: URL(string: "https://example.com/feed")!)
            XCTFail("should have timed out")
        } catch {
            XCTAssertEqual(error as? WaitError, .timedOut)
            XCTAssertEqual(NewsDesk.reason(error), "it took too long")
        }
    }
}

/// Cancel: the wait stops at once, the screen is usable, and work that finishes later says so.
@MainActor
final class CancelTests: XCTestCase {
    private var suite = ""

    override func setUp() async throws {
        suite = "CancelTests-\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    func testCancelStopsTheWaitAndALateResultIsHandedOn() async throws {
        let handle = CancelHandle()
        let late = expectation(description: "late result")
        let started = Date()
        let task = Task {
            try await Wait.run(within: .seconds(30), cancel: handle, late: { outcome in
                if case .success(let value) = outcome, value == 7 { late.fulfill() }
            }) {
                // Ignores being stopped, as a system callback does, and answers later.
                await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { continuation.resume(returning: 7) }
                }
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        handle.cancel()
        do {
            _ = try await task.value
            XCTFail("should have been cancelled")
        } catch {
            XCTAssertEqual(error as? WaitError, .cancelled)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.4, "Stopped at once, not when the work ended")
        await fulfillment(of: [late], timeout: 3)
    }

    func testCancelUnderTheSpinnerLeavesTheChatUsable() async throws {
        let base = MemoryPhotoStore([
            MemoryPhotoStore.Item(id: "p3", created: TestClock.date(2026, 12, 14, 8), kinds: []),
        ], albums: [])
        // The change block never answers. Its own limit is a second; the chat's is far off.
        let slow = WaitLimits(model: .seconds(30), other: .seconds(1), permission: .seconds(30), request: .seconds(60))
        let session = AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(),
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            photoStore: TimedPhotoStore(base: StuckPhotoStore(base), limits: slow),
            waits: slow
        ))
        let chat = ChatViewModel(session: session, preferences: Preferences(defaults: UserDefaults(suiteName: suite)!),
                                 speaker: RecordingSpeaker(), inbox: MemoryChatInbox())
        chat.give([DroppedPicture(assetID: "p3", data: Data([1]), thumbnail: nil)])
        chat.draft = "Receipts"
        await chat.send()
        let asking = try XCTUnwrap(chat.messages.last { $0.confirmation != nil })

        let yes = Task { await chat.answer(messageID: asking.id, yes: true) }
        for _ in 0..<100 where !chat.isResponding {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(chat.isResponding, "On the spinner")
        let started = Date()
        chat.cancelWaiting()
        await yes.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.9, "Stopped at once, before the Photos limit")
        XCTAssertFalse(chat.isResponding, "The screen is usable again")
        XCTAssertTrue(chat.messages.contains { $0.text == ChatViewModel.requestCancelled })
        // A change block cannot be stopped, so it runs to its own limit, and what became of it
        // follows in the chat.
        for _ in 0..<300 where !chat.messages.contains(where: { $0.text.hasPrefix("Saving the picture is taking too long") }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(chat.messages.contains { $0.text == ChatViewModel.finishedLate })
        XCTAssertTrue(chat.messages.contains { $0.text.hasPrefix("Saving the picture is taking too long") })
        XCTAssertNil(base.album(titled: "Receipts"))
    }
}
