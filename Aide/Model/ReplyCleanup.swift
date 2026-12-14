import Foundation

/// Checks on the model's own words before the owner sees or hears them.
///
/// The moment a message was sent reaches the model only in its session instructions, never as a
/// line before his message, so there is nothing for it to copy. If it still writes a "[Sent: ...]"
/// line, it is taken out here. And a reply that says a reminder was created, deleted or moved -
/// or tells him to tap Yes - when no tool did any of that this turn is replaced with plain words
/// saying nothing was changed.
enum ReplyCleanup {
    /// Shown when the model's reply was only a copied send-time line.
    static let nothingSaid = "Sorry, I didn't get that. Please say it again."

    /// Shown in place of a reply that claims a reminder change no tool made.
    static let unbackedClaim = "Nothing was created or changed. Please say it again with the reminder's name, for example: delete the call mom one."

    /// Shown in place of "tap Yes" when nothing is waiting for Yes.
    static let noButtons = "Nothing is waiting for Yes, so nothing was changed. Say which reminder, for example: delete the call mom one."

    private static let sentPatterns = [
        // "[Sent: Monday, 14 December 2026 at 11:48 PM, 2026-12-14T23:48 Asia/Kolkata UTC+05:30]"
        "(?m)\\[\\s*sent\\s*:[^\\]\\n]*(?:\\]|$)",
        // The same without its brackets, when it carries a timestamp.
        "(?m)^[ \\t]*sent\\s*:[^\\n]*\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}[^\\n]*$",
    ]

    /// The reply without any copied send-time line.
    static func withoutSentLine(_ reply: String) -> String {
        var text = reply
        for pattern in sentPatterns {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        guard text != reply else { return reply }
        return text
            .replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Says a reminder was (or was not) created, deleted or moved.
    private static let changeClaims = [
        "\\b(?:was|were|is|are|has been|have been|been|wasn't|weren't|isn't|hasn't been|haven't been)\\s+(?:not\\s+|now\\s+|successfully\\s+)?(?:created|set|added|deleted|removed|moved|rescheduled)\\b",
        "\\bi(?:'ve| have)\\s+(?:now\\s+|successfully\\s+)?(?:created|set|added|deleted|removed|moved|rescheduled)\\b",
        "\\b(?:created|deleted|moved|rescheduled) (?:the|a|your) reminder\\b",
    ]

    private static let tapYes = "\\b(?:tap|tapping|press|pressing|click|select)\\s+(?:on\\s+)?(?:the\\s+)?[\"\u{201C}']?yes\\b"

    /// The model's reply, or plain words in its place when it claims what no tool did.
    /// `reminderToolAnswered` is true when a reminder tool's outcome is known this turn;
    /// `waitingForYes` when some change is waiting for its Yes button.
    static func checked(_ reply: String, reminderToolAnswered: Bool, waitingForYes: Bool) -> String {
        let text = withoutSentLine(reply)
        if text.isEmpty {
            return nothingSaid
        }
        let lower = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        func has(_ pattern: String) -> Bool {
            lower.range(of: pattern, options: .regularExpression) != nil
        }
        if !waitingForYes, has(tapYes) {
            return noButtons
        }
        if !reminderToolAnswered, lower.contains("reminder"), changeClaims.contains(where: has) {
            return unbackedClaim
        }
        return text
    }
}
