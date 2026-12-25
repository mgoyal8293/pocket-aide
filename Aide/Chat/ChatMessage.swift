import Foundation

/// One line in the conversation.
struct ChatMessage: Identifiable, Equatable {
    enum Role: Equatable {
        case owner
        case aide
        case notice
    }

    /// Yes and Cancel on a reply that asks before deleting or moving a reminder.
    struct Confirmation: Equatable {
        enum State: Equatable {
            case waiting
            case confirmed
            case cancelled
            /// A newer request replaced it before it was answered.
            case expired
        }

        let changeID: UUID
        var state: State = .waiting
    }

    /// Undo under a reply that saved a note.
    struct Undo: Equatable {
        let noteID: UUID
        var used = false
    }

    let id = UUID()
    let role: Role
    let text: String
    var confirmation: Confirmation?
    /// Buttons under the reply: a medicine to open, or Refill, Change dosage, Update quantity.
    var actions: [ChatAction] = []
    /// Notes shown in the reply, each with a Share button.
    var sharedNotes: [SharedNote] = []
    var undo: Undo?
    /// News stories shown under the reply, each opening its article in Safari.
    var news: [NewsCard] = []
    /// What is read aloud instead of the text, when the reply set one (news: "Here are 6 stories.").
    var spoken: String?
    /// The pages a web answer came from, shown under it and opened in Safari; never spoken.
    var links: [WebLink] = []
    /// Contacts shown under the reply, each with Call, Message and Edit.
    var contacts: [ContactCard] = []
    /// Undo under a reply that saved a contact or added a detail to one.
    var contactUndo: ContactUndoButton?
    /// "Which Rahul?": a button per contact or number, and the one tapped.
    var messageChoices: [MessageChoice] = []
    var chosenMessageChoice: UUID?
    /// The message this reply opens in WhatsApp or Messages, with a button to open it again.
    var messageSend: MessageSend?
    /// Thumbnails of the photos a reply is about, or of pictures given in the chat, with the count.
    var photos: PhotoStrip?
    /// Undo under a reply that added or moved photos.
    var photoUndo: PhotoUndoButton?
    /// Notes saved with a picture, each with its picture, its code and a Copy button.
    var pictureNotes: [PictureNoteCard] = []
    /// Documents found, each with its numbers masked; tapping one opens it, where Reveal and
    /// Share are.
    var documents: [DocumentCard] = []
    /// An "Open Documents" button under the reply.
    var opensDocuments = false
    /// A "Check and save the cards" button that opens the import of the pictures of a sheet.
    var opensSheetImport = false
    /// Undo under a reply that moved mail to Trash or archived it.
    var mailUndo: MailUndoButton?
}

/// Undo under a mail cleanup: the cleanup it reverses, and whether it was used.
struct MailUndoButton: Equatable {
    let token: UUID
    var used = false
}

/// Undo under a contact reply: the change it reverses, and whether it was used.
struct ContactUndoButton: Equatable {
    let token: UUID
    var used = false
}

/// Undo under a photo reply: the add or move it reverses, and whether it was used.
struct PhotoUndoButton: Equatable {
    let token: UUID
    var used = false
}

/// A note as a reply shows it: what the Share button hands to the share sheet, and its label.
struct SharedNote: Identifiable, Equatable, Sendable {
    let id: UUID
    let text: String
    let label: String

    init(_ note: Note, locale: Locale) {
        id = note.id
        text = NoteReply.shareText(note, locale: locale)
        label = "Share note from " + NoteDateText.short(note.when, locale: locale)
    }
}

/// A reply from Friday: its text, the change waiting for Yes when it asks for one, and whether
/// the conversation was started fresh before it (asked for, or after a long gap).
struct AideReply: Equatable, Sendable {
    var text: String
    var confirmation: UUID?
    var startedFresh = false
    /// Notes the reply shows, for their Share buttons.
    var sharedNotes: [SharedNote] = []
    /// The note the reply saved, for its Undo button.
    var undoNote: UUID?
    /// Buttons to show under the reply.
    var actions: [ChatAction] = []
    /// Set on the first medicine added: iOS is asked for notifications once the reply, which
    /// says why, has been shown.
    var asksNotificationPermission = false
    /// News stories the reply shows as cards.
    var news: [NewsCard] = []
    /// What is read aloud instead of the text, when the text is not meant to be read: for news,
    /// only "Here are 6 stories."
    var spoken: String?
    /// The pages a web answer came from.
    var links: [WebLink] = []
    /// Contacts the reply shows as cards.
    var contacts: [ContactCard] = []
    /// The contact change the reply's Undo reverses.
    var undoContact: UUID?
    /// "Which Rahul?": the choices to tap.
    var messageChoices: [MessageChoice] = []
    /// The message to open in WhatsApp or Messages once the reply is shown.
    var messageSend: MessageSend?
    /// The photos the reply shows as a strip of thumbnails.
    var photos: PhotoStrip?
    /// The photo change the reply's Undo reverses.
    var undoPhotos: UUID?
    /// Notes saved with a picture that the reply shows as cards.
    var pictureNotes: [PictureNoteCard] = []
    /// Documents the reply shows as cards, numbers masked.
    var documents: [DocumentCard] = []
    /// Whether the reply offers to open Documents.
    var opensDocuments = false
    /// The card a typed or spoken "yes" or "no" answered, so its buttons show the answer.
    var answeredCard: UUID?
    var answeredYes = false
    /// The mail cleanup a typed "undo" straight after this reply reverses.
    var undoMail: UUID?
    /// Whether the reply offers the import of the pictures of a sheet of cards.
    var opensSheetImport = false
}

extension AideReply {
    init(_ output: DocumentOutput, startedFresh: Bool) {
        self.init(text: output.text, startedFresh: startedFresh, spoken: output.spoken,
                  documents: output.cards, opensDocuments: output.opensDocuments)
    }

    init(_ output: PhotoOutput, startedFresh: Bool) {
        self.init(text: output.text, confirmation: output.confirmation, startedFresh: startedFresh,
                  spoken: output.spoken, photos: output.strip, undoPhotos: output.undo)
    }

    init(_ output: PictureNoteOutput, startedFresh: Bool) {
        self.init(text: output.text, confirmation: output.confirmation, startedFresh: startedFresh,
                  undoNote: output.undoNote, spoken: output.spoken, pictureNotes: output.cards)
    }

    init(_ output: MailOutput, startedFresh: Bool) {
        self.init(text: output.text, confirmation: output.confirmation, startedFresh: startedFresh,
                  spoken: output.spoken, links: output.links, messageChoices: output.choices)
        undoMail = output.undo
    }

    init(_ output: MessageOutput, startedFresh: Bool) {
        self.init(text: output.text, startedFresh: startedFresh, spoken: output.spoken,
                  messageChoices: output.choices, messageSend: output.send)
    }

    init(_ output: ContactOutput, startedFresh: Bool) {
        self.init(text: output.text, startedFresh: startedFresh, spoken: output.spoken,
                  contacts: output.cards, undoContact: output.undo)
    }

    init(_ output: MedicineOutput, startedFresh: Bool) {
        self.init(
            text: output.text,
            confirmation: output.confirmation,
            startedFresh: startedFresh,
            actions: output.actions,
            asksNotificationPermission: output.asksNotificationPermission
        )
    }
}
