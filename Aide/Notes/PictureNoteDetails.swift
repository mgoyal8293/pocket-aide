import Foundation

/// Where a fact on a picture note was read: the text in the picture, or the owner's own words.
enum FactSource: String, Codable, Hashable, Sendable {
    case picture
    case words
}

/// What a date on an item is: when it expires, how long it is valid, when it is due, or only a date.
enum ItemDateKind: String, Codable, Hashable, Sendable {
    case expires
    case validTill
    case due
    case date

    /// "Expires", for the line under the item.
    var label: String {
        switch self {
        case .expires: return "Expires"
        case .validTill: return "Valid till"
        case .due: return "Due"
        case .date: return "Date"
        }
    }

    /// "expires", for "3 days before it expires".
    var event: String {
        switch self {
        case .expires, .validTill: return "it expires"
        case .due: return "it's due"
        case .date: return "that date"
        }
    }
}

/// The reminder Friday made for a picture note, by its Reminders identifier.
struct LinkedReminder: Codable, Hashable, Sendable {
    let id: String
    let title: String
    let due: Date
}

/// A note saved from a picture: the picture kept in the app's own storage, his words as he gave
/// them, the text read from the picture on the phone, and what code found in that text and his
/// words - a code, an amount, a date - with the reminder made for it.
///
/// Every code, amount and date here was found by code in `recognisedText` or `words`, and is
/// checked against them again before a reply shows it (`PictureNoteFacts.checked`).
struct PictureNoteDetails: Codable, Hashable, Sendable {
    /// File names in `NoteImageStore`.
    var images: [String]
    /// His message, verbatim.
    var words: String
    /// The text Vision read from the pictures, as read.
    var recognisedText: String
    /// Why nothing was read, when reading did not finish ("it took too long").
    var readProblem: String?
    /// "coupon", "bill", "ticket"... - what kind of item it is.
    var kind: String?
    var code: String?
    var codeFrom: FactSource?
    var amount: String?
    var amountFrom: FactSource?
    var date: NoteDay?
    var dateKind: ItemDateKind?
    /// The date exactly as written where it was found ("31 Dec", "31/12/2026").
    var datePhrase: String?
    var dateFrom: FactSource?
    var reminder: LinkedReminder?
    /// The kind of number the picture showed - a card, Aadhaar, PAN, passport or bank account
    /// number. It is kept here masked to its last 4, and the picture and its text stay out of
    /// the notes copy.
    var heldBack: DocumentKind?
    /// Something in the picture's text looked like a card or ID number - even one that failed its
    /// check - and was masked to its last 4; the picture stays out of the notes copy.
    var numbersMasked: Bool?

    init(images: [String], words: String, recognisedText: String, readProblem: String? = nil,
         kind: String? = nil, facts: ItemFacts = ItemFacts(), reminder: LinkedReminder? = nil) {
        self.images = images
        self.words = words
        self.recognisedText = recognisedText
        self.readProblem = readProblem
        self.kind = kind
        self.reminder = reminder
        self.facts = facts
    }

    /// The code, amount and date together.
    var facts: ItemFacts {
        get {
            var facts = ItemFacts()
            if let code, let codeFrom { facts.code = FoundText(text: code, source: codeFrom) }
            if let amount, let amountFrom { facts.amount = FoundText(text: amount, source: amountFrom) }
            if let date, let datePhrase, let dateFrom {
                facts.date = FoundDate(day: date, kind: dateKind ?? .date, phrase: datePhrase, source: dateFrom)
            }
            return facts
        }
        set {
            code = newValue.code?.text
            codeFrom = newValue.code?.source
            amount = newValue.amount?.text
            amountFrom = newValue.amount?.source
            date = newValue.date?.day
            dateKind = newValue.date?.kind
            datePhrase = newValue.date?.phrase
            dateFrom = newValue.date?.source
        }
    }
}
