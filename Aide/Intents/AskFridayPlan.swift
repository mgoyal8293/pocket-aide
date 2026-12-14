import Foundation

/// What "Ask Friday" does with a request and its outcome, in plain code so it can be tested
/// without App Intents.
enum AskFridayPlan {
    /// What the intent does once the chat has answered.
    enum Step: Equatable {
        /// Show and say the reply, without opening Friday.
        case reply(dialog: String, shown: String)
        /// The reply asks Yes or Cancel: Friday is opened on that question and nothing is done
        /// from the intent.
        case openForConfirm(dialog: String, shown: String)
        /// The reply opens WhatsApp or the message composer, or asks which contact with buttons:
        /// Friday is opened, and the chat opens the message once it is in front.
        case openForMessage(dialog: String, shown: String)
    }

    static let askDialog = "What would you like?"
    static let busy = "Friday is still answering your last message. Try again in a moment."
    static let confirmInApp = "Answer Yes or Cancel in Friday."

    /// The request as said, or nil when nothing was said.
    static func request(from raw: String?) -> String? {
        let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    /// Whether Friday must be in front before this request runs: iOS asks for Reminders and Photos
    /// access only with the app open, so until it has been answered once, a request that may
    /// touch them runs with Friday opened.
    static func needsAppFirst(_ request: String, remindersUndecided: Bool, photosUndecided: Bool = false) -> Bool {
        let domains = ToolRouter.domains(for: request)
        return (remindersUndecided && domains.contains(.reminders))
            || (photosUndecided && domains.contains(.photos))
    }

    static func step(for outcome: AskOutcome) -> Step {
        switch outcome {
        case .answered(let shown, let spoken):
            return .reply(dialog: spoken, shown: shown)
        case .needsConfirm(let question, let spoken):
            // Said aloud title first and without the year; shown in full.
            let said = SpokenReply.line(for: spoken ?? question) ?? question
            return .openForConfirm(dialog: said + " " + confirmInApp, shown: question)
        case .needsApp(let shown, let spoken):
            return .openForMessage(dialog: spoken, shown: shown)
        case .busy:
            return .reply(dialog: busy, shown: busy)
        }
    }
}
