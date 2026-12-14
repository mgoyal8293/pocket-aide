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
    /// Where a picture note's pictures are kept; they go with the note.
    var images: NoteImageStore?

    /// Nil when `id` is not a note delete waiting for an answer.
    func confirm(_ id: UUID) -> String? {
        confirmDelete(id)?.text
    }

    /// The delete after Yes, and the note as it was stored, for offering to delete its reminder.
    func confirmDelete(_ id: UUID) -> (text: String, deleted: Note?)? {
        guard let change = state.takePending(id) else { return nil }
        let stored = ((try? book.store.all()) ?? []).first { $0.id == change.note.id } ?? change.note
        do {
            guard try book.store.delete(id: change.note.id) else {
                state.forget(change.note.id)
                return (NoteReply.alreadyGone, nil)
            }
        } catch {
            return ("I couldn't delete that note (\(error.localizedDescription)). Nothing was changed.", nil)
        }
        if let picture = stored.picture {
            images?.delete(picture.images)
        }
        state.forget(change.note.id)
        return (NoteReply.deleted(stored, book: book), stored)
    }

    /// Nil when `id` is not a note delete waiting for an answer.
    func cancel(_ id: UUID) -> String? {
        guard state.takePending(id) != nil else { return nil }
        return "Cancelled. Nothing was changed."
    }

    /// Undo on a note just saved: deleted by its id, no question asked.
    func undo(_ noteID: UUID) -> String {
        undoNote(noteID).text
    }

    /// Undo, and the note as it was, so a reminder made with it can be removed too.
    func undoNote(_ noteID: UUID) -> (text: String, removed: Note?) {
        do {
            let notes = try book.store.all()
            guard let note = notes.first(where: { $0.id == noteID }), try book.store.delete(id: noteID) else {
                return (NoteReply.alreadyGone, nil)
            }
            if let picture = note.picture {
                images?.delete(picture.images)
                state.setDateQuestion(nil)
            }
            state.forget(noteID)
            return (NoteReply.undone(note), note)
        } catch {
            return ("I couldn't undo that (\(error.localizedDescription)). The note is still saved.", nil)
        }
    }
}
