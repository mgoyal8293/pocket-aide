import XCTest
@testable import Aide

/// The 7-day expiry banner and the notes copy to Files.
final class RefreshAndExportTests: XCTestCase {
    private let hour: TimeInterval = 60 * 60
    private let day: TimeInterval = 24 * 60 * 60

    private var window: SigningWindow {
        SigningWindow(signedAt: TestClock.now, expiresAt: TestClock.now.addingTimeInterval(7 * day), source: "test")
    }

    // MARK: Expiry

    func testNoBannerBeforeDayFive() {
        XCTAssertNil(RefreshExpiry.banner(window, now: TestClock.now))
        XCTAssertNil(RefreshExpiry.banner(window, now: TestClock.now.addingTimeInterval(5 * day - 60)))
        XCTAssertNil(RefreshExpiry.banner(nil, now: TestClock.now))
    }

    func testFromDayFiveTheBannerCountsTheDaysLeft() {
        XCTAssertEqual(RefreshExpiry.banner(window, now: TestClock.now.addingTimeInterval(5 * day)),
                       "2 days left before Friday needs a refresh in AltStore (My Apps > Refresh All).")
        XCTAssertEqual(RefreshExpiry.banner(window, now: TestClock.now.addingTimeInterval(5 * day + 12 * hour)),
                       "2 days left before Friday needs a refresh in AltStore (My Apps > Refresh All).", "Part of a day counts as a day")
        XCTAssertEqual(RefreshExpiry.banner(window, now: TestClock.now.addingTimeInterval(6 * day)),
                       "1 day left before Friday needs a refresh in AltStore (My Apps > Refresh All).")
        XCTAssertEqual(RefreshExpiry.banner(window, now: TestClock.now.addingTimeInterval(6 * day + 6 * hour)),
                       "Less than a day left - refresh Friday in AltStore today (My Apps > Refresh All).")
        XCTAssertEqual(RefreshExpiry.banner(window, now: TestClock.now.addingTimeInterval(7 * day + hour)),
                       "Friday's 7 days are up. Refresh it in AltStore (My Apps > Refresh All) so it keeps opening.")
    }

    func testDaysLeft() {
        XCTAssertEqual(RefreshExpiry.daysLeft(window, now: TestClock.now), 7)
        XCTAssertEqual(RefreshExpiry.daysLeft(window, now: TestClock.now.addingTimeInterval(6 * day + hour)), 1)
        XCTAssertEqual(RefreshExpiry.daysLeft(window, now: TestClock.now.addingTimeInterval(8 * day)), 0)
    }

    func testTheSigningDatesAreReadFromTheProfileInsideItsEnvelope() throws {
        let created = TestClock.date(2026, 12, 10, 8, 0)
        let expires = TestClock.date(2026, 12, 17, 8, 0)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["Name": "test", "CreationDate": created, "ExpirationDate": expires],
            format: .xml, options: 0)
        var envelope = Data([0x30, 0x82, 0x0F, 0x00, 0x06, 0x09])
        envelope.append(plist)
        envelope.append(Data([0xA0, 0x82, 0x01, 0x00]))

        let window = try XCTUnwrap(RefreshExpiry.profileWindow(envelope))
        XCTAssertEqual(window.signedAt, created)
        XCTAssertEqual(window.expiresAt, expires)
        XCTAssertNil(RefreshExpiry.profileWindow(Data("not a profile".utf8)))
    }

    // MARK: The export file

    private func notes() -> [Note] {
        [
            Note(text: "electricity 212 units last month", savedAt: TestClock.now,
                 savedDay: NoteDay(year: 2026, month: 12, day: 14)!,
                 about: NoteSpan.month(of: NoteDay(year: 2026, month: 11, day: 1)!)),
            Note(text: "bought engine oil", savedAt: TestClock.date(2026, 12, 1, 10),
                 savedDay: NoteDay(year: 2026, month: 12, day: 1)!, about: nil),
            Note(text: "paid gas bill 1250 on 3rd", savedAt: TestClock.date(2026, 12, 5, 10),
                 savedDay: NoteDay(year: 2026, month: 12, day: 5)!,
                 about: NoteSpan(day: NoteDay(year: 2026, month: 12, day: 3)!)),
        ]
    }

    func testTheExportFileIsPlainReadableTextNewestFirst() {
        let text = NotesExportText.render(notes(), exportedAt: TestClock.now, calendar: TestClock.calendar, locale: TestClock.locale)
        var lines = text.components(separatedBy: "\n")
        // The "Copied" line carries the time, whose spacing differs between OS versions.
        XCTAssertTrue(lines[1].hasPrefix("Copied Monday, December 14, 2026"), lines[1])
        lines.remove(at: 1)
        XCTAssertEqual(lines, [
            "Friday notes",
            "3 notes, newest first.",
            "",
            "Thursday, December 3, 2026",
            "paid gas bill 1250 on 3rd",
            "(saved Saturday, December 5, 2026)",
            "",
            "Tuesday, December 1, 2026",
            "bought engine oil",
            "",
            "November 2026",
            "electricity 212 units last month",
            "(saved Monday, December 14, 2026)",
            "",
        ])
        XCTAssertEqual(NotesExportText.fileName(for: NoteDay(year: 2026, month: 12, day: 14)!), "Friday notes 2026-12-14.txt")
    }

    func testTheCopyIsDueWeekly() {
        XCTAssertTrue(ExportSchedule.isDue(lastExport: nil, now: TestClock.now))
        XCTAssertFalse(ExportSchedule.isDue(lastExport: TestClock.now.addingTimeInterval(-6 * day), now: TestClock.now))
        XCTAssertTrue(ExportSchedule.isDue(lastExport: TestClock.now.addingTimeInterval(-7 * day), now: TestClock.now))
        XCTAssertTrue(ExportSchedule.isDue(lastExport: TestClock.now.addingTimeInterval(day), now: TestClock.now),
                      "A last copy dated in the future (the clock was changed) does not stop the copies")
    }

    func testTheExporterWritesTheFileWeeklyAndOnDemand() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "export-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let exporter = NotesExporter(store: MemoryNoteStore(notes()), defaults: defaults, defaultFolder: folder)

        let first = exporter.exportIfDue(now: TestClock.now, calendar: TestClock.calendar, locale: TestClock.locale)
        XCTAssertEqual(first, .exported(count: 3, place: "Files > On My iPhone > Friday"))
        let file = folder.appendingPathComponent("Friday notes 2026-12-14.txt")
        let written = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(written.contains("paid gas bill 1250 on 3rd"), written)
        XCTAssertEqual(exporter.lastExport, TestClock.now)

        XCTAssertNil(exporter.exportIfDue(now: TestClock.now.addingTimeInterval(3 * day), calendar: TestClock.calendar, locale: TestClock.locale))
        let later = TestClock.now.addingTimeInterval(7 * day)
        XCTAssertNotNil(exporter.exportIfDue(now: later, calendar: TestClock.calendar, locale: TestClock.locale))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Friday notes 2026-12-21.txt").path))

        XCTAssertEqual(NotesExporter.reply(exporter.export(now: later, calendar: TestClock.calendar, locale: TestClock.locale)),
                       "Copied 3 notes to Files > On My iPhone > Friday as a plain text file.")
    }
}
