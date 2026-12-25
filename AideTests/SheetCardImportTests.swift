import UIKit
import XCTest
@testable import Aide

/// A sheet of cards drawn as a picture, the way a screenshot of it looks: a heading row (or none),
/// rows with grid lines, light or dark, and the last row cut off at the picture's edge if asked.
enum SheetDrawing {
    static let rowHeight: CGFloat = 64

    static func picture(headers: [String]?, rows: [[String]], widths: [CGFloat], dark: Bool = false,
                        cutLast: CGFloat? = nil) -> Data {
        let lines = (headers.map { [$0] } ?? []) + rows
        let width = widths.reduce(0, +) + 40
        var height = CGFloat(lines.count) * rowHeight + 40
        if let cutLast {
            height -= rowHeight * (1 - cutLast) + 20
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: width, height: height)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let background = dark ? UIColor(white: 0.12, alpha: 1) : UIColor.white
            let ink = dark ? UIColor(white: 0.93, alpha: 1) : UIColor.black
            let grid = dark ? UIColor(white: 0.32, alpha: 1) : UIColor(white: 0.8, alpha: 1)
            background.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for (index, row) in lines.enumerated() {
                let top = 20 + CGFloat(index) * rowHeight
                let bold = headers != nil && index == 0
                let font = bold ? UIFont.boldSystemFont(ofSize: 28) : UIFont.systemFont(ofSize: 28)
                var x: CGFloat = 20
                for (column, text) in row.enumerated() where column < widths.count {
                    (text as NSString).draw(at: CGPoint(x: x + 14, y: top + 15),
                                            withAttributes: [.font: font, .foregroundColor: ink])
                    x += widths[column]
                }
                grid.setFill()
                context.fill(CGRect(x: 20, y: top, width: width - 40, height: 1))
            }
            var x: CGFloat = 20
            grid.setFill()
            for column in widths {
                context.fill(CGRect(x: x, y: 20, width: 1, height: height - 20))
                x += column
            }
            context.fill(CGRect(x: x, y: 20, width: 1, height: height - 20))
        }
        return image.pngData() ?? Data()
    }
}

/// One card drawn in a test sheet, made up: published test card numbers, made-up names.
struct DrawnCard {
    var name: String
    var number: String
    var cvv: String
    var expiry: String

    var digits: String { number.filter(\.isNumber) }
}

/// Cards from pictures of his sheet: the real picture reader over tables drawn here, the columns
/// worked out, rows from overlapping pictures once, cut-off rows never guessed, failing numbers
/// flagged, one Yes saving the good rows as if added by hand, no card added twice, and nothing
/// read reaching the chat, a note or a model.
@MainActor
final class SheetCardImportTests: XCTestCase {
    static let cards: [DrawnCard] = [
        DrawnCard(name: "HDFC Millennia", number: "4111 1111 1111 1111", cvv: "123", expiry: "08/29"),
        DrawnCard(name: "ICICI Amazon Pay", number: "5555 5555 5555 4444", cvv: "456", expiry: "11/2028"),
        DrawnCard(name: "Amex Platinum", number: "3782 822463 10005", cvv: "1234", expiry: "Aug 2030"),
        DrawnCard(name: "SBI SimplyClick", number: "4012-8888-8888-1881", cvv: "789", expiry: "03/27"),
        DrawnCard(name: "Axis Ace", number: "5105105105105100", cvv: "321", expiry: "12/28"),
        DrawnCard(name: "Kotak League", number: "4242 4242 4242 4242", cvv: "654", expiry: "06/2031"),
        DrawnCard(name: "IDFC First Wow", number: "6011 1111 1111 1117", cvv: "987", expiry: "Jan 2029"),
        DrawnCard(name: "Yes Bank Ace", number: "3530 1113 3330 0000", cvv: "246", expiry: "09/30"),
        DrawnCard(name: "AU Altura", number: "2223 0000 4840 0011", cvv: "135", expiry: "04/28"),
        DrawnCard(name: "RBL Shoprite", number: "4000 0566 5566 5556", cvv: "864", expiry: "10/29"),
        DrawnCard(name: "Amex Gold", number: "3714-496353-98431", cvv: "5678", expiry: "02/31"),
        DrawnCard(name: "OneCard Metal", number: "5200 8282 8282 8210", cvv: "975", expiry: "05/2030"),
    ]

    static let widths: [CGFloat] = [330, 420, 130, 190]

    private var library: DocumentLibrary!
    private var dependencies: ToolRegistry.Dependencies!

    override func setUp() async throws {
        var dependencies = ToolRegistry.Dependencies(reminderStore: FakeReminderStore(), calendar: TestClock.calendar,
                                                     locale: TestClock.locale, now: { TestClock.now })
        dependencies.sheetReader = VisionSheetReader()
        self.dependencies = dependencies
        library = DocumentLibrary(dependencies: dependencies)
    }

    override func tearDown() async throws {
        dependencies.documentVault.wipe()
    }

    // MARK: Drawing and reading

    private func row(_ card: DrawnCard) -> [String] {
        [card.name, card.number, card.cvv, card.expiry]
    }

    private func draw(_ cards: [DrawnCard], headers: [String]? = ["Card Name", "Card Number", "CVV", "Expiry Date"],
                      dark: Bool = false, cutLast: CGFloat? = nil) -> Data {
        SheetDrawing.picture(headers: headers, rows: cards.map(row), widths: Self.widths, dark: dark, cutLast: cutLast)
    }

    private func read(_ pictures: [Data]) async throws -> [SheetCardImport.Card] {
        var rows: [[[String]]] = []
        for picture in pictures {
            rows.append(try await VisionSheetReader().rows(in: picture))
        }
        let reading = SheetCardImport.read(rows)
        return SheetCardImport.cards(reading, people: [DocumentPeople.me], calendar: TestClock.calendar)
    }

    /// Nothing guessed: every card ready to save is one drawn, with its own CVV and expiry, and
    /// none twice. At least `least` of them read ready. The counts go to the CI log.
    private func check(_ name: String, _ cards: [SheetCardImport.Card], drawn: [DrawnCard], least: Int,
                       file: StaticString = #filePath, line: UInt = #line) {
        let byDigits = Dictionary(uniqueKeysWithValues: drawn.map { ($0.digits, $0) })
        let ready = cards.filter(\.isReady)
        var exact = 0
        for card in ready {
            guard let digits = card.digits, let truth = byDigits[digits] else {
                XCTFail("\(name): a card ready to save is not one drawn (last 4 \(card.lastFour))", file: file, line: line)
                continue
            }
            let values = SheetCardImport.check(card.raw).values
            XCTAssertEqual(values[.cvv], truth.cvv, "\(name): CVV of •••• \(card.lastFour)", file: file, line: line)
            XCTAssertEqual(values[.expiry], SheetCardImport.expiry(truth.expiry), "\(name): expiry of •••• \(card.lastFour)", file: file, line: line)
            if values[.cvv] == truth.cvv && values[.expiry] == SheetCardImport.expiry(truth.expiry) { exact += 1 }
        }
        let numbers = ready.compactMap(\.digits)
        XCTAssertEqual(numbers.count, Set(numbers).count, "\(name): a card is in the list twice", file: file, line: line)
        XCTAssertGreaterThanOrEqual(ready.count, least, "\(name): \(ready.count) of \(drawn.count) read ready; flags: \(cards.filter { !$0.isReady }.map(\.flags))", file: file, line: line)
        Self.tally("\(name): drawn \(drawn.count), in the list \(cards.count), ready \(ready.count), exact \(exact), flagged \(cards.count - ready.count)")
    }

    /// The reading counts, added to the CI summary file after the scenarios' summary.
    static func tally(_ line: String) {
        let text = "Sheet pictures - \(line)\n"
        print(text)
        guard let path = ProcessInfo.processInfo.environment["SCENARIO_SUMMARY"], !path.isEmpty,
              let handle = FileHandle(forWritingAtPath: path)
        else { return }
        handle.seekToEndOfFile()
        handle.write(Data(text.utf8))
        try? handle.close()
    }

    // MARK: The real picture reader

    func testColumnsInAnyOrderAndUnderAnyReasonableName() async throws {
        let first = Array(Self.cards[0..<4])
        let second = Array(Self.cards[4..<8])
        let pictureA = draw(first)
        let pictureB = SheetDrawing.picture(headers: ["Valid Thru", "CVC", "Card No.", "Name on card"],
                                            rows: second.map { [$0.expiry, $0.cvv, $0.number, $0.name] },
                                            widths: [190, 130, 420, 330])
        let cards = try await read([pictureA, pictureB])
        check("columns in any order", cards, drawn: first + second, least: 8)
    }

    func testAPictureWithNoHeadingRowTakesTheColumnsOfOneThatHasThem() async throws {
        let first = Array(Self.cards[0..<4])
        let second = Array(Self.cards[4..<8])
        // Picked in either order.
        let cards = try await read([draw(second, headers: nil), draw(first)])
        check("no heading row", cards, drawn: first + second, least: 8)
    }

    func testColumnsAreWorkedOutFromTheValuesWhenNoPictureHasHeadings() async throws {
        let drawn = Array(Self.cards[0..<5])
        let cards = try await read([draw(drawn, headers: nil)])
        check("no headings anywhere", cards, drawn: drawn, least: 5)
    }

    func testOverlappingPicturesGiveEachCardOnceAndTenOrMoreAreRead() async throws {
        let first = Array(Self.cards[0..<8])
        let second = Array(Self.cards[5..<12])
        let cards = try await read([draw(first), draw(second, headers: nil)])
        check("two overlapping pictures, 12 cards", cards, drawn: Self.cards, least: 12)
        XCTAssertEqual(cards.filter(\.isReady).count, 12)
    }

    func testARowCutOffAtTheEdgeIsTakenFromThePictureThatHasItWhole() async throws {
        let first = Array(Self.cards[0..<5])
        let second = Array(Self.cards[4..<8])
        let cards = try await read([draw(first, cutLast: 0.4), draw(second, headers: nil)])
        check("a cut-off row", cards, drawn: Array(Self.cards[0..<8]), least: 8)
    }

    func testARowCutOffWithNoOtherPictureIsNeverSavedAsAGuess() async throws {
        let drawn = Array(Self.cards[0..<5])
        let cards = try await read([draw(drawn, cutLast: 0.4)])
        // The four whole rows are read; the cut one is either left out or flagged, never wrong.
        check("a cut-off row alone", cards, drawn: drawn, least: 4)
    }

    func testANumberThatFailsItsCheckDigitIsFlaggedNotCorrected() async throws {
        var drawn = Array(Self.cards[0..<4])
        drawn[1].number = "4111 1111 1111 1112"
        let cards = try await read([draw(drawn)])
        let failing = cards.first { $0.lastFour == "1112" }
        XCTAssertNotNil(failing, "The failing row is in the list")
        XCTAssertFalse(failing?.isReady ?? true)
        XCTAssertTrue(failing?.problems.contains { $0.contains("check digit") } ?? false, "\(failing?.problems ?? [])")
        XCTAssertFalse(cards.contains { $0.digits == "4111111111111111" && $0.pictures == failing?.pictures && $0.lastFour == "1112" })
        check("a failing number", cards, drawn: [drawn[0], drawn[2], drawn[3]], least: 3)
    }

    func testAmexWithItsFourDigitCVVSpacedDashedOrJoined() async throws {
        var drawn = [Self.cards[2], Self.cards[10], Self.cards[0]]
        drawn[0].number = "378282246310005"
        let cards = try await read([draw(drawn)])
        check("Amex", cards, drawn: drawn, least: 3)
        let amex = cards.filter { $0.digits.map(SheetCardImport.isAmex) ?? false }
        XCTAssertEqual(amex.count, 2)
        XCTAssertTrue(amex.allSatisfy { SheetCardImport.check($0.raw).values[.cvv]?.count == 4 })
    }

    func testDarkModeScreenshots() async throws {
        let drawn = Array(Self.cards[0..<6])
        let cards = try await read([draw(drawn, dark: true)])
        check("dark mode", cards, drawn: drawn, least: 6)
    }

    // MARK: Columns, in code

    func testHeadingsAreReadByTheCSVImportsOwnRules() {
        let headers = ["Card Name", "Card Number", "CVV", "Expiry Date", "PIN"]
        let rows = [["HDFC Millennia", "4111 1111 1111 1111", "123", "08/29", "1234"],
                    ["Axis Ace", "5555 5555 5555 4444", "456", "11/28", "9999"]]
        let reading = SheetCardImport.read([[headers] + rows])
        XCTAssertEqual(reading.layouts.first?.mapping, DocumentCSVImport.guessMapping(headers))
        let cards = SheetCardImport.cards(reading, people: [DocumentPeople.me], calendar: TestClock.calendar)
        XCTAssertEqual(cards.count, 2)
        XCTAssertTrue(cards.allSatisfy(\.isReady), "\(cards.map(\.flags))")
        // The PIN column is never read.
        for card in cards {
            XCTAssertFalse(card.raw.values.contains("1234"))
            XCTAssertFalse(card.raw.values.contains("9999"))
            XCTAssertFalse(card.finalDraft.words.contains("9999"))
        }
        XCTAssertEqual(cards[0].title, "HDFC Millennia")
        XCTAssertEqual(cards[0].finalDraft.values[.bank], "HDFC")
    }

    func testACardColumnHoldingNamesIsNotTakenForTheNumber() {
        let reading = SheetCardImport.read([[["Card", "Number", "CVV", "Exp"],
                                             ["HDFC Millennia", "4111111111111111", "123", "08/29"],
                                             ["Axis Ace", "5555555555554444", "456", "11/28"]]])
        let mapping = reading.layouts.first?.mapping
        XCTAssertEqual(mapping?[0], .title)
        XCTAssertEqual(mapping?[1], .field(.number))
        let cards = SheetCardImport.cards(reading, people: [DocumentPeople.me], calendar: TestClock.calendar)
        XCTAssertEqual(cards.compactMap(\.digits), ["4111111111111111", "5555555555554444"])
    }

    func testExpiryIsReadInEveryUsualShapeAndNothingElse() {
        XCTAssertEqual(SheetCardImport.expiry("08/29"), "08/29")
        XCTAssertEqual(SheetCardImport.expiry("8/2029"), "08/29")
        XCTAssertEqual(SheetCardImport.expiry("08-29"), "08/29")
        XCTAssertEqual(SheetCardImport.expiry("Aug 2029"), "08/29")
        XCTAssertEqual(SheetCardImport.expiry("August '29"), "08/29")
        XCTAssertEqual(SheetCardImport.expiry("sept 2030"), "09/30")
        XCTAssertEqual(SheetCardImport.expiry("2029-08"), "08/29")
        XCTAssertNil(SheetCardImport.expiry("13/29"))
        XCTAssertNil(SheetCardImport.expiry("0829"))
        XCTAssertNil(SheetCardImport.expiry("31/08/2029"))
        XCTAssertNil(SheetCardImport.expiry("O8/29"))
        XCTAssertNil(SheetCardImport.expiry("Augt 2029"))
    }

    func testEveryDoubtIsFlaggedAndNoDigitIsChanged() {
        func problems(_ raw: [FieldKey: String]) -> [String] { SheetCardImport.check(raw).problems }
        XCTAssertTrue(problems([.cardNumber: "4111 1111 1111 1112"]).contains { $0.contains("check digit") })
        XCTAssertTrue(problems([.cardNumber: "4111 1111 1111 111"]).contains { $0.contains("15 digits") })
        XCTAssertTrue(problems([.cardNumber: "3782 822463 1000"]).contains { $0.contains("Amex") })
        XCTAssertTrue(problems([.cardNumber: "4111 1111 1l11 1111"]).contains { $0.contains("couldn't be read") })
        XCTAssertTrue(problems([.cardNumber: "4111111111111111", .cvv: "12"]).contains { $0.contains("3 digits") })
        XCTAssertTrue(problems([.cardNumber: "378282246310005", .cvv: "123"]).contains { $0.contains("4 digits") })
        XCTAssertTrue(problems([.cardNumber: "4111111111111111", .cvv: "1O3"]).contains { $0.contains("CVV couldn't") })
        XCTAssertTrue(problems([.cardNumber: "4111111111111111", .expiry: "soon"]).contains { $0.contains("expiry") })
        XCTAssertEqual(problems([.cardNumber: "4111-1111-1111-1111", .cvv: "123", .expiry: "Aug 2029"]), [])
        XCTAssertEqual(SheetCardImport.check([.cardNumber: "4111-1111-1111-1111"]).values[.cardNumber], "4111 1111 1111 1111")
        XCTAssertEqual(problems([.cardNumber: "378282246310005", .cvv: "1234"]), [])
    }

    func testRowsOfTwoPicturesOverlapOnceAndValuesThatDisagreeAreFlagged() {
        let headers = ["Card Name", "Card Number", "CVV", "Expiry Date"]
        let first = [headers, ["HDFC Millennia", "4111 1111 1111 1111", "123", "08/29"],
                     ["Axis Ace", "5555 5555 5555 4444", "456", "11/28"]]
        let second = [["Axis Ace", "5555 5555 5555 4444", "458", "11/28"],
                      ["Kotak League", "4242 4242 4242 4242", "654", "06/31"]]
        let cards = SheetCardImport.cards(SheetCardImport.read([first, second]), people: [DocumentPeople.me],
                                          calendar: TestClock.calendar)
        XCTAssertEqual(cards.compactMap(\.digits).count, 3)
        let axis = cards.first { $0.lastFour == "4444" }
        XCTAssertEqual(axis?.pictures, [0, 1])
        XCTAssertFalse(axis?.isReady ?? true, "The CVV was read two ways: he checks it")
        XCTAssertTrue(axis?.flags.contains { $0.contains("differently") } ?? false)
    }

    func testACutRowIsJoinedOnlyWhenTheOtherPartIsCertain() {
        let headers = ["Card Name", "Card Number", "CVV", "Expiry Date"]
        // The bottom row of the first picture lost its number; the second picture has it whole.
        let first = [headers, ["HDFC Millennia", "4111 1111 1111 1111", "123", "08/29"],
                     ["Axis Ace", "5555 5555 5555 4444", "456", "11/28"],
                     ["Kotak League", "", "654", "06/31"]]
        let second = [["Kotak League", "4242 4242 4242 4242", "654", "06/31"],
                      ["SBI SimplyClick", "4012 8888 8888 1881", "789", "03/27"]]
        let cards = SheetCardImport.cards(SheetCardImport.read([first, second]), people: [DocumentPeople.me],
                                          calendar: TestClock.calendar)
        XCTAssertEqual(cards.count, 4, "\(cards.map(\.title))")
        XCTAssertTrue(cards.allSatisfy(\.isReady), "\(cards.map(\.flags))")
        XCTAssertEqual(cards.first { $0.lastFour == "4242" }?.pictures, [0, 1])

        // With nothing whole to take it from, it is flagged, not saved.
        let alone = SheetCardImport.cards(SheetCardImport.read([first]), people: [DocumentPeople.me],
                                          calendar: TestClock.calendar)
        let cut = alone.first { $0.title.contains("Kotak") }
        XCTAssertNotNil(cut)
        XCTAssertFalse(cut?.isReady ?? true)
        XCTAssertTrue(cut?.flags.contains { $0.contains("Cut off") || $0.contains("No card number") } ?? false)
    }

    func testAPictureThatIsNotATableOfCardsIsSaidSo() {
        let coupon = TextSheetReader.rows(fromText: "AMAZON\nCoupon code: SAVE200\nValid till 20 Dec 2026")
        let reading = SheetCardImport.read([coupon])
        XCTAssertEqual(reading.notTables, [0])
        XCTAssertTrue(reading.notes.contains { $0.contains("doesn't show a table of cards") })
        XCTAssertEqual(SheetCardImport.cardNumberCount([coupon]), 0)
        let single = TextSheetReader.rows(fromText: "HDFC BANK\n4111 1111 1111 1111\nVALID THRU 08/29")
        XCTAssertEqual(SheetCardImport.cardNumberCount([single]), 0, "One card on its own is not a table")
    }

    func testTheLayoutOfReadWordsMakesRowsAndColumns() {
        func piece(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> SheetLayout.Piece {
            SheetLayout.Piece(text: text, frame: CGRect(x: x, y: y, width: width, height: 30))
        }
        let pieces = [
            piece("Card", 10, 10, 60), piece("Name", 80, 12, 70), piece("Card", 400, 10, 60), piece("Number", 470, 11, 100),
            piece("CVV", 900, 10, 60),
            piece("HDFC", 10, 80, 70), piece("Millennia", 90, 81, 120), piece("4111", 400, 80, 60), piece("1111", 470, 80, 60),
            piece("1111", 540, 80, 60), piece("1111", 610, 81, 60), piece("123", 900, 80, 50),
            piece("Axis", 10, 150, 60), piece("5555", 400, 150, 60), piece("5555", 470, 150, 60), piece("5555", 540, 150, 60),
            piece("4444", 610, 150, 60), piece("456", 900, 150, 50),
        ]
        XCTAssertEqual(SheetLayout.rows(pieces), [
            ["Card Name", "Card Number", "CVV"],
            ["HDFC Millennia", "4111 1111 1111 1111", "123"],
            ["Axis", "5555 5555 5555 4444", "456"],
        ])
    }

    // MARK: Saving

    private func model(_ text: String, authenticate: Bool = true) async -> SheetImportModel {
        let rows = TextSheetReader.rows(fromText: text)
        let model = SheetImportModel(library: library, pictures: [Data("picture".utf8)], rows: [rows],
                                     authenticate: { _ in authenticate })
        await model.read()
        return model
    }

    static let sheet = """
        Card Name | Card Number | CVV | Expiry Date
        HDFC Millennia | 4111 1111 1111 1111 | 123 | 08/29
        ICICI Amazon Pay | 5555 5555 5555 4444 | 456 | 11/2028
        Amex Platinum | 3782 822463 10005 | 1234 | Aug 2030
        Broken One | 4111 1111 1111 1112 | 111 | 01/30
        SBI SimplyClick | 4012-8888-8888-1881 | 789 | 03/27
        """

    func testOneYesSavesEveryGoodRowAsIfAddedByHandAndSaysWhatWasNot() async throws {
        let model = await model(Self.sheet)
        XCTAssertEqual(model.cards.count, 5)
        XCTAssertEqual(model.flaggedCount, 1)
        XCTAssertTrue(model.summary[0].contains("Found 5 cards. 1 needs fixing."), model.summary[0])
        let sbi = try XCTUnwrap(model.cards.first { $0.lastFour == "1881" })
        model.setIncluded(sbi.id, false)
        XCTAssertEqual(model.readyCount, 3)

        await model.save()
        let saved = try dependencies.documentVault.all()
        XCTAssertEqual(saved.count, 3)
        XCTAssertTrue(saved.allSatisfy { $0.kind == .card && $0.files.isEmpty }, "No picture is kept with a card")
        XCTAssertEqual(Set(saved.compactMap { $0.lastFour[FieldKey.cardNumber.rawValue] }), ["1111", "4444", "0005"])
        let amex = try XCTUnwrap(saved.first { $0.lastFour[FieldKey.cardNumber.rawValue] == "0005" })
        let secrets = try await dependencies.documentVault.reveal(amex.id, reason: "test")
        XCTAssertEqual(secrets[FieldKey.cvv.rawValue], "1234")
        XCTAssertEqual(secrets[FieldKey.cardNumber.rawValue], "3782 8224 6310 005")
        XCTAssertEqual(amex.field(.expiry), "08/30")
        XCTAssertNotNil(amex.expiry)
        XCTAssertFalse(amex.readText.contains("3782"))
        let text = model.result.joined(separator: "\n")
        XCTAssertTrue(text.contains("Saved 3 cards"), text)
        XCTAssertTrue(text.contains("1 still needs fixing"), text)
        XCTAssertTrue(text.contains("1 you left out"), text)
        XCTAssertTrue(text.contains("still in Photos"), text)
        XCTAssertFalse(text.contains("4111 1111"), text)
        XCTAssertNil(SheetImportJournal.load(dependencies.appDefaults), "A finished import leaves no journal")
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: dependencies.documentVault.filesFolder.path))?.count ?? 0, 0,
                       "No picture file is written")
    }

    func testRunningItAgainAddsNothingTwiceAndOffersOnlyWhatIsMissing() async throws {
        // Saved by hand before, without its CVV and with an expiry of its own.
        let existing = StoredDocument(kind: .card, person: DocumentPeople.me, title: "HDFC card",
                                      fields: [FieldKey.expiry.rawValue: "09/29"], addedAt: TestClock.now)
        try dependencies.documentVault.save(existing, secrets: [FieldKey.cardNumber.rawValue: "4111 1111 1111 1111"])

        let first = await model(Self.sheet)
        await first.save()
        XCTAssertEqual(try dependencies.documentVault.all().count, 4, "3 new; the HDFC card is not added again")
        let text = first.result.joined(separator: "\n")
        XCTAssertTrue(text.contains("already in Documents"), text)
        XCTAssertEqual(first.fillOffers.count, 1)
        XCTAssertEqual(first.fillOffers.first?.adds.keys.sorted { $0.rawValue < $1.rawValue }, [.bank, .cvv, .name],
                       "Only what is missing: its own expiry stays")
        XCTAssertEqual((dependencies.documentVault.box as? MemorySecretBox)?.opens, 1, "One Face ID to compare")

        first.fillMissing()
        let hdfc = try XCTUnwrap(try dependencies.documentVault.all().first { $0.id == existing.id })
        XCTAssertEqual(hdfc.field(.expiry), "09/29", "A saved value is never overwritten")
        let secrets = try await dependencies.documentVault.reveal(existing.id, reason: "test")
        XCTAssertEqual(secrets[FieldKey.cardNumber.rawValue], "4111 1111 1111 1111")
        XCTAssertEqual(secrets[FieldKey.cvv.rawValue], "123")

        let again = await model(Self.sheet)
        await again.save()
        XCTAssertEqual(try dependencies.documentVault.all().count, 4, "Running it again doubles nothing")
        XCTAssertTrue(again.result.joined().contains("Not added again: 4"), again.result.joined(separator: "\n"))
    }

    func testWithoutFaceIDNothingIsSavedRatherThanRiskADouble() async throws {
        let existing = StoredDocument(kind: .card, person: DocumentPeople.me, title: "HDFC card", addedAt: TestClock.now)
        try dependencies.documentVault.save(existing, secrets: [FieldKey.cardNumber.rawValue: "4111 1111 1111 1111"])
        (dependencies.documentVault.box as? MemorySecretBox)?.refuse = true
        let model = await model(Self.sheet)
        await model.save()
        XCTAssertEqual(try dependencies.documentVault.all().count, 1)
        XCTAssertEqual(model.stage, .ready)
        XCTAssertTrue(model.result.first?.contains("Nothing was saved") ?? false)
    }

    func testAnImportThatStoppedPartWayIsReportedOnce() {
        let defaults = dependencies.appDefaults
        SheetImportJournal(total: 5, saved: ["HDFC card •••• 1111", "Axis card •••• 4444"]).write(defaults)
        let line = SheetImportJournal.interrupted(defaults)
        XCTAssertTrue(line?.contains("2 of 5 cards were saved") ?? false, line ?? "")
        XCTAssertTrue(line?.contains("3 were not") ?? false, line ?? "")
        XCTAssertTrue(line?.contains("not added twice") ?? false, line ?? "")
        XCTAssertNil(SheetImportJournal.interrupted(defaults), "Said once")
    }

    func testNumbersAreMaskedUntilFaceID() async {
        let model = await model(Self.sheet, authenticate: false)
        let card = model.cards[0]
        XCTAssertEqual(SheetCardText.line(card, revealed: false), "•••• 1111 · CVV ••• · Exp 08/29")
        await model.reveal()
        XCTAssertFalse(model.isRevealed(at: Date()))
        XCTAssertNotNil(model.revealProblem)

        let allowed = await self.model(Self.sheet, authenticate: true)
        await allowed.reveal()
        XCTAssertTrue(allowed.isRevealed(at: Date()))
        XCTAssertFalse(allowed.isRevealed(at: Date().addingTimeInterval(RevealWindow.length + 1)), "Hidden after 5 minutes")
        XCTAssertEqual(SheetCardText.number(allowed.cards[0], revealed: true), "4111 1111 1111 1111")
    }

    func testAFixedRowCanBeSaved() async throws {
        let model = await model(Self.sheet)
        let broken = try XCTUnwrap(model.cards.first { $0.lastFour == "1112" })
        XCTAssertFalse(broken.isReady)
        model.update(broken.id, .cardNumber, "4000 0566 5566 5556")
        XCTAssertTrue(model.card(broken.id)?.isReady ?? false)
        XCTAssertEqual(model.readyCount, 5)
    }

    // MARK: The chat

    private func session(reading: String) -> AideSession {
        var dependencies = ToolRegistry.Dependencies(reminderStore: FakeReminderStore(), calendar: TestClock.calendar,
                                                     locale: TestClock.locale, now: { TestClock.now })
        dependencies.pictureReader = FixedPictureText(reading: reading)
        dependencies.documentVault = self.dependencies.documentVault
        dependencies.sheetInbox = self.dependencies.sheetInbox
        dependencies.noteStore = MemoryNoteStore()
        self.dependencies = dependencies
        return AideSession(dependencies: dependencies)
    }

    private let screenshots = (0..<3).map { _ in DroppedPicture(assetID: nil, data: Data("screenshot".utf8), thumbnail: nil) }

    func testPicturesOfTheSheetInTheChatOfferTheImportAndKeepEveryNumberOut() async throws {
        let session = session(reading: Self.sheet.replacingOccurrences(of: "        ", with: ""))
        let reply = await session.reply(to: "save all cards from these pictures", pictures: screenshots)
        XCTAssertTrue(reply.opensSheetImport)
        XCTAssertTrue(reply.text.contains("table with 5 card numbers"), reply.text)
        for text in [reply.text, reply.spoken ?? ""] + dependencies.reminderState.turns.flatMap({ [$0.owner, $0.reply] }) {
            for number in ["4111", "5555", "3782", "8881", "1234"] {
                XCTAssertFalse(text.contains(number), "\(number) in \(text)")
            }
        }
        XCTAssertEqual(try dependencies.noteStore.all().count, 0, "No note is saved")
        XCTAssertEqual(try dependencies.documentVault.all().count, 0, "Nothing is saved before his Yes")
        XCTAssertTrue(dependencies.sheetInbox.isWaiting)
        let handed = try XCTUnwrap(dependencies.sheetInbox.take())
        XCTAssertEqual(handed.pictures.count, 3)
        XCTAssertFalse(dependencies.sheetInbox.isWaiting, "Handed over once")

        let bare = await session.reply(to: "", pictures: screenshots)
        XCTAssertTrue(bare.opensSheetImport, "With no words too")
    }

    func testPicturesThatAreNotATableOfCardsGetAPlainAnswer() async throws {
        let session = session(reading: "AMAZON\nCoupon code: SAVE200\nValid till 20 Dec 2026")
        let reply = await session.reply(to: "save all cards from these pictures", pictures: screenshots)
        XCTAssertFalse(reply.opensSheetImport)
        XCTAssertTrue(reply.text.contains("don't show a table of cards"), reply.text)
        XCTAssertEqual(try dependencies.noteStore.all().count, 0)

        let note = await session.reply(to: "save this picture as a note", pictures: [screenshots[0]])
        XCTAssertFalse(note.opensSheetImport)
        XCTAssertEqual(try dependencies.noteStore.all().count, 1, "A note, as before")
    }

    func testASingleCardPictureIsANoteAsBefore() async throws {
        let session = session(reading: "HDFC BANK\nMillennia Credit Card\n4111 1111 1111 1111\nVALID THRU 08/29")
        let reply = await session.reply(to: "save this", pictures: [screenshots[0]])
        XCTAssertFalse(reply.opensSheetImport)
        XCTAssertTrue(reply.text.contains("save it in Documents instead"), reply.text)
    }

    func testTheWordsThatAskForCards() {
        XCTAssertTrue(SheetCardWords.asksForCards("save all cards from these pictures"))
        XCTAssertTrue(SheetCardWords.asksForCards("save my cards"))
        XCTAssertTrue(SheetCardWords.asksForCards("can it save all cards from it"))
        XCTAssertFalse(SheetCardWords.asksForCards("save this picture as a note"))
        XCTAssertFalse(SheetCardWords.asksForCards("save this card"))
        XCTAssertFalse(SheetCardWords.asksForCards("save these gift cards"))
        XCTAssertFalse(SheetCardWords.asksForCards("show my HDFC card"))
    }
}
