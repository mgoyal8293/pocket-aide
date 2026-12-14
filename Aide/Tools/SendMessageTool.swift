import Foundation
import FoundationModels

/// Opens WhatsApp or the message composer with the owner's words filled in, for a wording the
/// code did not read itself. The words must be found exactly in his own message (or be the
/// message last opened, for "send it to Priya too"); the model never writes them.
struct SendMessageTool: Tool {
    let name = "sendMessage"
    let description = "Opens WhatsApp or Messages to a contact with the owner's words filled in, for the owner to tap send."

    @Generable
    struct Arguments {
        @Guide(description: "Who to send it to: the contact's name as the owner said it.")
        var to: String
        @Guide(description: "whatsapp, or text for Messages.")
        var app: String
        @Guide(description: "The words to send, copied exactly from the owner's message. Empty to resend the message last sent.")
        var words: String?
    }

    let desk: MessageDesk
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        let output = await perform(to: arguments.to, app: arguments.app, words: arguments.words)
        board.post(output.text)
        desk.state.noteTurn(output)
        return ToolReplyText.shown(output.text)
    }

    /// The tool's work, apart from the model's argument type so it can be tested directly.
    func perform(to: String, app: String, words: String?) async -> MessageOutput {
        let last = desk.state.last
        let channel: MessageChannel = app.lowercased().contains("whats")
            ? .whatsApp
            : (app.trimmingCharacters(in: .whitespaces).isEmpty ? last?.channel ?? .messages : .messages)
        let said = desk.state.message
        let text: String
        if let given = words.flatMap(MessageWords.verbatim) {
            guard said.contains(given) || given == last?.text else {
                return MessageOutput(text: Self.notHisWords, spoken: "I couldn't take your words exactly as you said them.")
            }
            text = given
        } else if let last {
            text = last.text
        } else {
            return await desk.deliver(channel, who: ContactWords.queryText(to), words: nil)
        }
        return await desk.deliver(channel, who: ContactWords.queryText(to), words: text)
    }

    static let notHisWords = "I couldn't take your words exactly as you said them, so nothing was opened. Say it like this: WhatsApp Rahul I'm running late."
}
