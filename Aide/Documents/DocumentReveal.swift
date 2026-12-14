import Foundation
import UIKit
import UniformTypeIdentifiers

/// The full numbers after Face ID, for 5 minutes, then hidden again. Every reveal asks Face ID
/// anew; nothing is kept once the window closes.
struct RevealWindow: Equatable {
    static let length: TimeInterval = 5 * 60

    private(set) var secrets: [String: String]?
    private(set) var until: Date?

    init() {}

    mutating func open(_ secrets: [String: String], at now: Date) {
        self.secrets = secrets
        until = now.addingTimeInterval(Self.length)
    }

    mutating func close() {
        secrets = nil
        until = nil
    }

    func isOpen(at now: Date) -> Bool {
        guard let until, secrets != nil else { return false }
        return now < until
    }

    /// The numbers while the window is open; nil once it has closed.
    func shown(at now: Date) -> [String: String]? {
        isOpen(at: now) ? secrets : nil
    }

    /// Seconds left, for the countdown.
    func remaining(at now: Date) -> TimeInterval {
        guard let until, isOpen(at: now) else { return 0 }
        return until.timeIntervalSince(now)
    }
}

/// What Share sends as text: every field, with the numbers in full only while a reveal is open.
enum DocumentShareText {
    static func text(_ document: StoredDocument, revealed: [String: String]?, locale: Locale) -> String {
        var lines = ["\(document.title) (\(document.kind.title), \(document.person == DocumentPeople.me ? "mine" : document.person))"]
        let fields = revealed.map { document.revealedLines($0) } ?? document.shownLines()
        for field in fields where !(revealed == nil && field.label == FieldKey.cvv.label) {
            // The CVV is shared only when he revealed it.
            if field.label == FieldKey.cvv.label, revealed?[FieldKey.cvv.rawValue] == nil { continue }
            lines.append("\(field.label): \(field.value)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Copy for a number: the clipboard keeps it on this iPhone only (not Universal Clipboard) and
/// clears it after 60 seconds.
enum SecureClipboard {
    static let lifetime: TimeInterval = 60

    @MainActor
    static func copy(_ value: String, now: Date = Date()) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: value]],
            options: [.localOnly: true, .expirationDate: now.addingTimeInterval(lifetime)])
    }
}
