import Foundation
import FoundationModels

/// Offers to delete one note, found by words from it, or the note last shown ("delete that
/// note"). Nothing is deleted here: the owner sees the note with Yes and Cancel, and only Yes
/// deletes it (`NoteChanges.confirm`).
struct DeleteNoteTool: Tool {
    let name = "deleteNote"
    let description = "Offers to delete one of the owner's saved notes, found by words from it. The owner must tap Yes before anything is deleted."

    @Generable
    struct Arguments {
        @Guide(description: "Words from the note, for example: gas bill. Leave empty for the note just shown.")
        var words: String?
    }

    let book: NoteBook
    let state: NoteConversationState
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        let result = perform(words: arguments.words)
        if result.offered {
            return ToolReplyText.confirmation(result.text, change: "deleted")
        }
        return ToolReplyText.shown(result.text)
    }

    /// The tool's work, apart from the model's argument type so it can be tested directly.
    func perform(words rawWords: String?) -> (text: String, offered: Bool) {
        let words = rawWords?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let note: Note
        if NoteMatcher.queryWords(words).isEmpty {
            guard let focus = state.focus else {
                return post(NoteReply.deleteNoMatch(""), offered: false)
            }
            note = focus
        } else {
            let matches: [Note]
            do {
                matches = try book.matching(words)
            } catch {
                return post(NoteReply.answer(.failed(error.localizedDescription), book: book).text, offered: false)
            }
            switch matches.count {
            case 0:
                return post(NoteReply.deleteNoMatch(NoteMatcher.queryWords(words).joined(separator: " ")), offered: false)
            case 1:
                note = matches[0]
            default:
                state.show(Array(matches.prefix(5)))
                return post(NoteReply.deleteWhich(matches, subject: words, book: book), offered: false)
            }
        }
        guard state.offer(PendingNoteDelete(note: note)) else {
            return post(NoteReply.oneAtATime, offered: false)
        }
        state.show([note])
        return post(NoteReply.confirmDelete(note, book: book), offered: true)
    }

    private func post(_ text: String, offered: Bool) -> (text: String, offered: Bool) {
        board.post(text)
        return (text, offered)
    }
}

/// Carries out a note delete only after the owner taps Yes, and the Undo of a note just saved.
struct NoteChanges {
    let book: NoteBook
    let state: NoteConversationState

    /// Nil when `id` is not a note delete waiting for an answer.
    func confirm(_ id: UUID) -> String? {
        guard let change = state.takePending(id) else { return nil }
        do {
            guard try book.store.delete(id: change.note.id) else {
                state.forget(change.note.id)
                return NoteReply.alreadyGone
            }
        } catch {
            return "I couldn't delete that note (\(error.localizedDescription)). Nothing was changed."
        }
        state.forget(change.note.id)
        return NoteReply.deleted(change.note, book: book)
    }

    /// Nil when `id` is not a note delete waiting for an answer.
    func cancel(_ id: UUID) -> String? {
        guard state.takePending(id) != nil else { return nil }
        return "Cancelled. Nothing was changed."
    }

    /// Undo on a note just saved: deleted by its id, no question asked.
    func undo(_ noteID: UUID) -> String {
        do {
            let notes = try book.store.all()
            guard let note = notes.first(where: { $0.id == noteID }), try book.store.delete(id: noteID) else {
                return NoteReply.alreadyGone
            }
            state.forget(noteID)
            return NoteReply.undone(note)
        } catch {
            return "I couldn't undo that (\(error.localizedDescription)). The note is still saved."
        }
    }
}
