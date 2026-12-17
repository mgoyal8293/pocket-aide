import Foundation

/// One file of conversation scenarios: every scenario for one capability, converted from the QA
/// catalogue with its ids kept. The files live in `Aide/Conversation/Scenarios` and are read by
/// `ScenarioRunner`, in the unit tests (with the scripted stand-in model) and on the phone's
/// self-test screen (with the real on-device model).
///
/// Every text expectation is a regular expression matched without regard to case.
struct ScenarioFile: Codable, Sendable {
    /// "Reminders - create", as the catalogue's section heading names it.
    var capability: String
    var scenarios: [Scenario]
}

struct Scenario: Codable, Sendable, Identifiable {
    /// "S-001": stable, from the catalogue.
    var id: String
    /// "P1", "P2" or "P3".
    var priority: String
    /// The catalogue marks this exact shape as already failed on the owner's phone.
    var failedOnPhone: Bool?
    /// A short name, from the catalogue's heading.
    var title: String
    /// "run" (the default), "pending" (its capability is not on main yet: not run, not counted)
    /// or "disputed" (its expectation is wrong or impossible on iOS: run, and counted as failed).
    var status: String?
    /// Why it is pending or disputed.
    var reason: String?
    /// What only the phone can judge about it (his voice, Face ID, the real model), for the report.
    var phoneOnly: String?
    /// The clock at turn 1 as yyyy-MM-dd'T'HH:mm, when not the catalogue's Tue 15 Dec 2026 10:00.
    var clock: String?
    var setup: ScenarioSetup?
    var turns: [ScenarioTurn]

    var runStatus: ScenarioStatus {
        ScenarioStatus(rawValue: status ?? "run") ?? .run
    }

    /// Whether some turn is answered by the model rather than by code: those are the ones the
    /// phone's Conversation check replays through the real on-device model.
    var needsModel: Bool {
        turns.contains { $0.model != nil }
    }
}

enum ScenarioStatus: String, Sendable {
    case run
    case pending
    case disputed
}

/// What exists before turn 1. Turns marked `warmup` build the rest (a list just shown, a reminder
/// just created) through the real request path.
struct ScenarioSetup: Codable, Sendable {
    struct Reminder: Codable, Sendable {
        var id: String
        var title: String
        /// yyyy-MM-dd'T'HH:mm, or yyyy-MM-dd for a day with no time; nil for no date.
        var due: String?
        /// "daily", "weekdays", "weekly:2" (1 is Sunday), "monthly:30", "yearly:2-14".
        var `repeat`: String?
        var completed: Bool?
    }

    struct Note: Codable, Sendable {
        var text: String
        /// When it was saved, yyyy-MM-dd'T'HH:mm; the day before the clock when nil.
        var saved: String?
    }

    struct Contact: Codable, Sendable {
        var id: String?
        var given: String
        var family: String?
        var phones: [String]?
        var emails: [String]?
        var company: String?
        var note: String?
    }

    struct Medicine: Codable, Sendable {
        var name: String
        var quantity: Double
        var morning: Double?
        var afternoon: Double?
        var lunch: Double?
        var dinner: Double?
    }

    struct Source: Codable, Sendable {
        var title: String
        var url: String
        var text: String
    }

    struct Story: Codable, Sendable {
        var title: String
        var url: String
        var summary: String?
    }

    struct Photo: Codable, Sendable {
        var id: String
        /// "screenshot", "video", "selfie".
        var kinds: [String]?
        /// yyyy-MM-dd'T'HH:mm; the clock when nil.
        var created: String?
    }

    struct Album: Codable, Sendable {
        var title: String
        var members: [String]?
    }

    /// A made-up Gmail: the accounts signed in and the messages in them. Never real mail.
    struct Mail: Codable, Sendable {
        struct Account: Codable, Sendable {
            var address: String
            /// Google ended this sign-in.
            var signedOut: Bool?
        }

        struct Message: Codable, Sendable {
            var id: String
            /// The account's address; the first account when nil.
            var account: String?
            /// "HDFC Bank <alerts@bank.example>".
            var from: String
            var subject: String
            var snippet: String?
            var body: String?
            /// Minutes before the clock it arrived; 60 when nil.
            var ago: Int?
            /// Gmail's labels; ["INBOX"] when nil.
            var labels: [String]?
        }

        /// Many made-up messages from one sender, for counting and clearing: ids "<id>-1" up to
        /// "<id>-<count>", the newest `ago` minutes before the clock and each next one `every`
        /// minutes older.
        struct Many: Codable, Sendable {
            var id: String
            var account: String?
            var from: String
            var subject: String
            var count: Int
            var ago: Int?
            var every: Int?
            var labels: [String]?
        }

        var accounts: [Account]
        var messages: [Message]?
        var many: [Many]?
    }

    /// A saved document: its kind (a `DocumentKind` raw value: "pan", "passport", "card"), whose
    /// ("me" when nil, or a name from `people`), its title, its plain fields and the numbers kept
    /// sealed (both by `FieldKey` raw value: "bank", "dueDay", "number", "cardNumber"), and when it
    /// expires, yyyy-MM-dd.
    struct Document: Codable, Sendable {
        var kind: String
        var person: String?
        var title: String
        var fields: [String: String]?
        var secrets: [String: String]?
        var expiry: String?
    }

    var reminders: [Reminder]?
    /// His family list for documents ("Papa", "Bhaiya"); "me" is always on it.
    var people: [String]?
    var documents: [Document]?
    /// "granted" (the default), "denied", "restricted".
    var reminderAccess: String?
    /// Saving, deleting and moving reminders fails, as when Reminders refuses a write.
    var reminderWriteFails: Bool?
    var notes: [Note]?
    var contacts: [Contact]?
    var medicines: [Medicine]?
    /// What any web search finds.
    var web: [Source]?
    /// No network: every web search and news fetch fails.
    var offline: Bool?
    /// What every news feed holds.
    var news: [Story]?
    var photos: [Photo]?
    var albums: [Album]?
    /// "full" (the default), "limited", "denied".
    var photoAccess: String?
    /// The text read from any picture given in the chat.
    var pictureText: String?
    var mail: Mail?
    /// The online understanding: "on" (an account and token set, a scripted online model answering
    /// as each turn's `online` says) or "no-token" (nothing set). Nil: not there at all, as in every
    /// scenario written before it.
    var online: String?
}

/// What the scripted online models answer this turn, if the request goes online: the first model
/// (Gemma 4), then the second (Llama 4 Scout). Each is the model's words (JSON, or anything else),
/// "timeout" (it never answers in time) or "error" (Cloudflare refuses or is down); nil is "error".
struct ScenarioOnline: Codable, Sendable {
    var first: String?
    var second: String?
}

/// One turn: something he says or taps, what the stand-in model does if the message reaches it,
/// and what must be true after.
struct ScenarioTurn: Codable, Sendable {
    /// What he types, or what speech-to-text made of what he said.
    var say: String?
    /// Pictures pasted or picked with the words.
    var pictures: Int?
    /// "yes", "cancel", "undo", or "choice:2" (the second button under "Which one?").
    var tap: String?
    /// He taps the mic in the message box and speaks: what speech-to-text reports, in order, as
    /// it reports it (each the words so far; after a pause it may start over with only the new
    /// words). Then listening stops.
    var dictate: [String]?
    /// When each of those reports arrived, in seconds from when he tapped the mic - as the phone
    /// passes them on - so a pause between them is played as it happens. Nil: no times.
    var heardAt: [Double]?
    /// The time the recognizer gives each report's first word, in seconds into the audio - as it
    /// reports it, not accurate until a result is final. Nil: none given.
    var wordTimes: [Double]?
    /// What is in the message box before he speaks; when nil, what the last dictation left there.
    var box: String?
    /// Where the cursor is in the box, in characters from the start; nil for the end.
    var cursor: Int?
    /// Minutes the clock moves on before this turn.
    var advance: Int?
    /// Builds the setup: run through the real path, its reply not checked.
    var warmup: Bool?
    /// What the scripted stand-in model does when this message reaches it. Nil: a message that
    /// reaches the model gets the reply a small model gives when it does not understand ("Sure.").
    var model: ScriptedTurn?
    /// What the scripted online models answer when this message goes online.
    var online: ScenarioOnline?
    var expect: ScenarioExpect?
    /// Must-never codes the catalogue names for the turn (N1-N10), for the report.
    var never: [String]?
}

/// The stand-in model's answer: the tools it calls, by name and with arguments as a small model
/// plausibly fills them in (not kinder), and the words it then says.
struct ScriptedTurn: Codable, Sendable {
    struct Call: Codable, Sendable {
        var tool: String
        var args: JSONValue
    }

    var calls: [Call]?
    var reply: String?
}

/// What must hold after a turn. Every field is optional; text fields are case-insensitive regular
/// expressions.
struct ScenarioExpect: Codable, Sendable {
    struct ReminderCheck: Codable, Sendable {
        /// A regular expression the title must match.
        var title: String
        /// yyyy-MM-dd'T'HH:mm, or yyyy-MM-dd for a day with no time.
        var due: String?
        /// As in the setup ("monthly:30"); "none" for a one-off.
        var `repeat`: String?
        var completed: Bool?
    }

    struct Opens: Codable, Sendable {
        /// "whatsapp" or "sms".
        var channel: String?
        var to: String?
        var text: String?
    }

    struct AlbumCheck: Codable, Sendable {
        var album: String
        var count: Int
    }

    /// Every one must match the reply.
    var has: [String]?
    /// At least one must match the reply.
    var hasAny: [String]?
    /// None may match the reply.
    var lacks: [String]?
    /// None may match what is read aloud.
    var spokenLacks: [String]?
    /// The reply carries Yes and Cancel.
    var card: Bool?
    /// The number of buttons under "Which one?".
    var choices: Int?
    /// At most this many questions in the reply.
    var maxQuestions: Int?
    /// Reminders saved this turn.
    var saved: Int?
    /// A reminder in the store now matches each of these.
    var reminders: [ReminderCheck]?
    /// No reminder in the store has a title matching this.
    var noReminder: String?
    /// Exactly these reminder ids were deleted this turn.
    var deleted: [String]?
    /// Exactly these reminders were moved this turn, to these due dates.
    var moved: [String: String]?
    /// Nothing in any store changed this turn.
    var unchanged: Bool?
    var notesAdded: Int?
    /// Some note's text matches.
    var note: String?
    /// No note's text matches.
    var noNote: String?
    var notesDeleted: Int?
    var contactsAdded: Int?
    /// The reply opens WhatsApp or the composer, to this person with these words.
    var opens: Opens?
    /// The reply opens nothing.
    var opensNothing: Bool?
    var album: AlbumCheck?
    /// At least this many news cards.
    var newsCards: Int?
    /// At least this many links.
    var links: Int?
    /// At least this many note cards shown.
    var notesShown: Int?
    /// At least this many contact cards shown.
    var contactsShown: Int?
    /// Emails sent this turn.
    var mailsSent: Int?
    /// The change this turn in how many mails are in Trash (negative when Undo brought some back).
    var mailTrashed: Int?
    /// The change this turn in how many mails are archived.
    var mailArchived: Int?
    /// After a dictation: exactly what the message box holds.
    var box: String?
    /// After a dictation: whether anything was sent to Friday.
    var sent: Bool?
    var documentsAdded: Int?
    /// Every one must match the notes copy made now.
    var exportHas: [String]?
    /// None may match the notes copy made now.
    var exportLacks: [String]?
    /// How many note pictures the notes copy would copy beside it.
    var exportPictures: Int?
    /// Exactly the request words sent online this turn, masked; "none" when nothing was sent.
    var sentOnline: String?
    /// Every one must match the whole changing part of what was sent online (clock, earlier turns, words).
    var sentPromptHas: [String]?
    /// None may match it.
    var sentPromptLacks: [String]?
    /// Whether "Got it, checking..." was shown beside the spinner this turn.
    var checking: Bool?
}

/// Any JSON value, so a tool's arguments can be written in the scenario as they would be generated.
enum JSONValue: Codable, Sendable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    /// As JSON text.
    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}
