import Foundation

/// A typed or spoken answer to the card on screen: "yes", "haan, delete karo", "no leave it",
/// "cancel". Only a message that is nothing but the answer counts; "yes and remind me at 5" is a
/// new request.
enum YesWords {
    private static let yes: Set<String> = [
        "yes", "y", "yeah", "yea", "yep", "yup", "yes please", "yes do it", "do it", "go ahead", "confirm",
        "confirmed", "sure", "yes sure", "ok yes", "okay yes", "yes go ahead", "please do", "haan", "han", "ha",
        "haan ji", "ji haan", "haanji", "yes delete it", "yes delete", "delete it yes", "haan delete karo",
        "haan karo", "kar do", "haan kar do", "yes move it", "yes change it", "yes save it", "yes add it",
        "absolutely", "correct", "right", "yes thats right", "yes that's right", "affirmative",
    ]

    private static let no: Set<String> = [
        "no", "n", "nope", "nah", "cancel", "cancel it", "cancel that", "no cancel", "no leave it", "leave it",
        "no thanks", "no thank you", "not now", "dont", "don't", "do not", "nahi", "nahin", "na", "chhodo",
        "chodo", "rehne do", "no dont", "no don't", "keep it", "no keep it", "never mind", "nevermind", "stop",
        "forget it", "no forget it", "skip", "skip it", "leave", "leave that",
    ]

    static func isYes(_ text: String) -> Bool {
        yes.contains(normalized(text))
    }

    static func isNo(_ text: String) -> Bool {
        no.contains(normalized(text))
    }

    static func normalized(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: ",", with: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?").union(.whitespacesAndNewlines))
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}
