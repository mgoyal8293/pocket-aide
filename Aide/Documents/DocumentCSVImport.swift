import Foundation

/// Rows from his Excel sheet, saved as CSV, turned into documents. Each column is mapped to a
/// field (guessed from its heading; he can change it). Rows that look like email passwords are
/// skipped - those belong in Apple's Passwords app - and PIN or password columns are never read.
enum DocumentCSVImport {
    /// Where a column's values go.
    enum Column: Hashable, Sendable {
        case field(FieldKey)
        case kind
        case person
        case title
        case ignore

        var label: String {
            switch self {
            case .field(let key): return key.label
            case .kind: return "Kind"
            case .person: return "Whose"
            case .title: return "Title"
            case .ignore: return "Leave out"
            }
        }

        /// Every choice he may give a column. There is no password or PIN field to pick.
        static let choices: [Column] = [.ignore, .title, .kind, .person] + FieldKey.allCases.map { .field($0) }
    }

    struct Table: Equatable, Sendable {
        var headers: [String]
        var rows: [[String]]
    }

    struct Result: Equatable, Sendable {
        var drafts: [DocumentDraft]
        var skippedPasswords: Int
        var leftOutColumns: [String]

        /// The lines shown after reading the sheet.
        var notes: [String] {
            var lines: [String] = []
            if skippedPasswords > 0 {
                lines.append("Skipped \(skippedPasswords) row\(skippedPasswords == 1 ? "" : "s") that look like email passwords. Friday doesn't keep passwords - keep them in Apple's Passwords app.")
            }
            if !leftOutColumns.isEmpty {
                lines.append("Left out \(leftOutColumns.joined(separator: ", ")): Friday never keeps a PIN or a password.")
            }
            return lines
        }
    }

    // MARK: Reading the file

    /// Reads CSV: quoted values, commas or semicolons, any line ending. The first row is the headings.
    static func table(_ text: String) -> Table? {
        let cleaned = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let firstLine = cleaned.prefix { $0 != "\n" && $0 != "\r" }
        let delimiter: Character = firstLine.filter { $0 == ";" }.count > firstLine.filter { $0 == "," }.count ? ";" : ","
        let rows = parse(cleaned, delimiter: delimiter).filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
        guard let headers = rows.first, rows.count > 1 else { return nil }
        return Table(headers: headers.map { $0.trimmingCharacters(in: .whitespaces) }, rows: Array(rows.dropFirst()))
    }

    static func parse(_ text: String, delimiter: Character = ",") -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var iterator = Array(text).makeIterator()
        var pending: Character? = iterator.next()
        while let character = pending {
            pending = iterator.next()
            if quoted {
                if character == "\"" {
                    if pending == "\"" {
                        field.append("\"")
                        pending = iterator.next()
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(character)
                }
                continue
            }
            switch character {
            case "\"":
                quoted = true
            case delimiter:
                row.append(field)
                field = ""
            case "\n", "\r", "\r\n":
                if character == "\r", pending == "\n" { pending = iterator.next() }
                row.append(field)
                rows.append(row)
                row = []
                field = ""
            default:
                field.append(character)
            }
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }

    // MARK: Columns

    private static func has(_ text: String, _ pattern: String) -> Bool {
        text.lowercased().range(of: pattern, options: .regularExpression) != nil
    }

    /// A column that must never be read: a password or a PIN.
    static func isForbidden(_ header: String) -> Bool {
        has(header, "pass ?word|\\bpwd\\b|\\bpass\\b|passcode|\\bpin\\b|\\bm-?pin\\b|\\bipin\\b|\\botp\\b")
    }

    /// The column's place guessed from its heading.
    static func guess(_ header: String) -> Column {
        if isForbidden(header) { return .ignore }
        let rules: [(String, Column)] = [
            ("cvv|cvc", .field(.cvv)),
            ("card ?(?:no|num|number)|^card$|credit card|debit card", .field(.cardNumber)),
            ("a/?c ?(?:no|num)|account ?(?:no|num)|^account$", .field(.accountNumber)),
            ("ifsc", .field(.ifsc)),
            ("branch", .field(.branch)),
            ("policy", .field(.policyNumber)),
            ("insurer|insurance company", .field(.insurer)),
            ("statement", .field(.statementDay)),
            ("due", .field(.dueDay)),
            ("expir|valid|exp\\b", .field(.expiry)),
            ("aadh?aa?r|\\bpan\\b|passport ?(?:no|num)?|licen[cs]e|voter|id ?(?:no|num)|document ?(?:no|num)|^number$", .field(.number)),
            ("consumer|connection|customer id", .field(.consumerNumber)),
            ("amount|premium|paid", .field(.amount)),
            ("birth|dob", .field(.dateOfBirth)),
            ("bank", .field(.bank)),
            ("issue", .field(.issued)),
            ("bill date|^date$", .field(.billDate)),
            ("period|month|year", .field(.period)),
            ("type|category|kind|^document$", .kind),
            ("person|member|owner|whose|holder|family|for$", .person),
            ("title|description|label|item|details", .title),
            ("name", .field(.name)),
        ]
        for (pattern, column) in rules where has(header, pattern) {
            return column
        }
        return .ignore
    }

    static func guessMapping(_ headers: [String]) -> [Column] {
        headers.map(guess)
    }

    // MARK: Rows

    /// A row with an email address and a password - in a password column, or a cell or kind that
    /// says so.
    static func looksLikeEmailPassword(_ row: [String], headers: [String]) -> Bool {
        let hasEmail = row.contains { $0.range(of: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", options: .regularExpression) != nil }
        let passwordCell = zip(headers, row).contains { header, value in
            isForbidden(header) && has(header, "pass|pwd") && !value.trimmingCharacters(in: .whitespaces).isEmpty
        }
        let saysPassword = row.contains { has($0, "pass ?word|\\bpwd\\b") }
        let saysEmailAccount = row.contains { has($0, "^(?:e-?mail|gmail|outlook|hotmail|yahoo)(?: account| login| id)?$") }
        return hasEmail && (passwordCell || saysPassword || saysEmailAccount)
    }

    /// The drafts from the sheet, one per row he will confirm, and what was skipped.
    static func drafts(_ table: Table, mapping: [Column], defaultKind: DocumentKind?, people: [String],
                       calendar: Calendar) -> Result {
        var drafts: [DocumentDraft] = []
        var skipped = 0
        let leftOut = table.headers.filter(isForbidden)
        for row in table.rows {
            if looksLikeEmailPassword(row, headers: table.headers) {
                skipped += 1
                continue
            }
            var values: [FieldKey: String] = [:]
            var kindText = ""
            var person = DocumentPeople.me
            var title = ""
            var words: [String] = []
            for (index, column) in mapping.enumerated() where index < row.count && !isForbidden(table.headers[index]) {
                let value = row[index].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { continue }
                switch column {
                case .field(let key):
                    values[key] = key == .cardNumber ? DocumentFieldFinder.grouped(value.filter(\.isNumber)) : value
                    words.append(value)
                case .kind:
                    kindText = value
                    words.append(value)
                case .person:
                    person = people.first { FuzzyWords.close($0.lowercased(), value.lowercased()) } ?? value
                case .title:
                    title = value
                    words.append(value)
                case .ignore:
                    continue
                }
            }
            guard !values.isEmpty || !title.isEmpty else { continue }
            let headerHint = zip(table.headers, mapping).filter { $0.1 == .field(.number) }.map(\.0).joined(separator: " ")
            let kind = DocumentIntake.acceptedKind(kindText) ?? DocumentIntake.kind(inWords: kindText)
                ?? DocumentIntake.kind(inWords: headerHint + " " + title) ?? (values[.cardNumber] != nil ? .card : nil)
                ?? defaultKind ?? .other
            // A number column filled for a card is its card number.
            if kind == .card, values[.cardNumber] == nil, let number = values[.number] {
                values[.cardNumber] = DocumentFieldFinder.grouped(number.filter(\.isNumber))
                values[.number] = nil
            }
            if kind == .bankAccount, values[.accountNumber] == nil, let number = values[.number] {
                values[.accountNumber] = number
                values[.number] = nil
            }
            let ownWords = (words + values.values).joined(separator: "\n")
            drafts.append(DocumentDraft(kind: kind, kindIsGuess: false, person: person,
                                        title: title.isEmpty ? DocumentTitle.make(kind, values: values) : title,
                                        values: values, unsure: [], readText: "", words: ownWords, files: [],
                                        problem: nil, sourceName: nil))
        }
        return Result(drafts: drafts, skippedPasswords: skipped, leftOutColumns: leftOut)
    }
}
