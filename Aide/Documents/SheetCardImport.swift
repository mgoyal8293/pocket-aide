import Foundation

/// Cards from pictures of his sheet, all in code on the phone: the rows each picture was read
/// into become one list of cards. Columns are found from the heading row by the CSV import's own
/// heading rules (`DocumentCSVImport.guess`), carried over to a picture with no heading row, or
/// worked out from the values; every row is turned into a draft by the CSV import's own draft
/// building. Nothing is guessed: a card number that fails its check digit or has the wrong
/// length, an expiry that is not a date, a CVV of the wrong length or a cell that could not be
/// read is flagged on its row, and a digit is never changed.
enum SheetCardImport {
    typealias Column = DocumentCSVImport.Column

    /// How the columns of one or more pictures are read.
    struct Layout: Equatable, Sendable, Identifiable {
        enum Source: Equatable, Sendable {
            /// From the picture's own heading row.
            case headings
            /// Worked out from the values in a picture with no heading row.
            case values
        }

        let id: Int
        /// The heading row, or "Column 1", "Column 2"... when there is none.
        var headers: [String]
        var mapping: [Column]
        var source: Source
        /// The pictures read this way, by their place in what he picked (0 is the first).
        var pictures: [Int]
    }

    /// One picture's rows below its heading row, and the layout they are read with.
    struct Body: Equatable, Sendable {
        var picture: Int
        var layout: Int
        var rows: [[String]]
    }

    /// Every picture, laid out.
    struct Reading: Equatable, Sendable {
        var layouts: [Layout]
        var bodies: [Body]
        /// Pictures with no rows of cards in them.
        var notTables: [Int]
        var pictureCount: Int

        /// The lines that say how the columns were found.
        var notes: [String] {
            var lines: [String] = []
            for layout in layouts {
                let names = layout.pictures.map { "\($0 + 1)" }
                let which = names.count == 1 ? "Picture \(names[0])" : "Pictures \(names.joined(separator: ", "))"
                if layout.source == .values {
                    lines.append("\(which) had no heading row: its columns were worked out from the values. Check them below.")
                } else if layout.pictures.count > 1 {
                    lines.append("\(which): the first one's headings are used for the others with no heading row.")
                }
            }
            if !notTables.isEmpty {
                let names = notTables.map { "\($0 + 1)" }.joined(separator: ", ")
                lines.append(notTables.count == 1 ? "Picture \(names) doesn't show a table of cards, so nothing was read from it."
                                                  : "Pictures \(names) don't show a table of cards, so nothing was read from them.")
            }
            return lines
        }
    }

    /// One card in the list.
    struct Card: Identifiable, Equatable, Sendable {
        let id: UUID
        /// The row as the CSV import's draft building made it.
        var draft: DocumentDraft
        /// The cells as read, by field: the card number, CVV and expiry are checked from these.
        var raw: [FieldKey: String]
        /// The pictures it was read from.
        var pictures: [Int]
        /// Doubts that code cannot settle (cut off at a picture's edge, read differently in two
        /// pictures): he checks the row against the picture.
        var doubts: [String]
        /// He looked at the row against the picture and says it is right.
        var checked = false
        /// He wants it saved. A row that needs fixing is never saved, ticked or not.
        var included = true
        /// It sat at the top or bottom of a picture with part of it missing.
        var cutOff = false

        init(draft: DocumentDraft, raw: [FieldKey: String], pictures: [Int], doubts: [String] = [], cutOff: Bool = false) {
            id = UUID()
            self.draft = draft
            self.raw = raw
            self.pictures = pictures
            self.doubts = doubts
            self.cutOff = cutOff
        }

        /// What is wrong with the values, found by code.
        var problems: [String] { SheetCardImport.check(raw).problems }

        /// Everything to fix before it can be saved.
        var flags: [String] { problems + (checked ? [] : doubts) }

        var isReady: Bool { flags.isEmpty }

        /// The full digits of a valid card number.
        var digits: String? { SheetCardImport.check(raw).values[.cardNumber]?.filter(\.isNumber) }

        var lastFour: String {
            let digits = (raw[.cardNumber] ?? "").filter { $0.isASCII && $0.isNumber }
            return digits.count >= 4 ? String(digits.suffix(4)) : ""
        }

        var title: String { draft.title }

        /// The draft as it is saved: the checked values in place of what was read.
        var finalDraft: DocumentDraft {
            var draft = self.draft
            draft.kind = .card
            let checked = SheetCardImport.check(raw).values
            for key in [FieldKey.cardNumber, .cvv, .expiry] {
                draft.set(key, checked[key] ?? "")
            }
            draft.files = []
            draft.unsure = []
            return draft
        }
    }

    // MARK: Cells

    private static let asciiDigits = Set("0123456789")

    static func digits(_ text: String) -> String {
        String(text.filter { asciiDigits.contains($0) })
    }

    /// Mostly digits, 12 or more: a card number, read well or not.
    static func looksLikeCardNumber(_ text: String) -> Bool {
        let kept = text.filter { !$0.isWhitespace && $0 != "-" && $0 != "." }
        let count = digits(kept).count
        return count >= 12 && count * 10 >= kept.count * 7
    }

    /// The expiry as MM/YY, from "08/29", "8/2029", "08-29", "Aug 2029", "August '29", "2029-08".
    /// Nil when it does not read as a month and year.
    static func expiry(_ raw: String) -> String? {
        let text = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.allSatisfy({ $0.isLetter || asciiDigits.contains($0) || " /-.'\u{2019},".contains($0) })
        else { return nil }
        let words = text.split(whereSeparator: { !$0.isLetter }).map(String.init)
        let numbers = text.split(whereSeparator: { !asciiDigits.contains($0) }).map(String.init)
        let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                      "october", "november", "december"]
        var month: Int?
        var yearText: String?
        if !words.isEmpty {
            guard words.count == 1, numbers.count == 1, words[0].count >= 3,
                  let index = months.firstIndex(where: { $0.hasPrefix(words[0]) || (words[0] == "sept" && $0 == "september") })
            else { return nil }
            month = index + 1
            yearText = numbers[0]
        } else {
            guard numbers.count == 2 else { return nil }
            if numbers[0].count == 4 {
                yearText = numbers[0]
                month = Int(numbers[1]).flatMap { numbers[1].count <= 2 ? $0 : nil }
            } else {
                guard numbers[0].count <= 2 else { return nil }
                month = Int(numbers[0])
                yearText = numbers[1]
            }
        }
        guard let month, (1...12).contains(month), let yearText, yearText.count == 2 || yearText.count == 4,
              let year = Int(yearText)
        else { return nil }
        let full = year < 100 ? 2000 + year : year
        guard (2000...2099).contains(full) else { return nil }
        return String(format: "%02d/%02d", month, full % 100)
    }

    /// "an Amex" and its lengths, from the first digits.
    static func brand(_ digits: String) -> (name: String, lengths: [Int]) {
        if digits.hasPrefix("34") || digits.hasPrefix("37") { return ("an Amex card", [15]) }
        if digits.hasPrefix("4") { return ("a Visa card", [13, 16, 19]) }
        if let two = Int(digits.prefix(2)), (51...55).contains(two) { return ("a Mastercard", [16]) }
        if let four = Int(digits.prefix(4)), (2221...2720).contains(four) { return ("a Mastercard", [16]) }
        if digits.hasPrefix("36") || digits.hasPrefix("38") || digits.hasPrefix("30") { return ("a Diners card", [14, 16]) }
        return ("a card", Array(13...19))
    }

    static func isAmex(_ digits: String) -> Bool {
        digits.hasPrefix("34") || digits.hasPrefix("37")
    }

    /// The checked values (card number grouped, CVV, expiry as MM/YY) and what is wrong.
    static func check(_ raw: [FieldKey: String]) -> (values: [FieldKey: String], problems: [String]) {
        var values: [FieldKey: String] = [:]
        var problems: [String] = []
        let number = (raw[.cardNumber] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var cardDigits = ""
        if number.isEmpty {
            problems.append("No card number was read.")
        } else if !number.allSatisfy({ asciiDigits.contains($0) || $0 == " " || $0 == "-" || $0 == "." }) {
            problems.append("The card number couldn't be read clearly.")
        } else {
            cardDigits = digits(number)
            let brand = brand(cardDigits)
            if !brand.lengths.contains(cardDigits.count) {
                let expected = brand.lengths.count == 1 ? "\(brand.lengths[0])" : "\(brand.lengths.first ?? 13) to \(brand.lengths.last ?? 19)"
                problems.append("The card number has \(cardDigits.count) digits; \(brand.name) number has \(expected).")
            } else if !Luhn.isValid(cardDigits) {
                problems.append("The card number fails its check digit: a digit was misread, or is wrong in the sheet.")
            } else {
                values[.cardNumber] = DocumentFieldFinder.grouped(cardDigits)
            }
        }
        let cvv = (raw[.cvv] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !cvv.isEmpty {
            let amex = isAmex(cardDigits)
            if !cvv.allSatisfy({ asciiDigits.contains($0) }) {
                problems.append("The CVV couldn't be read clearly.")
            } else if amex && cvv.count != 4 {
                problems.append("An Amex CVV has 4 digits; \(cvv.count) were read.")
            } else if !amex && cvv.count != 3 && !(cardDigits.isEmpty && cvv.count == 4) {
                problems.append("The CVV should have 3 digits; \(cvv.count) were read.")
            } else {
                values[.cvv] = cvv
            }
        }
        let expiryText = (raw[.expiry] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !expiryText.isEmpty {
            if let month = expiry(expiryText) {
                values[.expiry] = month
            } else {
                problems.append("The expiry doesn't read as a month and year.")
            }
        }
        return (values, problems)
    }

    // MARK: Columns

    /// What a column's values are.
    enum ValueKind: Equatable, Sendable {
        case cardNumber, cvv, expiry, day, rowNumber, text, empty
    }

    static func valueKind(_ values: [String]) -> ValueKind {
        let cells = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cells.isEmpty else { return .empty }
        func most(_ test: (String) -> Bool) -> Bool { cells.filter(test).count * 2 >= cells.count }
        if most(looksLikeCardNumber) { return .cardNumber }
        let integers = cells.compactMap { cell in cell.allSatisfy { asciiDigits.contains($0) } ? Int(cell) : nil }
        if integers.count == cells.count, cells.count >= 2,
           zip(integers, integers.dropFirst()).allSatisfy({ $1 == $0 + 1 }) {
            return .rowNumber
        }
        if most({ cell in (3...4).contains(cell.count) && cell.allSatisfy { asciiDigits.contains($0) } }) { return .cvv }
        if most({ expiry($0) != nil }) { return .expiry }
        if most({ cell in (1...2).contains(cell.count) && cell.allSatisfy { asciiDigits.contains($0) } }) { return .day }
        return .text
    }

    /// A heading row: two or more cells the CSV import's heading rules know, and no card number.
    static func isHeading(_ row: [String]) -> Bool {
        let named = row.filter { cell in
            let text = cell.trimmingCharacters(in: .whitespaces)
            return !text.isEmpty && (DocumentCSVImport.guess(text) != .ignore || DocumentCSVImport.isForbidden(text))
        }
        return named.count >= 2 && !row.contains(where: looksLikeCardNumber)
    }

    private static func isNumberColumn(_ column: Column) -> Bool {
        column == .field(.cardNumber) || column == .field(.number)
    }

    private static func isTextColumn(_ column: Column) -> Bool {
        switch column {
        case .title, .person, .kind: return true
        case .field(let key): return [.name, .bank].contains(key)
        case .ignore: return false
        }
    }

    /// The column read from a heading, set right where the values plainly say otherwise: a column
    /// of card numbers is the card number, whatever it is called, and a column of names is not.
    static func headingMapping(_ headers: [String], rows: [[String]]) -> [Column] {
        var mapping = DocumentCSVImport.guessMapping(headers)
        let kinds = headers.indices.map { index in valueKind(rows.map { index < $0.count ? $0[index] : "" }) }
        for index in mapping.indices where !DocumentCSVImport.isForbidden(headers[index]) {
            let kind = kinds[index]
            if kind == .cardNumber, !isNumberColumn(mapping[index]) {
                mapping[index] = .field(.cardNumber)
            } else if isNumberColumn(mapping[index]), kind != .cardNumber, kind != .empty {
                switch kind {
                case .text: mapping[index] = .title
                case .cvv: mapping[index] = .field(.cvv)
                case .expiry: mapping[index] = .field(.expiry)
                default: mapping[index] = .ignore
                }
            }
        }
        return mapping
    }

    /// Columns worked out from the values, for a picture with no heading row. Text columns take
    /// the text columns of the headed pictures, in order, when there are some.
    static func valueMapping(_ rows: [[String]], width: Int, like headed: [Column]?) -> [Column] {
        let kinds = (0..<width).map { index in valueKind(rows.map { index < $0.count ? $0[index] : "" }) }
        var textColumns = (headed ?? []).filter(isTextColumn)
        if textColumns.isEmpty { textColumns = [.title, .field(.name)] }
        var mapping: [Column] = []
        var usedCard = false
        for kind in kinds {
            switch kind {
            case .cardNumber where !usedCard:
                mapping.append(.field(.cardNumber))
                usedCard = true
            case .cvv:
                mapping.append(mapping.contains(.field(.cvv)) ? .ignore : .field(.cvv))
            case .expiry:
                mapping.append(mapping.contains(.field(.expiry)) ? .ignore : .field(.expiry))
            case .text:
                mapping.append(textColumns.isEmpty ? .ignore : textColumns.removeFirst())
            default:
                mapping.append(.ignore)
            }
        }
        return mapping
    }

    /// Whether a mapping fits the values: its card number column holds card numbers, and no other
    /// column does.
    static func fits(_ mapping: [Column], rows: [[String]]) -> Bool {
        for (index, column) in mapping.enumerated() {
            let kind = valueKind(rows.map { index < $0.count ? $0[index] : "" })
            if isNumberColumn(column) != (kind == .cardNumber), kind != .empty { return false }
        }
        return true
    }

    /// A row worth reading: some cell holds digits.
    static func holdsCard(_ row: [String]) -> Bool {
        row.contains { cell in cell.contains { asciiDigits.contains($0) } }
    }

    // MARK: Reading the pictures

    /// The pictures' rows laid out with their columns.
    static func read(_ pictures: [[[String]]]) -> Reading {
        struct Found {
            var picture: Int
            var headers: [String]?
            var rows: [[String]]
            var width: Int
        }
        var found: [Found] = []
        var notTables: [Int] = []
        for (index, rows) in pictures.enumerated() {
            let width = rows.map(\.count).max() ?? 0
            let padded = rows.map { row -> [String] in
                row.map { cell in cell.trimmingCharacters(in: .whitespacesAndNewlines) }
                    + Array(repeating: "", count: width - row.count)
            }
            var headers: [String]?
            var body = padded
            if let heading = padded.firstIndex(where: isHeading),
               !padded[..<heading].contains(where: { $0.contains(where: looksLikeCardNumber) }) {
                headers = padded[heading]
                body = Array(padded[(heading + 1)...])
            }
            // A row with a number in it; the app's own lines around the sheet hold none.
            body = body.filter { row in
                holdsCard(row) && row.filter { !$0.isEmpty }.count >= 2 && !isHeading(row)
            }
            let cardCells = body.filter { $0.contains(where: looksLikeCardNumber) }.count
            let headedCards = headers.map { DocumentCSVImport.guessMapping($0).contains(where: isNumberColumn) } ?? false
            if body.isEmpty || (cardCells == 0 && !headedCards) {
                notTables.append(index)
                continue
            }
            found.append(Found(picture: index, headers: headers, rows: body, width: width))
        }

        var layouts: [Layout] = []
        var bodies: [Body] = []
        // Pictures with a heading row first, so a picture without one can take their columns
        // whichever order he picked them in.
        for item in found where item.headers != nil {
            let headers = item.headers ?? []
            if let same = layouts.firstIndex(where: { $0.headers.map { $0.lowercased() } == headers.map { $0.lowercased() } }) {
                layouts[same].pictures.append(item.picture)
                bodies.append(Body(picture: item.picture, layout: same, rows: item.rows))
            } else {
                layouts.append(Layout(id: layouts.count, headers: headers, mapping: headingMapping(headers, rows: item.rows),
                                      source: .headings, pictures: [item.picture]))
                bodies.append(Body(picture: item.picture, layout: layouts.count - 1, rows: item.rows))
            }
        }
        let headedCount = layouts.count
        for item in found where item.headers == nil {
            if let carried = layouts.prefix(headedCount).firstIndex(where: { $0.headers.count == item.width && fits($0.mapping, rows: item.rows) }) {
                layouts[carried].pictures.append(item.picture)
                bodies.append(Body(picture: item.picture, layout: carried, rows: item.rows))
                continue
            }
            let mapping = valueMapping(item.rows, width: item.width, like: layouts.first?.mapping)
            if let same = layouts.indices.dropFirst(headedCount).first(where: { layouts[$0].mapping == mapping }) {
                layouts[same].pictures.append(item.picture)
                bodies.append(Body(picture: item.picture, layout: same, rows: item.rows))
                continue
            }
            let headers = (0..<item.width).map { "Column \($0 + 1)" }
            layouts.append(Layout(id: layouts.count, headers: headers, mapping: mapping, source: .values, pictures: [item.picture]))
            bodies.append(Body(picture: item.picture, layout: layouts.count - 1, rows: item.rows))
        }
        for index in layouts.indices {
            layouts[index].pictures.sort()
        }
        bodies.sort { $0.picture < $1.picture }
        return Reading(layouts: layouts, bodies: bodies, notTables: notTables, pictureCount: pictures.count)
    }

    /// How many different card numbers the pictures show in rows of a table: two or more is a
    /// sheet of cards.
    static func cardNumberCount(_ pictures: [[[String]]]) -> Int {
        var seen = Set<String>()
        for rows in pictures {
            for row in rows where row.filter({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }).count >= 2 {
                for cell in row where looksLikeCardNumber(cell) {
                    seen.insert(digits(cell))
                }
            }
        }
        return seen.count
    }

    // MARK: The list

    /// The cards in the pictures: one per row, a row in two pictures once, a row cut off at a
    /// picture's edge joined only when the other part is certain.
    static func cards(_ reading: Reading, people: [String], calendar: Calendar) -> [Card] {
        var cards: [Card] = []
        for body in reading.bodies {
            guard body.layout < reading.layouts.count else { continue }
            let layout = reading.layouts[body.layout]
            let lengths = body.rows.map { row in rowValues(row, layout: layout).count }
            let usual = lengths.max() ?? 0
            for (index, row) in body.rows.enumerated() {
                let padded = row + Array(repeating: "", count: max(0, layout.headers.count - row.count))
                let table = DocumentCSVImport.Table(headers: layout.headers, rows: [Array(padded.prefix(layout.headers.count))])
                let result = DocumentCSVImport.drafts(table, mapping: layout.mapping, defaultKind: .card, people: people,
                                                      calendar: calendar)
                guard var draft = result.drafts.first else { continue }
                let raw = rowValues(padded, layout: layout)
                draft.kind = .card
                draft.files = []
                if draft.values[.bank] == nil,
                   let bank = DocumentFieldFinder.named(DocumentFieldFinder.banks, in: [raw[.name], draft.title].compactMap { $0 }.joined(separator: " ")) {
                    draft.set(.bank, bank)
                }
                // A card's own name ("HDFC Millennia") is its title when the sheet has no title column.
                if !layout.mapping.contains(.title), let name = raw[.name], draft.values[.bank] != nil,
                   DocumentFieldFinder.named(DocumentFieldFinder.banks, in: name) != nil {
                    draft.title = name
                } else if !layout.mapping.contains(.title) {
                    draft.title = DocumentTitle.make(.card, values: draft.values)
                }
                let atEdge = index == 0 || index == body.rows.count - 1
                let short = digits(raw[.cardNumber] ?? "").count < 13 || raw.count < usual - 1
                var card = Card(draft: draft, raw: raw, pictures: [body.picture])
                if atEdge && short {
                    card.cutOff = true
                    card.doubts = ["Cut off at the edge of picture \(body.picture + 1): check it against the picture and fill in what's missing."]
                }
                cards.append(card)
            }
        }
        return joined(merged(cards))
    }

    /// The fields a row gives, by the layout, PIN and password columns never read.
    static func rowValues(_ row: [String], layout: Layout) -> [FieldKey: String] {
        var raw: [FieldKey: String] = [:]
        for (index, column) in layout.mapping.enumerated() where index < row.count && index < layout.headers.count {
            guard !DocumentCSVImport.isForbidden(layout.headers[index]) else { continue }
            let value = row[index].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            switch column {
            case .field(let key):
                raw[key == .number ? .cardNumber : key] = value
            default:
                continue
            }
        }
        return raw
    }

    private static func normalized(_ key: FieldKey, _ value: String) -> String {
        switch key {
        case .cardNumber, .cvv: return digits(value)
        case .expiry: return expiry(value) ?? DocumentFacts.normalized(value)
        default: return DocumentFacts.normalized(value)
        }
    }

    /// One card for a row read in two overlapping pictures. Values that disagree are flagged.
    static func merged(_ cards: [Card]) -> [Card] {
        var out: [Card] = []
        var byKey: [String: Int] = [:]
        for card in cards {
            let key: String
            if let digits = card.digits {
                key = "n" + digits
            } else if !card.cutOff {
                key = "r" + card.raw.keys.sorted { $0.rawValue < $1.rawValue }.map { "\($0.rawValue)=\(normalized($0, card.raw[$0] ?? ""))" }.joined(separator: "|")
            } else {
                out.append(card)
                continue
            }
            guard let at = byKey[key] else {
                byKey[key] = out.count
                out.append(card)
                continue
            }
            var kept = out[at]
            for (field, value) in card.raw {
                if let have = kept.raw[field] {
                    if normalized(field, have) != normalized(field, value) {
                        let doubt = "The pictures read the \(field.label.lowercased()) differently: check it against them."
                        if !kept.doubts.contains(doubt) { kept.doubts.append(doubt) }
                    }
                } else {
                    kept.raw[field] = value
                    kept.draft.set(field, value)
                }
            }
            kept.pictures = Array(Set(kept.pictures + card.pictures)).sorted()
            // Whole in one of the pictures: it was not cut off.
            if !kept.cutOff || !card.cutOff {
                kept.cutOff = false
                kept.doubts.removeAll { $0.hasPrefix("Cut off") }
            }
            out[at] = kept
        }
        return out
    }

    /// Whether every value the part shows is in the whole row, two of them at least.
    private static func part(_ part: Card, isIn whole: Card) -> Bool {
        var matched = 0
        for (field, value) in part.raw {
            let have = normalized(field, whole.raw[field] ?? "")
            let seen = normalized(field, value)
            guard !seen.isEmpty else { continue }
            guard !have.isEmpty, have.contains(seen) else { return false }
            if field == .cardNumber && seen.count < 4 { continue }
            matched += 1
        }
        return matched >= 2
    }

    /// A row cut off at a picture's edge: dropped when exactly one whole row in another picture
    /// holds all of it; joined with the other part of it when that part is in another picture, the
    /// two do not disagree, and the card number is whole in one of them and valid; flagged
    /// otherwise.
    static func joined(_ cards: [Card]) -> [Card] {
        var list = cards
        var index = 0
        while index < list.count {
            let card = list[index]
            guard card.cutOff else {
                index += 1
                continue
            }
            let wholes = list.indices.filter { other in
                other != index && !list[other].cutOff && list[other].digits != nil
                    && !Set(list[other].pictures).isSubset(of: card.pictures) && part(card, isIn: list[other])
            }
            if wholes.count == 1 {
                let target = wholes[0]
                list[target].pictures = Array(Set(list[target].pictures + card.pictures)).sorted()
                list.remove(at: index)
                continue
            }
            if wholes.isEmpty {
                let partners = list.indices.filter { other in
                    other != index && list[other].cutOff && Set(list[other].pictures).isDisjoint(with: card.pictures)
                        && combined(card, list[other]) != nil
                }
                if partners.count == 1, let both = combined(card, list[partners[0]]) {
                    let other = partners[0]
                    list[index] = both
                    list.remove(at: other)
                    if other < index { index -= 1 }
                    index += 1
                    continue
                }
            }
            index += 1
        }
        return list
    }

    /// Two parts of one cut row as one card: no value disagrees, the card number is whole in one
    /// part and valid, and each part adds something.
    static func combined(_ first: Card, _ second: Card) -> Card? {
        var raw = first.raw
        for (field, value) in second.raw {
            if let have = raw[field] {
                guard normalized(field, have) == normalized(field, value) else { return nil }
            } else {
                raw[field] = value
            }
        }
        let numberInOne = [first, second].contains { $0.digits != nil }
        guard numberInOne, raw.count > first.raw.count || raw.count > second.raw.count,
              check(raw).problems.isEmpty
        else { return nil }
        var card = first.digits != nil ? first : second
        let other = first.digits != nil ? second : first
        for (field, value) in other.raw where card.raw[field] == nil {
            card.raw[field] = value
            card.draft.set(field, value)
        }
        card.pictures = Array(Set(first.pictures + second.pictures)).sorted()
        card.cutOff = false
        card.doubts = []
        return card
    }
}

/// How the chat talks about pictures of a sheet of cards. No number read from them is ever in
/// these words.
enum SheetCardWords {
    /// "save all cards from these pictures", "save my cards", "import every card": words that ask
    /// for the cards in the pictures. One card ("save this card") is a picture note as before.
    static func asksForCards(_ raw: String) -> Bool {
        let text = raw.lowercased()
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        guard !has("\\b(?:gift|business|visiting|loyalty|membership|boarding|id|pan|aadh?aa?r|voter|sim|memory|sd|report|greeting|birthday|wedding)\\s+cards?\\b")
        else { return false }
        return has("\\bcards\\b") || has("\\b(?:all|every|each)\\b.*\\bcards?\\b")
    }

    static func offer(_ count: Int, pictures: Int) -> String {
        let these = pictures == 1 ? "This picture shows" : "These pictures show"
        return "\(these) a table with \(count) card numbers. Tap Check and save the cards to see them in one list - numbers masked, anything doubtful flagged for you to fix - and save them all with one Yes. Nothing is saved yet, and what was read stays on this iPhone."
    }

    static func spokenOffer(_ count: Int) -> String {
        "I found a table with \(count) cards. Tap Check and save the cards to look them over."
    }

    static func notATable(_ pictures: Int) -> String {
        let that = pictures == 1 ? "That picture doesn't" : "Those pictures don't"
        return "\(that) show a table of cards, so nothing was saved. Send screenshots of the sheet with its card numbers in them, or use Documents > + > Import rows from a CSV."
    }
}