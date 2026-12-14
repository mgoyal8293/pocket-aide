import Foundation

/// One saved document. Everything here may be shown on screen and searched: the sensitive fields
/// are not in it, only their last 4 characters. The full values live sealed apart from it
/// (`DocumentStore.secrets`).
struct StoredDocument: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var kind: DocumentKind
    /// "me", or someone from his family list.
    var person: String
    var title: String
    /// Plain fields, by `FieldKey` raw value.
    var fields: [String: String]
    /// The last 4 characters of each sensitive field, by `FieldKey` raw value. The CVV has none.
    var lastFour: [String: String]
    /// The scan, picture or PDF kept with it.
    var files: [DocumentFile]
    /// The text read from it, with every sensitive number masked, for finding it by its words.
    var readText: String
    /// When it, or a card, runs out.
    var expiry: Date?
    /// For a bill: the day it is for, for "water bill for November".
    var billDate: Date?
    var addedAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), kind: DocumentKind, person: String, title: String, fields: [String: String] = [:],
         lastFour: [String: String] = [:], files: [DocumentFile] = [], readText: String = "",
         expiry: Date? = nil, billDate: Date? = nil, addedAt: Date, updatedAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.person = person
        self.title = title
        self.fields = fields
        self.lastFour = lastFour
        self.files = files
        self.readText = readText
        self.expiry = expiry
        self.billDate = billDate
        self.addedAt = addedAt
        self.updatedAt = updatedAt ?? addedAt
    }

    func field(_ key: FieldKey) -> String? {
        fields[key.rawValue]
    }

    /// Whether a sensitive field is saved.
    func hasSecret(_ key: FieldKey) -> Bool {
        lastFour[key.rawValue] != nil
    }

    /// The day of the month a card's payment is due, when saved.
    var dueDay: Int? {
        field(.dueDay).flatMap { Int($0.filter(\.isNumber)) }.flatMap { (1...31).contains($0) ? $0 : nil }
    }

    var statementDay: Int? {
        field(.statementDay).flatMap { Int($0.filter(\.isNumber)) }.flatMap { (1...31).contains($0) ? $0 : nil }
    }

    /// Every field as shown without Face ID: plain ones as saved, sensitive ones masked.
    func shownLines() -> [(label: String, value: String)] {
        var lines: [(label: String, value: String)] = []
        for key in kind.fields where key != .name || field(.name) != nil {
            if key.isSensitive {
                if key == .cvv {
                    if lastFour[key.rawValue] != nil { lines.append((key.label, SensitiveText.hiddenCVV)) }
                } else if let last = lastFour[key.rawValue] {
                    lines.append((key.label, "•••• " + last))
                }
            } else if let value = field(key), !value.isEmpty {
                lines.append((key.label, value))
            }
        }
        // Fields from another kind's form (a kind changed after saving) are still shown.
        for key in FieldKey.allCases where !kind.fields.contains(key) {
            if key.isSensitive, key != .cvv, let last = lastFour[key.rawValue] {
                lines.append((key.label, "•••• " + last))
            } else if !key.isSensitive, let value = field(key), !value.isEmpty {
                lines.append((key.label, value))
            }
        }
        return lines
    }

    /// Every field with the sensitive ones in full, after Face ID.
    func revealedLines(_ secrets: [String: String]) -> [(label: String, value: String)] {
        shownLines().map { line -> (label: String, value: String) in
            guard let key = FieldKey.allCases.first(where: { $0.label == line.label }), key.isSensitive,
                  let value = secrets[key.rawValue]
            else { return line }
            return (label: line.label, value: value)
        }
    }
}

struct DocumentFile: Codable, Equatable, Hashable, Sendable {
    enum FileType: String, Codable, Sendable {
        case pdf, image
    }

    /// The file's name in the store.
    var name: String
    var type: FileType
}

/// Whose documents are kept: "me" and the family list he edits ("brother", "Mom", "Priya").
final class DocumentPeople: @unchecked Sendable {
    static let me = "me"
    static let key = "documentPeople"

    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// A list kept in memory only, for tests.
    static func temporary(_ people: [String] = []) -> DocumentPeople {
        let defaults = UserDefaults(suiteName: "friday-people-\(UUID().uuidString)")!
        let list = DocumentPeople(defaults: defaults)
        list.set(people)
        return list
    }

    /// "me" first, then the family in the order he added them.
    var all: [String] {
        lock.lock(); defer { lock.unlock() }
        let saved = defaults.stringArray(forKey: Self.key) ?? []
        return [Self.me] + saved.filter { $0.lowercased() != Self.me }
    }

    func set(_ people: [String]) {
        lock.lock(); defer { lock.unlock() }
        var seen = Set<String>()
        let cleaned = people
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.lowercased() != Self.me && seen.insert($0.lowercased()).inserted }
        defaults.set(cleaned, forKey: Self.key)
    }

    func add(_ person: String) {
        set(Array(all.dropFirst()) + [person])
    }

    func remove(_ person: String) {
        set(Array(all.dropFirst()).filter { $0.lowercased() != person.lowercased() })
    }

    /// "my" for him, "brother's" for anyone else.
    static func possessive(_ person: String) -> String {
        if person.lowercased() == me { return "your" }
        return person.hasSuffix("s") ? "\(person)'" : "\(person)'s"
    }
}
