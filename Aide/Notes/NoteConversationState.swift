import Foundation

/// A note delete waiting for the owner to tap Yes or Cancel. Nothing is deleted until Yes.
struct PendingNoteDelete: Equatable, Sendable {
    let id: UUID
    let note: Note

    init(id: UUID = UUID(), note: Note) {
        self.id = id
        self.note = note
    }
}

/// What the conversation remembers about notes, in code: the note last shown (so "when was
/// that?" and "delete that note" mean it), the owner's message this turn (so a note is saved in
/// his words even if the model rewords them), the notes shown and saved this turn (for their
/// Share and Undo buttons), and the one delete waiting for Yes.
final class NoteConversationState: @unchecked Sendable {
    private let lock = NSLock()
    private var _focus: Note?
    private var _message: String?
    private var _shownThisTurn: [Note] = []
    private var _savedThisTurn: Note?
    private var _pending: PendingNoteDelete?
    private var _offeredThisTurn: PendingNoteDelete?
    /// Whether the last reply showed a note, so "that" can still mean it.
    private var _lastReplyShowedNote = false
    private var _dateQuestion: PictureDateQuestion?
    private var _documentOffer: PictureDocumentOffer?

    init() {}

    /// "This looks like a card - save it in Documents instead?", waiting for Yes or Cancel.
    var documentOffer: PictureDocumentOffer? {
        lock.lock(); defer { lock.unlock() }
        return _documentOffer
    }

    func setDocumentOffer(_ offer: PictureDocumentOffer?) {
        lock.lock(); defer { lock.unlock() }
        _documentOffer = offer
    }

    /// The offer with this id, answered now: it is asked only once.
    func takeDocumentOffer(_ id: UUID) -> PictureDocumentOffer? {
        lock.lock(); defer { lock.unlock() }
        guard let offer = _documentOffer, offer.id == id else { return nil }
        _documentOffer = nil
        return offer
    }

    /// "When does it expire?" asked about a picture note saved with a reminder request but no
    /// date: his next message is read as the answer.
    var dateQuestion: PictureDateQuestion? {
        lock.lock(); defer { lock.unlock() }
        return _dateQuestion
    }

    func setDateQuestion(_ question: PictureDateQuestion?) {
        lock.lock(); defer { lock.unlock() }
        _dateQuestion = question
    }

    /// The note "when was that?" means: the note last shown, but only while the reply just
    /// before showed it. Once the conversation has moved on - to a reminder, say - nil, and the
    /// question is the model's to answer from the running summary.
    var noteJustShown: Note? {
        lock.lock(); defer { lock.unlock() }
        return _lastReplyShowedNote ? _focus : nil
    }

    /// A reply that showed no note (a Yes or Cancel on a reminder, say): "that" no longer means
    /// the note.
    func moveOn() {
        lock.lock(); defer { lock.unlock() }
        _lastReplyShowedNote = false
    }

    /// The note last shown on its own, or first in the last answer.
    var focus: Note? {
        lock.lock(); defer { lock.unlock() }
        return _focus
    }

    /// The owner's message being answered now.
    var message: String? {
        lock.lock(); defer { lock.unlock() }
        return _message
    }

    var pending: PendingNoteDelete? {
        lock.lock(); defer { lock.unlock() }
        return _pending
    }

    /// Starts a turn: remembers the owner's message and forgets what the last turn showed.
    func beginTurn(message: String) {
        lock.lock(); defer { lock.unlock() }
        _message = message
        _shownThisTurn = []
        _savedThisTurn = nil
        _offeredThisTurn = nil
    }

    /// Notes shown in a reply this turn, in the order shown. The first becomes "that".
    func show(_ notes: [Note]) {
        lock.lock(); defer { lock.unlock() }
        for note in notes where !_shownThisTurn.contains(where: { $0.id == note.id }) {
            _shownThisTurn.append(note)
        }
        if let first = notes.first {
            _focus = first
        }
    }

    func saved(_ note: Note) {
        lock.lock(); defer { lock.unlock() }
        _savedThisTurn = note
    }

    /// What this turn showed and saved, for the reply's buttons.
    func takeTurn() -> (shown: [Note], saved: Note?, offered: PendingNoteDelete?) {
        lock.lock(); defer { lock.unlock() }
        let taken = (_shownThisTurn, _savedThisTurn, _offeredThisTurn)
        _lastReplyShowedNote = !_shownThisTurn.isEmpty
        _shownThisTurn = []
        _savedThisTurn = nil
        _offeredThisTurn = nil
        return taken
    }

    /// Holds a delete for confirmation. One per reply, as for reminders.
    @discardableResult
    func offer(_ change: PendingNoteDelete) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard _offeredThisTurn == nil else { return false }
        _pending = change
        _offeredThisTurn = change
        _focus = change.note
        return true
    }

    func takePending(_ id: UUID) -> PendingNoteDelete? {
        lock.lock(); defer { lock.unlock() }
        guard let pending = _pending, pending.id == id else { return nil }
        _pending = nil
        return pending
    }

    /// A note was deleted: it is no longer "that".
    func forget(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        if _focus?.id == id { _focus = nil }
    }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        _focus = nil
        _message = nil
        _shownThisTurn = []
        _savedThisTurn = nil
        _pending = nil
        _offeredThisTurn = nil
        _lastReplyShowedNote = false
        _dateQuestion = nil
        _documentOffer = nil
    }
}

/// A picture note whose picture showed a card or ID number, offered once to Documents. The full
/// text read and the picture are held here, in memory only, so Yes can keep the number behind
/// Face ID; the note itself holds the number masked.
struct PictureDocumentOffer: Equatable, Sendable {
    let id: UUID
    let noteID: UUID
    /// The kind Documents reads the number as.
    let found: DocumentKind
    /// The text read from the pictures, in full.
    let readText: String
    /// His words, in full.
    let words: String
    let pictures: [Data]

    init(id: UUID = UUID(), noteID: UUID, found: DocumentKind, readText: String, words: String, pictures: [Data]) {
        self.id = id
        self.noteID = noteID
        self.found = found
        self.readText = readText
        self.words = words
        self.pictures = pictures
    }

    /// "This looks like a card - save it in Documents instead?"
    var question: String {
        "This looks like \(SensitiveText.noun(found)) - save it in Documents instead?"
    }
}

/// The one short question asked when a reminder was wanted for a picture note but no date was
/// found in the picture or his words.
struct PictureDateQuestion: Equatable, Sendable {
    let noteID: UUID
    let ask: ReminderAsk
}

/// The note last shown, as a line in the running summary each new session is given, so "when
/// was that?" or "delete it" after a note answer is understood.
enum NoteSummary {
    static func line(_ note: Note, locale: Locale) -> String {
        if let picture = note.picture {
            let facts = PictureNoteFacts.checked(picture.facts, picture: picture.recognisedText, words: picture.words,
                                                 savedDay: note.savedDay, dayFirst: PictureNoteFacts.readsDayFirst(locale))
            var parts = ["a note saved with a picture, \"\(ConversationSummary.short(note.text, ConversationSummary.titleLength))\""]
            if let code = facts.code { parts.append("code \(code.text)") }
            if let date = facts.date {
                parts.append("\(date.kind.label.lowercased()) \(NoteDateText.label(NoteSpan(day: date.day), locale: locale))")
            }
            if picture.reminder != nil { parts.append("with a reminder") }
            return "The note last shown (\"that\"): " + parts.joined(separator: ", ") + "."
        }
        return "The note last shown (\"that\"): dated \(NoteDateText.label(note.when, locale: locale)) - \"\(ConversationSummary.short(note.text, ConversationSummary.turnLength))\"."
    }

    /// `summary` with the note-last-shown line added, or the line alone under the summary's heading.
    /// `note` is `NoteConversationState.noteJustShown`, so the line is there only while the note
    /// is what the conversation is on.
    static func adding(_ note: Note?, to summary: String?, locale: Locale) -> String? {
        guard let note else { return summary }
        let base = summary ?? "What has been said so far, kept by the app:"
        return base + "\n" + line(note, locale: locale)
    }
}
