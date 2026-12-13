import Foundation
import FoundationModels

/// Answers a question about the past from the saved notes: "when did I last buy oil", "what was
/// the electricity consumption last month". The answer is built in code from the notes found,
/// quoting each one with its date; when nothing matches it says so and never guesses.
struct FindNotesTool: Tool {
    let name = "findNotes"
    let description = "Looks in the owner's saved notes to answer a question about the past, such as \"when did I last buy oil\" or \"what was the electricity consumption last month\"."

    @Generable
    struct Arguments {
        @Guide(description: "What the owner is asking about, in their words, for example: buy oil, or: electricity consumption")
        var subject: String

        @Guide(description: "The time words the owner used, exactly, for example: last month, or: in November. Leave empty if none.")
        var period: String?
    }

    let book: NoteBook
    let state: NoteConversationState
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        ToolReplyText.shown(perform(subject: arguments.subject, period: arguments.period))
    }

    /// The tool's work, apart from the model's argument type so it can be tested directly.
    func perform(subject: String, period: String?) -> String {
        let answer = NoteReply.answer(book.find(subject: subject, period: period), book: book)
        state.show(answer.shown)
        board.post(answer.text)
        return answer.text
    }
}
