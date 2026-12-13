import Foundation
import FoundationModels

/// Saves a note: a fact in the owner's own words, dated by the day his words name or else today.
///
/// The model only says that a note is wanted and where it starts. What is stored is his message
/// itself: when the model's text is not found word for word in what he said, his own words are
/// kept instead, so a note is never a paraphrase.
struct SaveNoteTool: Tool {
    let name = "saveNote"
    let description = "Saves a note: a fact the owner wants kept, such as \"note: paid the gas bill 1250 on the 3rd\" or \"remember that the plumber is Ravi\"."

    @Generable
    struct Arguments {
        @Guide(description: "The owner's words exactly as written, without \"note:\" or \"remember that\". Do not reword them.")
        var text: String
    }

    let book: NoteBook
    let state: NoteConversationState
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        ToolReplyText.shown(perform(text: arguments.text))
    }

    /// The tool's work, apart from the model's argument type so it can be tested directly.
    func perform(text: String) -> String {
        let words = NoteWords.verbatim(text, message: state.message)
        let shown: String
        switch book.save(words) {
        case .saved(let note, let reading):
            state.saved(note)
            state.show([note])
            shown = NoteReply.saved(note, reading: reading, book: book)
        case .empty:
            shown = NoteReply.empty
        case .failed(let reason):
            shown = NoteReply.saveFailed(reason)
        }
        board.post(shown)
        return shown
    }
}

/// Keeping a note in the owner's own words.
enum NoteWords {
    private static let edges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'\u{201C}\u{201D}\u{2018}\u{2019}"))

    /// The model's `text` as it appears in the owner's `message`, in his spelling and case; or,
    /// when it does not appear there, his message minus the words that asked for a note.
    static func verbatim(_ text: String, message: String?) -> String {
        let trimmed = text.trimmingCharacters(in: edges)
        guard let message, !message.isEmpty else { return trimmed }
        if !trimmed.isEmpty, let range = message.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) {
            return String(message[range])
        }
        return FastPath.noteBody(message) ?? message.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
