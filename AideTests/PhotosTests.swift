import XCTest
@testable import Aide

/// Reading a photo request: which photos (date, kind, the last N, album, "those"), and which
/// messages are not photo requests at all. All synthetic.
final class PhotoWordsTests: XCTestCase {
    private let today = NoteDay(year: 2026, month: 12, day: 14)!

    private func command(_ text: String, albums: [String] = [], hasSelection: Bool = false) -> PhotoCommand? {
        PhotoWords.command(text, today: today, firstWeekday: 1, albums: albums, hasSelection: hasSelection)
    }

    func testTheOwnersOwnWordingsAreRead() throws {
        guard case .add(let goa, let target) = try XCTUnwrap(command("put the photos from yesterday into an album called Goa")) else {
            return XCTFail("not an add")
        }
        XCTAssertEqual(target, "Goa")
        XCTAssertEqual(goa.span, NoteSpan(day: NoteDay(year: 2026, month: 12, day: 13)!))
        XCTAssertEqual(goa.when, "yesterday")
        XCTAssertNil(goa.kind)

        guard case .move(let receipts, let to) = try XCTUnwrap(command("Move the last 5 screenshots to Receipts.")) else {
            return XCTFail("not a move")
        }
        XCTAssertEqual(to, "Receipts")
        XCTAssertEqual(receipts.kind, .screenshot)
        XCTAssertEqual(receipts.count, 5)
        XCTAssertNil(receipts.span)

        XCTAssertEqual(command("show my albums"), .listAlbums)
        XCTAssertEqual(command("what albums do I have?"), .listAlbums)
        XCTAssertEqual(command("make a new album called Trip 2026"), .createAlbum("Trip 2026"))
    }

    func testDatesKindsAndAlbumsSelect() throws {
        guard case .show(let videos) = try XCTUnwrap(command("show me the videos from November")) else { return XCTFail() }
        XCTAssertEqual(videos.kind, .video)
        XCTAssertEqual(videos.span, NoteSpan(first: NoteDay(year: 2026, month: 11, day: 1)!, last: NoteDay(year: 2026, month: 11, day: 30)!))
        XCTAssertEqual(videos.when, "in November")

        guard case .show(let selfies) = try XCTUnwrap(command("show selfies from last week")) else { return XCTFail() }
        XCTAssertEqual(selfies.kind, .selfie)
        XCTAssertEqual(selfies.span, NoteSpan(first: NoteDay(year: 2026, month: 12, day: 6)!, last: NoteDay(year: 2026, month: 12, day: 12)!))

        guard case .move(let fromAlbum, let target) = try XCTUnwrap(command("move the screenshots in Trip to Receipts", albums: ["Trip", "Goa"])) else {
            return XCTFail()
        }
        XCTAssertEqual(fromAlbum.album, "Trip")
        XCTAssertEqual(fromAlbum.kind, .screenshot)
        XCTAssertEqual(target, "Receipts")

        guard case .show(let latest) = try XCTUnwrap(command("show the latest selfie")) else { return XCTFail() }
        XCTAssertEqual(latest.count, 1)
        guard case .show(let future) = try XCTUnwrap(command("show photos from tomorrow")) else { return XCTFail() }
        XCTAssertEqual(future.futureWhen, "tomorrow")
    }

    func testThoseNeedPhotosJustTalkedAbout() {
        XCTAssertEqual(command("add those to Family too", hasSelection: true), .add(PhotoRequest(those: true), to: "Family"))
        XCTAssertNil(command("add those to Family too", hasSelection: false))
    }

    func testDeletingIsRecognisedSoItCanBeRefused() {
        XCTAssertEqual(command("delete the screenshots from yesterday"), .delete)
        XCTAssertEqual(command("delete them", hasSelection: true), .delete)
        XCTAssertNil(command("delete the dentist reminder"))
    }

    func testOtherAreasAreNotTakenForPhotos() {
        for text in ["move it to 5pm", "move the dentist reminder to tomorrow", "add milk to the list",
                     "save Rahul 98765 43210 to my contacts", "remind me to print the photos at 5pm",
                     "note: printed the photos", "find the plumber", "move it to tomorrow"] {
            XCTAssertNil(command(text, hasSelection: true), text)
        }
    }

    func testAnAlbumNamedInAnswer() {
        XCTAssertEqual(PhotoWords.albumAnswer("Goa"), "Goa")
        XCTAssertEqual(PhotoWords.albumAnswer("to the Goa album"), "Goa")
        XCTAssertEqual(PhotoWords.albumAnswer("save them to a new album called Diwali"), "Diwali")
        XCTAssertNil(PhotoWords.albumAnswer("yes"))
        XCTAssertNil(PhotoWords.albumAnswer("what's the weather like?"))
        XCTAssertNil(PhotoWords.albumAnswer("tomorrow at 5pm"))
    }

    func testRoutingNamesPhotos() {
        XCTAssertEqual(ToolRouter.domains(for: "move the last 5 screenshots to Receipts"), [.photos])
        XCTAssertTrue(ToolRouter.domains(for: "move the dentist reminder to Friday").contains(.reminders))
        XCTAssertFalse(ToolRouter.domains(for: "move the dentist reminder to Friday").contains(.photos))
        XCTAssertNil(ToolRouter.webQuestion(in: "what is the best photo app"))
        XCTAssertTrue(AskFridayPlan.needsAppFirst("show my albums", remindersUndecided: false, photosUndecided: true))
        XCTAssertFalse(AskFridayPlan.needsAppFirst("show my albums", remindersUndecided: false, photosUndecided: false))
    }
}

/// Photos inside the running conversation, against a fake store: selection, the move rules (no
/// photo ever deleted from the library), one change block per command on Yes, Undo, pictures
/// given in the chat, follow-ups and access.
@MainActor
final class PhotoConversationTests: XCTestCase {
    private func session(_ store: MemoryPhotoStore) -> AideSession {
        AideSession(dependencies: ToolRegistry.Dependencies(
            reminderStore: FakeReminderStore(),
            calendar: TestClock.calendar,
            locale: TestClock.locale,
            now: { TestClock.now },
            photoStore: store
        ))
    }

    private static func item(_ id: String, _ month: Int, _ day: Int, _ hour: Int, _ kinds: Set<PhotoKind> = []) -> MemoryPhotoStore.Item {
        MemoryPhotoStore.Item(id: id, created: TestClock.date(2026, month, day, hour), kinds: kinds)
    }

    /// Monday 14 December 2026 is today; yesterday is the 13th.
    private static func library(access: PhotoAccess = .full, grants: PhotoAccess = .full) -> MemoryPhotoStore {
        MemoryPhotoStore([
            item("s1", 12, 13, 10, [.screenshot]),
            item("p1", 12, 13, 12),
            item("s2", 12, 13, 15, [.screenshot]),
            item("v1", 12, 13, 18, [.video]),
            item("s3", 12, 12, 9, [.screenshot]),
            item("s4", 12, 10, 9, [.screenshot]),
            item("s5", 12, 1, 9, [.screenshot]),
            item("s6", 11, 20, 9, [.screenshot]),
            item("self1", 11, 5, 9, [.selfie]),
            item("p2", 11, 10, 9),
            item("p3", 12, 14, 8),
        ], albums: [
            .init(id: "goa", title: "Goa", members: ["p1"]),
            .init(id: "family", title: "Family", members: ["p2", "self1"]),
            .init(id: "trip", title: "Trip", members: ["s3", "s4"]),
        ], access: access, grants: grants)
    }

    /// Taps Yes on a photo change; fails when it was not one waiting.
    private func confirmed(_ aide: AideSession, _ id: UUID) async throws -> AideReply {
        let reply = await aide.confirmPhotos(id)
        return try XCTUnwrap(reply)
    }

    /// Taps Undo under a photo reply.
    private func undone(_ aide: AideSession, _ reply: AideReply) async throws -> String {
        let token = try XCTUnwrap(reply.undoPhotos)
        return await aide.undoPhotos(token)
    }

    private func ids(_ reply: AideReply) -> [String] {
        reply.photos?.thumbs.compactMap(\.assetID) ?? []
    }

    // MARK: Selecting

    func testSelectionByDateKindAndLastN() async {
        let store = Self.library()
        let aide = session(store)
        XCTAssertTrue(aide.answersWithoutModel("show screenshots from yesterday"))

        let yesterday = await aide.reply(to: "show screenshots from yesterday")
        XCTAssertEqual(yesterday.text, "Found 2 screenshots taken yesterday.")
        XCTAssertEqual(ids(yesterday), ["s2", "s1"], "Newest first, only yesterday's screenshots")
        XCTAssertNil(yesterday.confirmation, "Showing changes nothing")

        let lastThree = await aide.reply(to: "show the last 3 screenshots")
        XCTAssertEqual(ids(lastThree), ["s2", "s1", "s3"])
        XCTAssertEqual(lastThree.text, "Found the last 3 screenshots.")

        let november = await aide.reply(to: "show the photos from November")
        XCTAssertEqual(Set(ids(november)), ["s6", "self1", "p2"])
        XCTAssertEqual(november.text, "Found 3 photos taken in November.")

        let videos = await aide.reply(to: "show the videos in Goa")
        XCTAssertEqual(videos.text, "No videos in Goa.")

        let selfies = await aide.reply(to: "show my selfies")
        XCTAssertEqual(ids(selfies), ["self1"])
        XCTAssertTrue(store.changeBlocks.isEmpty)
    }

    func testAlbumsAreListedAndTheCountShown() async {
        let aide = session(Self.library())
        let reply = await aide.reply(to: "show my albums")
        XCTAssertEqual(reply.text, "You have 3 albums:\n• Family - 2 items\n• Goa - 1 item\n• Trip - 2 items")
    }

    // MARK: Confirm and one change block

    func testAnAddWaitsForYesAndIsOneChangeBlock() async throws {
        let store = Self.library()
        let aide = session(store)
        let ask = await aide.reply(to: "put the photos from yesterday into an album called Goa")
        XCTAssertEqual(ask.text, "Add 4 photos taken yesterday to Goa? 1 of them is already there. They stay where they are too; nothing is deleted.")
        XCTAssertEqual(ids(ask), ["v1", "s2", "p1", "s1"], "The strip shows what will be added")
        let id = try XCTUnwrap(ask.confirmation)
        XCTAssertTrue(store.changeBlocks.isEmpty, "Nothing changes before Yes")

        let done = try await confirmed(aide, id)
        XCTAssertEqual(done.text, "Added 4 photos taken yesterday to Goa.")
        XCTAssertNotNil(done.undoPhotos)
        XCTAssertEqual(store.changeBlocks.count, 1, "One change block for the whole command")
        XCTAssertEqual(store.changeBlocks[0].add, ["v1", "s2", "s1"], "Only photos not already there")
        XCTAssertEqual(Set(try XCTUnwrap(store.album(titled: "Goa")).members), ["p1", "v1", "s2", "s1"])

        let again = await aide.confirmPhotos(id)
        XCTAssertNil(again, "A Yes is used once")
        XCTAssertEqual(store.changeBlocks.count, 1)
    }

    func testCancelChangesNothing() async throws {
        let store = Self.library()
        let aide = session(store)
        let ask = await aide.reply(to: "move the last 5 screenshots to Receipts")
        let id = try XCTUnwrap(ask.confirmation)
        XCTAssertEqual(aide.cancel(id), "Cancelled. Nothing was changed in Photos.")
        XCTAssertTrue(store.changeBlocks.isEmpty)
        XCTAssertNil(store.album(titled: "Receipts"))
    }

    // MARK: Move rules

    func testAMoveFromAUserAlbumTakesThemOutOfItAndDeletesNothing() async throws {
        let store = Self.library()
        let aide = session(store)
        let ask = await aide.reply(to: "move the screenshots in Trip to Receipts")
        XCTAssertEqual(ask.text, "Move 2 screenshots out of Trip and into Receipts? There is no album called Receipts yet; Yes creates it. They stay in your library; nothing is deleted.")
        let done = try await confirmed(aide, try XCTUnwrap(ask.confirmation))
        XCTAssertEqual(done.text, "Moved 2 screenshots to Receipts. They're out of Trip but still in your library.")

        XCTAssertEqual(store.changeBlocks.count, 1)
        XCTAssertEqual(store.changeBlocks[0].createAlbum, "Receipts")
        XCTAssertEqual(store.changeBlocks[0].removeFrom, "trip")
        XCTAssertEqual(Set(try XCTUnwrap(store.album(titled: "Receipts")).members), ["s3", "s4"])
        XCTAssertEqual(try XCTUnwrap(store.album(titled: "Trip")).members, [])
        XCTAssertEqual(store.items.count, 11, "No photo left the library")
    }

    func testAMoveOfPhotosNotPickedFromAnAlbumOnlyAdds() async throws {
        let store = Self.library()
        let aide = session(store)
        let ask = await aide.reply(to: "move the last 5 screenshots to Receipts")
        XCTAssertEqual(ask.text, "Add the last 5 screenshots to Receipts? There is no album called Receipts yet; Yes creates it. They stay where they are too; nothing is deleted.")
        _ = try await confirmed(aide, try XCTUnwrap(ask.confirmation))
        XCTAssertNil(store.changeBlocks[0].removeFrom, "Nothing is taken out of anywhere")
        XCTAssertEqual(try XCTUnwrap(store.album(titled: "Trip")).members, ["s3", "s4"])
        XCTAssertEqual(store.items.count, 11)
    }

    func testDeletingIsRefusedAndNothingChanges() async {
        let store = Self.library()
        let aide = session(store)
        let reply = await aide.reply(to: "delete the screenshots from yesterday")
        XCTAssertEqual(reply.text, PhotoDesk.refusal)
        XCTAssertTrue(reply.text.hasPrefix("Deleting photos is not something I do"))
        XCTAssertNil(reply.confirmation)
        XCTAssertTrue(store.changeBlocks.isEmpty)
        XCTAssertEqual(store.items.count, 11)
    }

    // MARK: Undo

    func testUndoReversesAnAddByAssetAndAlbumIDs() async throws {
        let store = Self.library()
        let aide = session(store)
        let ask = await aide.reply(to: "put the photos from yesterday into an album called Goa")
        let done = try await confirmed(aide, try XCTUnwrap(ask.confirmation))
        let text = try await undone(aide, done)
        XCTAssertEqual(text, "Undone: the 3 photos were taken out of Goa.")
        XCTAssertEqual(try XCTUnwrap(store.album(titled: "Goa")).members, ["p1"], "The photo already there stays")
        XCTAssertEqual(store.changeBlocks.count, 2, "Undo is one change block too")
        XCTAssertEqual(store.changeBlocks[1].removeFrom, "goa")
        XCTAssertEqual(store.items.count, 11)
        let twice = try await undone(aide, done)
        XCTAssertEqual(twice, "That was already undone.")
    }

    func testUndoReversesAMoveAndRemovesTheAlbumFridayMade() async throws {
        let store = Self.library()
        let aide = session(store)
        let ask = await aide.reply(to: "move the screenshots in Trip to Receipts")
        let done = try await confirmed(aide, try XCTUnwrap(ask.confirmation))
        let text = try await undone(aide, done)
        XCTAssertEqual(text, "Undone: the 2 photos are back in Trip, and the album Receipts that Friday made is gone again.")
        XCTAssertEqual(Set(try XCTUnwrap(store.album(titled: "Trip")).members), ["s3", "s4"])
        XCTAssertNil(store.album(titled: "Receipts"))
        XCTAssertEqual(store.items.count, 11, "Removing an album never removes its photos")
    }

    // MARK: Follow-ups

    func testThoseAreThePhotosJustSorted() async throws {
        let store = Self.library()
        let aide = session(store)
        let ask = await aide.reply(to: "put the photos from yesterday into an album called Goa")
        _ = try await confirmed(aide, try XCTUnwrap(ask.confirmation))
        let again = await aide.reply(to: "add those to Family too")
        XCTAssertEqual(again.text, "Add 4 photos taken yesterday to Family? They stay where they are too; nothing is deleted.")
        _ = try await confirmed(aide, try XCTUnwrap(again.confirmation))
        XCTAssertTrue(Set(try XCTUnwrap(store.album(titled: "Family")).members).isSuperset(of: ["s1", "p1", "s2", "v1"]))
    }

    // MARK: Pictures given in the chat

    func testPicturesGivenInTheChatAreSavedToTheAlbumNamedAfterYes() async throws {
        let store = Self.library()
        let aide = session(store)
        let pictures = [
            DroppedPicture(assetID: "p3", data: Data([1]), thumbnail: nil),
            DroppedPicture(assetID: nil, data: Data([2, 3]), thumbnail: nil),
        ]
        let question = aide.receive(pictures)
        XCTAssertEqual(question.text, "Which album should I save these 2 pictures to? Say its name, or a new one.")
        XCTAssertNil(question.confirmation)

        let ask = await aide.reply(to: "Goa")
        XCTAssertEqual(ask.text, "Save these 2 pictures to Goa? 1 of them will be added to your library too.")
        XCTAssertTrue(store.changeBlocks.isEmpty)
        let done = try await confirmed(aide, try XCTUnwrap(ask.confirmation))
        XCTAssertEqual(done.text, "Saved the 2 pictures to Goa.")
        XCTAssertEqual(store.changeBlocks.count, 1)
        XCTAssertEqual(store.items.count, 12)
        let goa = try XCTUnwrap(store.album(titled: "Goa"))
        XCTAssertTrue(goa.members.contains("p3"))
        XCTAssertEqual(goa.members.count, 3)

        let undoText = try await undone(aide, done)
        XCTAssertEqual(undoText,"Undone: the 2 photos were taken out of Goa. The picture Friday added to your library stays there - deleting photos is not something I do.")
        XCTAssertEqual(store.items.count, 12, "Undo never deletes from the library")
        XCTAssertEqual(try XCTUnwrap(store.album(titled: "Goa")).members, ["p1"])
    }

    func testCancelDropsTheAlbumQuestion() async {
        let store = Self.library()
        let aide = session(store)
        _ = aide.receive([DroppedPicture(assetID: "p3", data: nil, thumbnail: nil)])
        let reply = await aide.reply(to: "cancel")
        XCTAssertEqual(reply.text, "Cancelled. Nothing was saved to Photos.")
        XCTAssertTrue(store.changeBlocks.isEmpty)
    }

    func testAnotherRequestIsNotTakenForAnAlbumName() async {
        let store = Self.library()
        let desk = PhotoDesk(store: store, state: PhotoConversationState(), calendar: TestClock.calendar,
                             now: { TestClock.now })
        _ = desk.received([DroppedPicture(assetID: "p3", data: nil, thumbnail: nil)])
        let reminder = await desk.direct("remind me to call mom")
        XCTAssertNil(reminder, "Left for reminders, and the album question dropped")
        XCTAssertNil(desk.state.prompt)

        _ = desk.received([DroppedPicture(assetID: "p3", data: nil, thumbnail: nil)])
        let named = await desk.direct("the Goa album")
        XCTAssertEqual(named?.text, "Save this picture to Goa?")
        XCTAssertTrue(store.changeBlocks.isEmpty)
    }

    // MARK: Access

    func testFullAccessIsAskedOnceAndLimitedOrDeniedSayHowToChangeIt() async {
        let asking = Self.library(access: .notDetermined, grants: .full)
        let aide = session(asking)
        _ = await aide.reply(to: "show my albums")
        _ = await aide.reply(to: "show my albums")
        XCTAssertEqual(asking.accessRequests, 1)

        let limited = await session(Self.library(access: .limited)).reply(to: "move the last 5 screenshots to Receipts")
        XCTAssertTrue(limited.text.contains("limited access"))
        XCTAssertTrue(limited.text.contains(PhotoDesk.settingsPath))
        XCTAssertNil(limited.confirmation)

        let deniedStore = Self.library(access: .denied)
        let denied = await session(deniedStore).reply(to: "put the photos from yesterday into an album called Goa")
        XCTAssertTrue(denied.text.hasPrefix("Friday isn't allowed to use Photos."))
        XCTAssertTrue(denied.text.contains(PhotoDesk.settingsPath))
        XCTAssertTrue(deniedStore.changeBlocks.isEmpty)
    }
}
