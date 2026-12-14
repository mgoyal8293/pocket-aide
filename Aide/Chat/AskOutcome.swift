import Foundation

/// What came of a request made outside the chat screen (the Action Button), read from the lines
/// the chat added for it.
enum AskOutcome: Equatable, Sendable {
    /// Friday answered: what to show, and what to say aloud.
    case answered(shown: String, spoken: String)
    /// The reply asks Yes or Cancel before a delete, move or removal. Nothing has been changed;
    /// the question waits in the chat with its buttons. `spoken` is the question as read aloud
    /// ("buy medicine, today at 2:27 AM. Delete it?"), when the reply set one.
    case needsConfirm(question: String, spoken: String? = nil)
    /// The reply opens WhatsApp or the message composer, or asks which contact or number with
    /// buttons: either needs Friday in front. Nothing has been sent.
    case needsApp(shown: String, spoken: String)
    /// The chat was still answering an earlier message, so this one was not sent.
    case busy

    /// The outcome from the messages one request added to the chat: its own message, maybe the
    /// new-conversation line, and the reply or notice.
    init(added: [ChatMessage]) {
        if let reply = added.last(where: { $0.role == .aide }) {
            if reply.confirmation?.state == .waiting {
                self = .needsConfirm(question: reply.text, spoken: reply.spoken)
                return
            }
            if reply.messageSend != nil || !reply.messageChoices.isEmpty {
                self = .needsApp(shown: reply.text, spoken: Self.spokenLine(reply.spoken ?? reply.text))
                return
            }
            self = .answered(shown: Self.shown(reply), spoken: Self.spokenLine(reply.spoken ?? reply.text))
            return
        }
        // No reply: the model was unavailable for a message that needs it, and the chat showed
        // why in a notice instead.
        if let notice = added.last(where: { $0.role == .notice }) {
            self = .answered(shown: notice.text, spoken: Self.spokenLine(notice.text))
            return
        }
        self = .answered(shown: Self.nothing, spoken: Self.nothing)
    }

    static let nothing = "Friday had no reply to that."

    /// The reply as the panel shows it. News keeps its stories under the reply rather than in
    /// its text, so each headline is listed with its source and age, as published.
    static func shown(_ reply: ChatMessage) -> String {
        guard !reply.news.isEmpty else { return reply.text }
        let stories = reply.news.map { "\u{2022} \($0.headline) (\($0.byline))" }
        return ([reply.text] + stories).joined(separator: "\n")
    }

    /// What is read aloud: as in the chat, a list's count line, a short reply in full, and for a
    /// long reply only that it is shown.
    static func spokenLine(_ text: String) -> String {
        SpokenReply.line(for: text) ?? "Here's what I found."
    }
}
