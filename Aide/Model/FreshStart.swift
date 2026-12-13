import Foundation

/// "New topic" or "start over": the owner asks to drop what was being talked about.
enum FreshStart {
    static let phrases = [
        "new topic", "start over", "start again", "start fresh", "fresh start",
        "new conversation", "let's start over", "lets start over",
    ]

    static let reply = "Starting fresh. What can I do for you?"

    /// Said above the first reply after the conversation was started fresh.
    static let notice = "New conversation - earlier messages are no longer remembered."

    /// Nil when the message is not a request to start fresh. Otherwise what follows the request
    /// ("start over, what's due today?" leaves "what's due today?"), empty when nothing does.
    static func request(in text: String) -> String? {
        let message = text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = message.lowercased()
        for phrase in phrases.sorted(by: { $0.count > $1.count }) where lower.hasPrefix(phrase) {
            let rest = message.dropFirst(phrase.count)
            if let next = rest.first, next.isLetter || next.isNumber {
                continue // "start overdue ..." is not "start over".
            }
            // Drop the separator after the request ("start over, ..."), keep the rest as written.
            let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
            let remainder = rest.drop { char in char.unicodeScalars.allSatisfy { separators.contains($0) } }
            return String(remainder).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }
}
