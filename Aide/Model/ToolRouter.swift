import Foundation

/// The areas Friday has tools for.
enum ToolDomain: Hashable, Sendable {
    case reminders
    case notes
    case medicines
    case news
    case contacts
    case messages
    case photos
    case documents

    /// What an unclear message is given. News, contacts, messages, photos and documents join only
    /// when the message names them, so their tools never take room in the model's small window
    /// otherwise.
    static let all: Set<ToolDomain> = [.reminders, .notes, .medicines]
}

/// Picks which tools a message's session is given, in code, so the model's small window holds
/// only the tools that message can need. It narrows only when the message plainly belongs to one
/// area; anything unclear gets every tool, as before.
enum ToolRouter {
    /// Only words that plainly mean notes. A general question ("did I ...", "what was ...") is
    /// not narrowed, so a reminder question worded that way keeps the reminder tools.
    private static let notesCues = [
        "\\bnotes?\\b", "\\bremember that\\b", "\\bwhen did (?:i|we) last\\b", "\\blast time\\b",
    ]
    private static let remindersCues = [
        "\\bremind", "\\breminders?\\b", "\\bdue\\b", "\\boverdue\\b", "\\bmove\\b", "\\breschedule",
        "\\btomorrow\\b", "\\btoday\\b", "\\bschedule",
    ]

    private static let medicinesCues = [
        "\\bmedicin", "\\bmeds?\\b", "\\btablets?\\b", "\\btabs?\\b", "\\bpills?\\b", "\\brefill",
        "\\bdosage\\b", "\\bdoses?\\b", "\\bquantity\\b",
    ]

    /// News has its own path; a question about it never goes to the web search by itself.
    private static let newsCues = ["\\bnews\\b", "\\bheadlines?\\b"]

    /// Words that ask about a person's contact details. Only these: "when was the first phone
    /// call made?" or "the number of moons" stays a web question.
    private static let contactsCues = [
        "\\bcontacts?\\b",
        "\\b(?!(?:what|that|it|there|who|where|how|here|he|she|let)'s\\b)[\\w.]+'s? (?:phone |mobile |cell |contact )?(?:number|phone|mobile|e-?mail)\\b",
        "\\b(?:phone|mobile|contact) number (?:of|for)\\b", "\\bnumber for\\b",
        "\\b(?:his|her|their) (?:number|phone|mobile|e-?mail)\\b",
    ]

    /// Words that ask to send a message ("WhatsApp Rahul ...", "text mom ...", "send it to Priya").
    private static let messagesCues = [
        "\\bwhats ?app\\b", "\\bsms\\b", "\\bimessage\\b", "^(?:please )?(?:text|message) \\w",
        "\\bsend (?:a |an )?(?:text|message)\\b", "\\bsend (?:it|that|this|the same(?: message)?|the message) to\\b",
    ]

    /// Words that name photos or albums.
    private static let photosCues = [
        "\\bphotos?\\b", "\\bpictures?\\b", "\\bpics?\\b", "\\bimages?\\b", "\\bscreen ?shots?\\b",
        "\\bvideos?\\b", "\\bselfies?\\b", "\\balbums?\\b",
    ]

    /// Words that name a saved document: an ID, a bank account, a card, a policy, a bill receipt.
    /// "Gift card" is a picture note's, not a document's.
    static let documentsCues = [
        "\\baa?dh?aa?r\\b", "\\bpan(?: card| number| no)?\\b(?! ?cake)", "\\bpassports?\\b", "\\bdriving licen[cs]e\\b",
        "\\bvoter (?:id|card)\\b", "\\bifsc\\b", "\\bbank (?:account|details)\\b", "\\b(?:credit|debit) cards?\\b",
        "(?<!gift )(?<!birthday )(?<!greeting )(?<!sim )(?<!memory )(?<!business )(?<!visiting )\\bcards?\\b",
        "\\b(?:health|term|life) (?:insurance|policy|plan)\\b", "\\bmediclaim\\b", "\\binsurance polic(?:y|ies)\\b",
        "\\bproperty tax\\b", "\\bwater bills?\\b", "\\bdocuments?\\b",
    ]

    static func domains(for message: String) -> Set<ToolDomain> {
        let text = normalized(message)
        var matched = [
            (ToolDomain.notes, matches(notesCues, text)),
            (ToolDomain.reminders, matches(remindersCues, text)),
            (ToolDomain.medicines, matches(medicinesCues, text)),
            (ToolDomain.news, matches(newsCues, text)),
            (ToolDomain.contacts, matches(contactsCues, text) && !matches(documentsCues, text)),
            (ToolDomain.messages, matches(messagesCues, text)),
            (ToolDomain.photos, matches(photosCues, text)),
        ].filter { $0.1 }.map { $0.0 }
        // "Move the screenshots to Receipts" names photos; "move" there is not a reminder.
        if matched.contains(.photos), matched.contains(.reminders), !matches(["\\breminders?\\b", "\\bremind"], text) {
            matched.removeAll { $0 == .reminders }
        }
        // A document word adds the documents tool but never narrows to it alone: documents are
        // answered in code first, and an album named "Bank details" or "Documents" stays an
        // album name for photos.
        let documents: Set<ToolDomain> = matches(documentsCues, text) ? [.documents] : []
        // Exactly one area named narrows to it; none, or more than one, keeps every tool, with
        // news, contacts, messages and photos added when they were named.
        if matched.count == 1 {
            return [matched[0]]
        }
        let named: Set<ToolDomain> = [.news, .contacts, .messages, .photos]
        return ToolDomain.all.union(matched.filter { named.contains($0) }).union(documents)
    }

    /// Whether the message names notes, reminders, medicines or news, so a contact question worded
    /// like one of theirs ("what is the number of tablets left?") is left to them. Documents are
    /// answered before contacts are asked, so they need no place here.
    static func namesOtherArea(_ message: String) -> Bool {
        let text = normalized(message)
        return matches(notesCues, text) || matches(remindersCues, text)
            || matches(medicinesCues, text) || matches(newsCues, text)
    }

    // MARK: The web

    /// "search the web for X", "google X", "look up X online": always the web, whatever X is.
    private static let explicitWebPatterns = [
        "^(?:can you |could you )?(?:please )?(?:search|check)(?: on)? (?:the )?(?:web|internet|online|google) (?:for|about) (.+)$",
        "^(?:can you |could you )?(?:please )?(?:search|look up|look for|check) (.+?) (?:on|in) (?:the )?(?:web|internet|google|wikipedia)$",
        "^(?:can you |could you )?(?:please )?(?:search|look up|look for|check) (.+?) online$",
        "^(?:can you |could you )?(?:please )?(?:search online for|look up online|web search(?: for)?|google|search the web) (.+)$",
        "^web: ?(.+)$",
    ]

    /// How a plain factual question starts.
    private static let questionStart =
        "^(?:what|whats|what's|who|whos|who's|whom|whose|where|wheres|where's|when|which|how|why|define|is|are|was|were|does|do|did) "

    /// A question about the owner or about Friday: never searched for.
    private static let personalWords = "\\b(?:i|i'm|i've|i'd|i'll|me|my|mine|myself|we|we're|our|ours|you|your|yours)\\b"

    /// A question leaning on what was just said ("who wrote that?", "how old is she?"): Friday's
    /// conversation answers it, not the web.
    private static let followUpWords = "\\b(?:it|that|this|those|these|them|they|he|she|him|her|his|hers|its|one|ones)\\b"
    private static let followUpStarts = "^(?:and|so|then|also|ok|okay|but)\\b|^(?:what|how) about\\b"

    /// A period of the owner's own past ("last month", "on the 3rd"): a question about his notes.
    private static let ownPastCues = [
        "\\blast (?:week|month|year)\\b", "\\bthis (?:week|month|year)\\b", "\\bago\\b",
        "\\bin (?:january|february|march|april|may|june|july|august|september|october|november|december)\\b",
        "\\bon the \\d+(?:st|nd|rd|th)?\\b",
    ]

    /// Days, dates and plans: a question about what is on his calendar or in his reminders
    /// ("what's on Friday?", "what's coming up?", "when is the dentist appointment?").
    private static let calendarCues = [
        "\\b(?:mon|tues|wednes|thurs|fri|satur|sun)day\\b", "\\bnext (?:week|weekend|month|year)\\b",
        "\\bcoming up\\b", "\\bupcoming\\b", "\\bpending\\b", "\\bappointments?\\b", "\\bagenda\\b",
        "\\bcalendar\\b", "\\bplans?\\b", "\\bplanned\\b", "\\bwhat(?:'s|s| is) on\\b", "\\bbusy\\b", "\\bfree\\b",
        "\\bmeetings?\\b", "\\bbirthdays?\\b", "\\bleft to do\\b",
        "\\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\.? \\d{1,2}(?:st|nd|rd|th)?\\b",
        "\\b\\d{1,2}(?:st|nd|rd|th)? (?:of )?(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\b",
        "\\b\\d{1,2}(?::\\d{2})? ?(?:am|pm)\\b",
    ]

    /// Live conditions an encyclopedia cannot give; Friday says it can't do that yet.
    private static let liveCues = ["\\bweather\\b", "\\bforecast\\b"]

    /// The time and date are known on the phone.
    private static let clockQuestions = "^what(?:'s| is)? (?:the )?(?:time|date|day)(?: (?:now|today|it is|is it|right now))?\\??$|^what (?:time|day|date) is it\\b"

    /// The search words in "search the web for X", or nil.
    static func explicitWebRequest(_ message: String) -> String? {
        let text = normalized(message).trimmingCharacters(in: CharacterSet(charactersIn: ".!?").union(.whitespaces))
        for pattern in explicitWebPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text)
            else { continue }
            let rest = String(text[range]).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return rest }
        }
        return nil
    }

    /// The question to answer from the web, or nil when the message belongs to Friday's own
    /// tools or conversation. Only a plain factual question that names no reminder, note,
    /// medicine or news cue, asks nothing about the owner and leans on nothing said before goes
    /// to the web by itself; "search the web for X" always does.
    static func webQuestion(in message: String) -> String? {
        if let explicit = explicitWebRequest(message) {
            return explicit
        }
        let text = normalized(message).trimmingCharacters(in: .whitespacesAndNewlines)
        func has(_ pattern: String) -> Bool {
            text.range(of: pattern, options: .regularExpression) != nil
        }
        guard has(questionStart),
              !matches(notesCues, text), !matches(remindersCues, text),
              !matches(medicinesCues, text), !matches(newsCues, text), !matches(contactsCues, text),
              !matches(messagesCues, text), !matches(photosCues, text), !matches(documentsCues, text),
              !matches(ownPastCues, text), !matches(liveCues, text),
              !matches(calendarCues, text),
              !has(personalWords), !has(followUpWords), !has(followUpStarts), !has(clockQuestions),
              !WebQuery.keywords(text).isEmpty
        else { return nil }
        return message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalized(_ message: String) -> String {
        message.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
    }

    private static func matches(_ cues: [String], _ text: String) -> Bool {
        cues.contains { text.range(of: $0, options: .regularExpression) != nil }
    }
}
