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
    private let never = NeverAnswers()

    init(_ base: MemoryPhotoStore, stuckAccess: Bool = false, stuckApply: Bool = true, appliesFirst: Bool = false) {
        self.base = base
        self.stuckAccess = stuckAccess
        self.stuckApply = stuckApply
        self.appliesFirst = appliesFirst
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
    /// with no limit, so a block that never answered left the chat on its spinner for good.
    func testSavingAPictureWithTheInfoEndsWithAPlainAnswer() async throws {
        let base = Self.library()
        let aide = session(TimedPhotoStore(base: StuckPhotoStore(base), limits: quickWaits))
        _ = aide.receive([picture])

        let info = await aide.reply(to: "save this with the info")
        XCTAssertTrue(info.text.hasPrefix(PhotoDesk.cannotReadYet), info.text)
        XCTAssertTrue(info.text.hasSuffix("Which album should I save this picture to? Say its name, or a new one."), info.text)
        XCTAssertFalse(info.text.contains("save this with the info?"), "Not taken for an album name")
        XCTAssertNil(info.confirmation)
        XCTAssertTrue(base.changeBlocks.isEmpty)

        let ask = await aide.reply(to: "Receipts")
        XCTAssertEqual(ask.text, "Save this picture to Receipts? Receipts is a new album; Yes makes it.")
        let id = try XCTUnwrap(ask.confirmation)

        let started = Date()
        let answered = await aide.confirmPhotos(id)
        let done = try XCTUnwrap(answered)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "Given up on at the limit, not waited on for ever")
        XCTAssertTrue(done.text.hasPrefix("Saving the picture took too long - nothing was saved."), done.text)
        XCTAssertNil(done.undoPhotos)
        XCTAssertNil(base.album(titled: "Receipts"), "And truly nothing was saved")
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
        XCTAssertEqual(ask.text, "Save this picture to Receipts? Receipts is a new album; Yes makes it. " + PhotoDesk.cannotReadYet)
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

    /// Reading the text in a picture is not something Friday does yet: it says so at once rather
    /// than sending the request to a model that cannot see pictures.
    func testReadingWhatIsInAPictureIsAnsweredAtOnce() async {
        let aide = session(Self.library())
        XCTAssertTrue(aide.answersWithoutModel("read the text in this screenshot"))
        let reply = await aide.reply(to: "read the text in this screenshot")
        XCTAssertTrue(reply.text.hasPrefix(PhotoDesk.cannotReadYet), reply.text)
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
        // The change block never answers, and its own limit is far off: only Cancel ends the wait.
        let slow = WaitLimits(model: .seconds(30), other: .seconds(30), permission: .seconds(30), request: .seconds(60))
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
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertFalse(chat.isResponding, "The screen is usable again")
        XCTAssertTrue(chat.messages.contains { $0.text == ChatViewModel.requestCancelled })
        // What became of the save follows: it was stopped and nothing was saved.
        for _ in 0..<200 where !chat.messages.contains(where: { $0.text.hasPrefix("Saving the picture was cancelled") }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(chat.messages.contains { $0.text == "Saving the picture was cancelled - nothing was saved." })
        XCTAssertNil(base.album(titled: "Receipts"))
    }
}
