import Foundation

/// Where a message goes: WhatsApp's click-to-chat link, or the system message composer (SMS or
/// iMessage, whichever Messages picks).
enum MessageChannel: Equatable, Sendable {
    case whatsApp
    case messages

    /// "WhatsApp", "Messages".
    var appName: String {
        switch self {
        case .whatsApp: return "WhatsApp"
        case .messages: return "Messages"
        }
    }
}

/// A send request as read in code. Nothing here is ever reworded: every piece is a range of the
/// owner's own message.
enum MessageCommand: Equatable, Sendable {
    /// "WhatsApp Rahul I'm running late". `who` is set when the wording separates the name from
    /// the words ("send Rahul a WhatsApp saying ..."); otherwise `rest` holds both, as said, and
    /// is split against the contacts' names (`MessageWords.split`).
    case send(MessageChannel, who: String?, rest: String)
    /// "send it to Priya too": the message last sent, to someone else. `channel` nil keeps the
    /// one used last.
    case again(MessageChannel?, to: String)
}

/// Reads "WhatsApp Rahul I'm running late", "text mom I'll call later", "message Rahul see you
/// soon" and their longer forms. Anything it cannot read completely is left to the rest of Friday.
///
/// "Message" alone means the message composer (Messages); "on WhatsApp" or "a WhatsApp" means
/// WhatsApp.
enum MessageWords {
    private static let lead = "^(?:please |can you |could you )?(?:please )?"
    private static let whatsApp = "whats ?app"
    private static let textWord = "(?:text|sms|imessage|msg)"
    /// What may stand between the name and the words: "saying", ":", ",", "-".
    private static let joiner = "(?:\\s*[:,\\-]\\s*|\\s+saying\\s+|\\s+that says\\s+|\\s+)"

    /// Each pattern: its channel, and whether its first group is the name alone (`true`) or
    /// the name and the words together (`false`).
    private static let patterns: [(String, MessageChannel, Bool)] = [
        (lead + "send (?:a )?message to (.+?) on \(whatsApp)\(joiner)(.+)$", .whatsApp, true),
        (lead + "send (?:a |an )?\(whatsApp)(?: message)? to (.+)$", .whatsApp, false),
        (lead + "send (.+?) (?:a |an )?\(whatsApp)(?: message)?\(joiner)(.+)$", .whatsApp, true),
        (lead + "(?:message|text) (.+?) on \(whatsApp)\(joiner)(.+)$", .whatsApp, true),
        (lead + "\(whatsApp) (.+)$", .whatsApp, false),
        (lead + "send (?:a |an )?\(textWord)(?: message)? to (.+)$", .messages, false),
        (lead + "send (.+?) (?:a |an )\(textWord)(?: message)?\(joiner)(.+)$", .messages, true),
        (lead + "send (?:a )?message to (.+)$", .messages, false),
        (lead + "send (.+?) a message\(joiner)(.+)$", .messages, true),
        (lead + "\(textWord) (.+)$", .messages, false),
        (lead + "message (.+)$", .messages, false),
        // "tell neha I'll be late": a message, unless he asks for it to be rewritten first.
        (lead + "tell (?!me\\b|us\\b|him\\b|her\\b|them\\b)(.+?)(?<!nicely|politely|formally|properly|better)$", .messages, false),
    ]

    private static let againPatterns = [
        "^(?:and |also |now |ok |okay )?(?:please )?(?:send|forward) (?:it|that|this|the same(?: message)?|the message|that message)(?: also)? to (.+?)(?: too| as well| also)?(?: on (\(whatsApp)|text|sms|imessage|messages))?(?: too| as well| also)?$",
        "^(?:and |also |now )?(?:please )?(\(whatsApp)|text|message) (?:it|that|the same(?: message)?) to (.+?)(?: too| as well| also)?$",
    ]

    /// Words of the command itself, never part of a name ("send a message to Rahul on ...").
    private static let commandWords: Set<String> = ["a", "an", "message", "text", "sms", "to", "on", "whatsapp", "whats", "app"]

    /// Words that never name a recipient.
    private static let notNames: Set<String> = ["me", "myself", "it", "that", "this", "them", "him", "her", "us", "you"]

    static func command(_ raw: String) -> MessageCommand? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // Matching ignores case and curly apostrophes; the pieces are cut from the original, so
        // his words keep their own case and punctuation.
        let matchable = text.replacingOccurrences(of: "\u{2019}", with: "'")
        if let again = again(text, matchable: matchable) {
            return again
        }
        for (pattern, channel, namesFirst) in patterns {
            guard let groups = captures(pattern, in: matchable, original: text) else { continue }
            if namesFirst {
                guard groups.count == 2, let who = groups[0], let words = groups[1] else { continue }
                let name = ContactWords.queryText(who)
                guard isRecipient(name), ContactWords.isName(name),
                      !name.lowercased().split(separator: " ").contains(where: { commandWords.contains(String($0)) })
                else { continue }
                return .send(channel, who: name, rest: words)
            }
            guard let rest = groups.first ?? nil else { continue }
            let firstWord = rest.split(whereSeparator: \.isWhitespace).first.map { String($0).lowercased() } ?? ""
            guard !notNames.contains(firstWord.trimmingCharacters(in: CharacterSet(charactersIn: ":,"))) else { return nil }
            return .send(channel, who: nil, rest: rest)
        }
        return nil
    }

    private static func again(_ text: String, matchable: String) -> MessageCommand? {
        let bare = text.trimmingCharacters(in: CharacterSet(charactersIn: ".!?").union(.whitespaces))
        let bareMatchable = matchable.trimmingCharacters(in: CharacterSet(charactersIn: ".!?").union(.whitespaces))
        if let groups = captures(againPatterns[0], in: bareMatchable, original: bare), let who = groups[0] {
            let name = ContactWords.queryText(who)
            guard isRecipient(name) else { return nil }
            return .again(groups.count > 1 ? groups[1].map(channel) : nil, to: name)
        }
        if let groups = captures(againPatterns[1], in: bareMatchable, original: bare), groups.count == 2,
           let word = groups[0], let who = groups[1] {
            let name = ContactWords.queryText(who)
            guard isRecipient(name) else { return nil }
            return .again(channel(word), to: name)
        }
        return nil
    }

    private static func channel(_ word: String) -> MessageChannel {
        word.lowercased().replacingOccurrences(of: " ", with: "") == "whatsapp" ? .whatsApp : .messages
    }

    private static func isRecipient(_ name: String) -> Bool {
        !name.isEmpty && !notNames.contains(name.lowercased()) && name.split(separator: " ").count <= 4
    }

    // MARK: Who, and what to say

    /// Splits "Rahul Verma I'm running late" into who and the words. The longest opening run of
    /// one to four words that names a contact (`names` holds each contact's name, company and
    /// note) is the name; failing that, a ":" "," "-" or "saying" after the first words; failing
    /// that, the first word. `text` is nil when nothing follows the name.
    static func split(_ rest: String, names: [String]) -> (who: String, text: String?) {
        let words = wordRanges(rest)
        guard !words.isEmpty else { return ("", nil) }
        let known = names.map(nameWords)
        let longest = min(4, words.count)
        for count in stride(from: longest, through: 1, by: -1) {
            let candidate = String(rest[words[0].lowerBound..<words[count - 1].upperBound])
            let wanted = nameWords(ContactWords.queryText(candidate.trimmingCharacters(in: CharacterSet(charactersIn: ":,-"))))
            guard !wanted.isEmpty else { continue }
            if known.contains(where: { name in wanted.allSatisfy(name.contains) }) {
                return (ContactWords.queryText(clean(candidate)), wordsToSend(after: words[count - 1].upperBound, in: rest))
            }
        }
        // No contact named: a separator he typed marks the end of the name.
        for count in 1...longest {
            let end = words[count - 1].upperBound
            let word = rest[words[count - 1]]
            let after = rest[end...]
            if word.hasSuffix(":") || word.hasSuffix(",")
                || after.hasPrefix(" - ") || after.lowercased().hasPrefix(" saying ") {
                let who = String(rest[words[0].lowerBound..<end])
                return (ContactWords.queryText(clean(who)), wordsToSend(after: end, in: rest))
            }
        }
        return (ContactWords.queryText(clean(String(rest[words[0]]))), wordsToSend(after: words[0].upperBound, in: rest))
    }

    /// His words after the name, exactly as written: only the joining "saying", ":", "," or "-"
    /// and the whitespace around them are dropped, and one pair of quotes around the whole.
    static func wordsToSend(after index: String.Index, in rest: String) -> String? {
        var text = Substring(rest[index...]).drop(while: \.isWhitespace)
        for joiner in [":", ",", "-", "\u{2013}", "\u{2014}"] where text.hasPrefix(joiner) {
            text = text.dropFirst(joiner.count).drop(while: \.isWhitespace)
            break
        }
        for joiner in ["saying ", "that says "] where text.lowercased().hasPrefix(joiner) {
            text = text.dropFirst(joiner.count).drop(while: \.isWhitespace)
            break
        }
        return verbatim(String(text))
    }

    /// The words to send: whitespace at either end and one pair of quotes around the whole
    /// taken off, nothing else touched. Nil when nothing is left.
    static func verbatim(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairs: [(Character, Character)] = [("\"", "\""), ("\u{201C}", "\u{201D}"), ("'", "'"), ("\u{2018}", "\u{2019}")]
        for (open, close) in pairs where text.count >= 2 && text.first == open && text.last == close {
            let inner = String(text.dropFirst().dropLast())
            // 'Rahul's here' is left alone: the quote must not also be inside.
            if !inner.contains(open) && !inner.contains(close) {
                text = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            break
        }
        return text.isEmpty ? nil : text
    }

    // MARK: Text

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":,-")))
    }

    private static func nameWords(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "'s", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func wordRanges(_ text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard !text[index].isWhitespace else {
                index = text.index(after: index)
                continue
            }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace {
                index = text.index(after: index)
            }
            ranges.append(start..<index)
        }
        return ranges
    }

    /// The capture groups of a whole-text, case-insensitive match on `matchable`, cut from
    /// `original` (the same text but for curly apostrophes, so the ranges agree).
    private static func captures(_ pattern: String, in matchable: String, original: String) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: matchable, range: NSRange(matchable.startIndex..., in: matchable))
        else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: original).map { String(original[$0]) }
        }
    }
}
