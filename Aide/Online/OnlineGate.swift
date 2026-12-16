import Foundation

/// Decides, in code and conservatively, when Friday's own rules only half understand a request,
/// so it goes to the online model before a rule can take it the wrong way ("can you check if any
/// credit card bill is unpaid in my emails" has "credit card", which Documents would answer).
///
/// A request is half understood when it names two or more of Friday's areas - mail, documents,
/// reminders, notes, contacts, messages, photos, news, medicines - and does not start with a
/// command that settles which one it is ("remind me ...", "note: ...", "WhatsApp Neha ...").
enum OnlineGate {
    private static let areas: [(String, [String])] = [
        ("mail", ["\\b(?:mails?|e-?mails?|gmail|inbox)\\b"]),
        ("documents", ToolRouter.documentsCues),
        ("reminders", ["\\bremind", "\\breminders?\\b"]),
        ("notes", ["\\bnotes?\\b"]),
        ("contacts", ["\\bcontacts?\\b", "\\bphone ?numbers?\\b"]),
        ("messages", ["\\bwhats ?app\\b", "\\bsms\\b", "\\bimessage\\b"]),
        ("photos", ["\\bphotos?\\b", "\\bpictures?\\b", "\\bpics?\\b", "\\bscreen ?shots?\\b", "\\balbums?\\b", "\\bselfies?\\b", "\\bvideos?\\b"]),
        ("news", ["\\bnews\\b", "\\bheadlines?\\b"]),
        ("medicines", ["\\bmedicin", "\\bmeds?\\b", "\\btablets?\\b", "\\bpills?\\b"]),
    ]

    /// Starts that say which area the request is for, whatever else it names.
    /// Any number of the lead-in words the reminder reader itself skips ("can you", "hey friday",
    /// "pls just") may come first.
    private static let settledStart = "^(?:(?:please|pls|plz|kindly|can|could|would|will|you|u|hey|hi|friday|ok|okay|and|also|so|then|now|just)[ ,]+)*(?:remind me\\b|remind us\\b|wake me\\b|(?:add|set|create|make|put) (?:a |an |one )?(?:new )?reminder\\b|note\\b|notes?:|note down\\b|remember\\b|whats ?app\\b|text\\b|message\\b|send (?:a |an )?(?:whats ?app|text|message|sms)\\b|search (?:the )?(?:web|internet|online)\\b|google\\b|web:|(?:send (?:an? )?)?e-?mail\\b)"

    /// The areas the request names.
    static func areasNamed(_ message: String) -> [String] {
        let text = normalized(message)
        return areas.filter { _, cues in
            cues.contains { text.range(of: $0, options: .regularExpression) != nil }
        }.map(\.0)
    }

    /// Whether the request goes online before Friday's rules answer it.
    static func halfUnderstood(_ message: String) -> Bool {
        let text = normalized(message)
        guard text.range(of: settledStart, options: .regularExpression) == nil else { return false }
        return areasNamed(message).count >= 2
    }

    /// Words that lean on what was just said ("delete it", "what about tomorrow?", "send his number
    /// to Neha"): only then are the last turn or two sent with it.
    static func isFollowUp(_ message: String) -> Bool {
        let text = normalized(message)
        let leans = "\\b(?:it|that|this|those|these|them|they|he|she|him|her|his|hers|its|one|ones|same|again)\\b"
        let starts = "^(?:and|so|then|also|ok|okay|but|no|actually)\\b|^(?:what|how) about\\b"
        return text.range(of: leans, options: .regularExpression) != nil
            || text.range(of: starts, options: .regularExpression) != nil
    }

    private static func normalized(_ message: String) -> String {
        message.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
