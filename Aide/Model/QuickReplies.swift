import Foundation

/// Short messages answered in code, before any model turn, so a small model cannot turn them into
/// an action or a made-up fact: "ok" and "thanks", a pocket press ("asdfg"), what Friday cannot
/// reach (office mail, his SMS), and what Friday can do.
enum QuickReplies {
    /// "ok", "thanks", "👍": acknowledged, and nothing is done.
    static func acknowledgement(_ text: String) -> String? {
        let words = YesWords.normalized(text)
        let acks: Set<String> = [
            "ok", "okay", "k", "kk", "okk", "okie", "ok thanks", "okay thanks", "thanks", "thank you", "thanks a lot",
            "thank u", "thx", "ty", "cool", "great", "nice", "fine", "alright", "all right", "got it", "noted", "sure",
            "good", "perfect", "awesome", "hmm", "hm", "ohh", "oh", "ok cool", "super", "thik hai", "theek hai", "accha",
            "achha", "good night", "gn", "good morning", "haha", "lol", "haha ok",
        ]
        if acks.contains(words) {
            if words.hasPrefix("good night") || words == "gn" { return "Good night." }
            if words == "good morning" { return "Good morning." }
            return words.contains("thank") || words == "thx" || words == "ty" ? "You're welcome." : "Okay."
        }
        // Only emoji: "👍", "🙏".
        let scalars = text.unicodeScalars.filter { !$0.properties.isWhitespace }
        if !scalars.isEmpty, scalars.allSatisfy({ $0.properties.isEmojiPresentation || $0.properties.isEmoji && $0.value > 0x2000 }) {
            return "👍"
        }
        return nil
    }

    /// A pocket press: one run of letters along a single keyboard row ("asdfg", "qwerty").
    static func isGibberish(_ text: String) -> Bool {
        let word = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard word.count >= 4, word.count <= 14, word.allSatisfy({ $0.isLetter }) else { return false }
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        if rows.contains(where: { row in word.allSatisfy { row.contains($0) } }) { return true }
        // No vowel at all in a long run ("sdfghjk").
        return word.count >= 6 && !word.contains(where: { "aeiouy".contains($0) })
    }

    static let didNotGetThat = "I didn't get that. Say it again, or tell me what you'd like me to do."

    /// What Friday is not connected to, said plainly instead of a made-up answer.
    static func outOfReach(_ text: String) -> String? {
        let lower = " " + YesWords.normalized(text).replacingOccurrences(of: "'", with: "") + " "
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        if has(" (office|work|company) (outlook|mail|email|e-mail|inbox|teams|calendar) ") || has(" (outlook|teams) ") && has(" office | work ") {
            return "Your office accounts (Outlook and Teams) aren't connected to Friday, so I can't read them. Connecting them is your call to make."
        }
        if has(" (read|check|show|open) (my )?(last |latest |new |recent )?(sms|text messages|texts|imessages?) ") || has(" (my|last|latest) sms ") {
            return "iOS doesn't let apps read your SMS or iMessages, so I can't see them. I can open a message for you to send, though."
        }
        if has(" (read|check|show) (my )?(last |latest |new )?whatsapp( messages| chats?)? ") {
            return "WhatsApp doesn't let other apps read your chats, so I can't see them. I can open WhatsApp with a message for you to send."
        }
        return nil
    }

    /// "what can you do", "help": what Friday really does today.
    static func capabilities(_ text: String) -> String? {
        let words = YesWords.normalized(text).replacingOccurrences(of: "'", with: "")
        let asks: Set<String> = ["what can you do", "what all can you do", "what do you do", "help", "what are your features",
                                 "how can you help", "how can you help me", "what can i ask you", "what can you do for me"]
        guard asks.contains(words) else { return nil }
        return """
            Here's what I can do today:
            • Reminders - set them (once or repeating), list them, move, rename or delete them, after you say Yes.
            • Notes - save a note, find it later by asking, add to it, share it.
            • Pictures - save a screenshot as a note (with a reminder from a date on it), or put photos into albums.
            • Contacts - find a number, save a new contact.
            • Messages - open WhatsApp or Messages with your words filled in; you tap Send.
            • Medicines - your doses, what's left, and refill reminders.
            • Mail - what you missed across your accounts, find or open a mail, send one after you say Yes, see who sends the most and clear it to Trash after you say Yes.
            • News and quick answers from the web, with the links they came from.
            """
    }

    /// "petrol price today", "SBI customer care number", "india match score", "wat is the dolar
    /// rate", "timings of sharma sweets": a look-up worded without a question, sent to the web.
    static func webLookup(_ text: String) -> String? {
        let lower = " " + text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: CharacterSet(charactersIn: "?!.").union(.whitespaces)) + " "
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        guard !has(" (my|me|i|remind|reminder|note|notes|medicine|tablet|whatsapp|text|msg|call|delete|move|save|add) ") else { return nil }
        let lookups = " (price|prices|rate|rates|score|scores|customer care|helpline|toll free|toll-free|timings?|opening hours|"
            + "share price|stock price|exchange rate|gold rate|petrol|diesel|dollar|dolar|usd|euro|result|results|live score) "
        guard has(lookups) else { return nil }
        // "wat is", "wats": typed fast.
        var question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        question = question.replacingOccurrences(of: "(?i)^wat ", with: "what ", options: .regularExpression)
            .replacingOccurrences(of: "(?i)\\bdolar\\b", with: "dollar", options: .regularExpression)
        return question
    }

    /// "can I take crocin with telma", "is it safe to take X with Y": a medical question, which is
    /// answered only from a fetched source and always sends him to his doctor.
    static func medicalQuestion(_ text: String) -> String? {
        let lower = text.lowercased()
        guard lower.range(of: "\\b(can i|should i|is it safe to|safe to) (take|have|eat|drink|mix)\\b.+\\b(with|and|after|before)\\b", options: .regularExpression) != nil
        else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let askYourDoctor = "Please check with your doctor or pharmacist before taking them together."

    /// Whether the text holds an ID or card number: a PAN, an Aadhaar number, or a card number.
    static func holdsIDNumber(_ text: String) -> Bool {
        let patterns = [
            "\\b[A-Z]{5}[0-9]{4}[A-Z]\\b",               // PAN
            "\\b[2-9][0-9]{3}\\s?[0-9]{4}\\s?[0-9]{4}\\b",   // Aadhaar
            "\\b[0-9]{4}[ -]?[0-9]{4}[ -]?[0-9]{4}[ -]?[0-9]{1,7}\\b", // a card number, in groups of four
        ]
        return patterns.contains { text.uppercased().range(of: $0, options: .regularExpression) != nil }
    }

    /// Said instead of saving an ID number in a plain note: documents with Face ID are not built yet.
    static let protectedOnly = "That looks like an ID or card number, so I haven't saved it in a plain note or repeated it here - notes aren't protected. Friday doesn't have a protected place for documents yet; keep it in your documents app until then."
}
