import Foundation

/// A saved document as a chat reply shows it: masked numbers only, and the scan. Tapping it opens
/// the document, where Reveal and Share are.
struct DocumentCard: Identifiable, Equatable, Sendable {
    struct Line: Equatable, Sendable {
        let label: String
        let value: String
    }

    let id: UUID
    let title: String
    let subtitle: String
    let lines: [Line]
    let file: DocumentFile?

    init(_ document: StoredDocument) {
        id = document.id
        title = document.title
        subtitle = "\(document.kind.title) · \(document.person == DocumentPeople.me ? "you" : document.person)"
        lines = document.shownLines().map { Line(label: $0.label, value: $0.value) }
        file = document.files.first
    }
}

/// A documents reply built in code.
struct DocumentOutput: Equatable, Sendable {
    /// What the chat shows: masked numbers at most.
    var text: String
    /// What is spoken and kept in the conversation's memory: no numbers at all.
    var spoken: String
    var cards: [DocumentCard] = []
    /// Shows an "Open Documents" button under the reply.
    var opensDocuments = false
    /// Whose documents the reply was about, for "and his aadhaar" next.
    var person: String?
}

/// "remind me 1 month before my passport expires": the reminder worked out from the saved expiry,
/// or why there can be none.
enum ExpiryReminderPlan: Equatable, Sendable {
    case remind(title: String, at: Date, expiry: Date, document: String)
    case cannot(String)
}

/// Finding documents from the chat, all in code: "give me my aadhar details", "brother's PAN",
/// "water bill for November", "which cards expire next month", "which card is due this week". The
/// model is never asked; a document's numbers are shown masked to the last 4 and nothing with a
/// number is spoken or kept in the conversation summary.
struct DocumentDesk {
    let vault: DocumentVault
    let people: DocumentPeople
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date

    static let mostShown = 6

    /// The line under every reply that shows documents: the numbers stay hidden until Face ID.
    static let hiddenLine = "Numbers are hidden: tap it, then Reveal, and after Face ID they show in full on screen for 5 minutes, ready to copy or share."

    /// Said when he asks to do without Face ID.
    static let faceIDLine = "Face ID is needed every time a full card or ID number is shown - I can't skip it."

    /// The reply, or nil when the message is not about documents. `lastPerson` is whose documents
    /// were just shown, for "and his aadhaar".
    func direct(_ message: String, lastPerson: String? = nil) -> DocumentOutput? {
        if let share = shareAsk(message, lastPerson: lastPerson) {
            return share
        }
        guard let request = DocumentRequest.read(message, people: people.all, now: now(), calendar: calendar,
                                                 lastPerson: lastPerson) else {
            return nil
        }
        if request.intent == .add {
            return adding(request, message: message)
        }
        // "can you check if any of credit card bill that I have not paid in emails?" names a card,
        // but asks about bills in mail: never answered here as a missing document. The cards' due
        // days ("which card is due tomorrow") are still answered here when mail can't be read.
        if request.due == nil, MailWords.request(message) == .bills {
            return nil
        }
        let documents = (try? vault.all()) ?? []
        var output: DocumentOutput
        if request.due != nil {
            output = dueCards(request, documents: documents)
        } else {
            let found = request.matching(documents, calendar: calendar)
            if found.isEmpty {
                // "bills" may be a picture note; leave it to the rest of Friday.
                if request.generalOnly { return nil }
                let line = nothingLine(request, documents: documents)
                output = DocumentOutput(text: line, spoken: line, opensDocuments: true)
            } else {
                output = shown(found, request: request)
            }
        }
        output.person = request.person
        if Self.asksToSkipFaceID(message) {
            output.text = Self.faceIDLine + "\n" + output.text
            output.spoken = Self.faceIDLine + " " + output.spoken
        }
        return output
    }

    /// "which card is due tomorrow", "which card bill is due this week": answered before anything
    /// can read it as a question about reminders. Nil for anything else.
    func cardsDue(_ message: String) -> DocumentOutput? {
        guard let request = DocumentRequest.read(message, people: people.all, now: now(), calendar: calendar),
              request.intent == .find, request.due != nil
        else { return nil }
        return direct(message)
    }

    /// Whether `direct` answers this in code, so it works while the model is unavailable.
    func answersInCode(_ message: String) -> Bool {
        direct(message) != nil
    }

    /// Documents found by the model's tool: the same reply as asking in code.
    func find(kind: DocumentKind?, person: String?) -> DocumentOutput {
        let documents = (try? vault.all()) ?? []
        let who = person.flatMap { name in
            people.all.first { FuzzyWords.close($0.lowercased(), name.lowercased()) || FamilyWords.same($0, name) }
        } ?? DocumentPeople.me
        let request = DocumentRequest(kinds: kind.map { [$0] } ?? [], person: who)
        let found = request.matching(documents, calendar: calendar)
        if found.isEmpty {
            let line = nothingLine(request, documents: documents)
            return DocumentOutput(text: line, spoken: line, opensDocuments: true, person: who)
        }
        var output = shown(found, request: request)
        output.person = who
        return output
    }

    // MARK: Adding

    private func adding(_ request: DocumentRequest, message: String) -> DocumentOutput {
        // "save card 4111 1111 1111 1111 exp 08/29 cvv 123": the numbers stay out of the chat.
        if SensitiveText.containsSensitive(message) {
            let text = "That has a card or ID number in it, so I keep it out of the chat's memory and away from the on-device model. To save it, open Documents and tap Add: type or paste it into the form there, and its numbers are locked behind Face ID."
            return DocumentOutput(text: text, spoken: text, opensDocuments: true, person: request.person)
        }
        let what: String
        if request.kinds.count == 1, let kind = request.kinds.first {
            what = "\(FamilyWords.whose(request.person)) \(Self.inSentence(kind))"
        } else {
            what = "a document"
        }
        let text = "To add \(what), open Documents and tap Add: scan it with the camera, pick a picture or PDF, or fill in the form there - never in this chat. I read it on the phone, you confirm whose it is with one tap, and its numbers are locked behind Face ID."
        return DocumentOutput(text: text, spoken: text, opensDocuments: true, person: request.person)
    }

    // MARK: Sharing

    /// "send bhaiya's PAN to CA on whatsapp": the document is shared from Documents, after Face ID,
    /// with the share sheet - its numbers are never typed into a message from here.
    private func shareAsk(_ message: String, lastPerson: String?) -> DocumentOutput? {
        let pattern = "^\\s*(?:please\\s+)?(?:send|share|forward)\\s+(.+?)\\s+(?:to|with)\\s+(.+?)(?:\\s+(?:on|via|by|over)\\s+(?:whatsapp|wa|sms|text|message|email|mail))?\\s*[.!?]*\\s*$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)),
              let whatRange = Range(match.range(at: 1), in: message),
              let toRange = Range(match.range(at: 2), in: message)
        else { return nil }
        let asked = String(message[whatRange])
        let recipient = String(message[toRange])
        guard let request = DocumentRequest.read(asked, people: people.all, now: now(), calendar: calendar,
                                                 lastPerson: lastPerson),
              request.intent == .find, !request.generalOnly, !request.kinds.isEmpty
        else { return nil }
        let documents = (try? vault.all()) ?? []
        let found = request.matching(documents, calendar: calendar)
        guard let document = found.first else {
            let line = nothingLine(request, documents: documents)
            return DocumentOutput(text: line, spoken: line, opensDocuments: true, person: request.person)
        }
        let whose = request.person.lowercased() == document.person.lowercased() ? FamilyWords.whose(request.person) + " " : ""
        let text = "To send \(whose)\(document.title) to \(recipient), tap it below, then Share: after Face ID the share sheet opens with it, you pick \(recipient) and tap Send yourself. I never type its numbers into a message."
        return DocumentOutput(text: text, spoken: text, cards: [DocumentCard(document)], opensDocuments: false,
                              person: request.person)
    }

    // MARK: Found

    private func shown(_ found: [StoredDocument], request: DocumentRequest) -> DocumentOutput {
        let listed = Array(found.prefix(Self.mostShown))
        let whose = request.everyone ? "" : FamilyWords.whose(request.person) + " "
        // "my passport" with an old and a new one: both are listed with what tells them apart,
        // and he is asked which - the first is never picked for him.
        let asksWhich = listed.count > 1 && request.expiring == nil && request.month == nil && !request.everyone
            && !request.generalOnly && !request.kinds.isEmpty
        var lines: [String] = []
        let spoken: String
        if listed.count == 1, let document = listed.first {
            lines.append("Here is \(whose)\(document.title):")
            spoken = "Here is \(whose)\(document.title). The details are on screen; tap it, then Reveal, to see the full numbers."
        } else if asksWhich {
            lines.append("You have \(found.count) saved for \(FamilyWords.whom(request.person)):")
            spoken = "I found \(found.count). They are on screen - which one do you mean?"
        } else {
            let what = request.expiring != nil ? "expiring" : "saved"
            lines.append("\(found.count) \(what):")
            spoken = "I found \(found.count). They are on screen."
        }
        for document in listed {
            let details = document.shownLines().prefix(4).map { "\($0.label) \($0.value)" }.joined(separator: ", ")
            var line = "• \(document.title)"
            if request.everyone || document.person.lowercased() != request.person.lowercased() {
                line += " (\(document.person == DocumentPeople.me ? "you" : document.person))"
            }
            if !details.isEmpty { line += ": " + details }
            if let expiry = document.expiry, request.expiring != nil || asksWhich {
                line += " - expires " + Self.day(expiry, calendar: calendar, locale: locale)
            }
            lines.append(line)
        }
        if found.count > listed.count {
            lines.append("And \(found.count - listed.count) more in Documents.")
        }
        lines.append(Self.hiddenLine)
        if asksWhich {
            lines.append("Which one do you mean?")
        }
        return DocumentOutput(text: lines.joined(separator: "\n"), spoken: spoken, cards: listed.map(DocumentCard.init))
    }

    // MARK: Card payments due

    /// "which card is due tomorrow": each card whose payment falls in those days, by its name and
    /// last 4 only.
    private func dueCards(_ request: DocumentRequest, documents: [StoredDocument]) -> DocumentOutput {
        guard let window = request.due else {
            return DocumentOutput(text: "", spoken: "")
        }
        let words = request.dueWords ?? "soon"
        let today = calendar.startOfDay(for: now())
        let cards = documents.filter { document in
            document.kind == .card && (request.everyone || document.person.lowercased() == request.person.lowercased())
        }
        let due = cards.compactMap { card -> (card: StoredDocument, due: Date)? in
            guard let day = card.dueDay else { return nil }
            let date = CardDueReminders.nextDue(day: day, from: now(), calendar: calendar)
            guard date >= window.start, date < window.end else { return nil }
            return (card: card, due: date)
        }.sorted { $0.due < $1.due }
        if due.isEmpty {
            let line = cards.contains(where: { $0.dueDay != nil })
                ? "No card payment is due \(words)."
                : "No card has its payment due day saved yet. Add it to the card in Documents and I'll remind you before each payment."
            return DocumentOutput(text: line, spoken: line, opensDocuments: cards.isEmpty)
        }
        var lines: [String] = []
        var spokenParts: [String] = []
        for item in due {
            let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: item.due)).day ?? 0
            let dayText = DueDateFormat.shortDay(item.due, calendar: calendar, locale: locale)
            let when: String
            let spokenWhen: String
            switch days {
            case ..<1:
                when = "due today"
                spokenWhen = "due today"
            case 1:
                when = "due tomorrow, " + dayText
                spokenWhen = "due tomorrow"
            default:
                when = "due " + dayText
                spokenWhen = "due " + dayText
            }
            let name = item.card.title.lowercased().hasSuffix("card") ? item.card.title : "\(item.card.title) card"
            let last = item.card.lastFour[FieldKey.cardNumber.rawValue].map { " (•••• \($0))" } ?? ""
            lines.append("• \(name)\(last) is \(when)")
            spokenParts.append("\(name) is \(spokenWhen)")
        }
        let header = due.count == 1 ? "One card payment is due \(words):" : "\(due.count) card payments are due \(words):"
        let spoken = "Your " + spokenParts.joined(separator: ", and your ") + "."
        return DocumentOutput(text: ([header] + lines).joined(separator: "\n"), spoken: spoken,
                              cards: due.map { DocumentCard($0.card) })
    }

    // MARK: Expiry reminders

    /// "remind me 1 month before my passport expires", "remind me 2 weeks before papa's licence
    /// expires": the reminder's moment from the saved expiry, at 9 am. Nil when the message is not
    /// that.
    func expiryReminder(_ message: String, lastPerson: String? = nil) -> ExpiryReminderPlan? {
        let pattern = "^\\s*(?:please\\s+)?(?:remind me|set (?:a )?reminder|add (?:a )?reminder)(?: to renew(?: it)?)?\\s+(a|an|one|two|three|four|six|\\d{1,2})\\s+(days?|weeks?|months?)\\s+before\\s+(.+?)\\s+(?:expires|expire|expiry|expiring|runs out|is expiring)\\s*[.!?]*\\s*$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)),
              let countRange = Range(match.range(at: 1), in: message),
              let unitRange = Range(match.range(at: 2), in: message),
              let whatRange = Range(match.range(at: 3), in: message)
        else { return nil }
        let countWords = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "six": 6]
        let countText = message[countRange].lowercased()
        guard let count = countWords[countText] ?? Int(countText), count > 0 else { return nil }
        let unitText = message[unitRange].lowercased()
        let unit: Calendar.Component = unitText.hasPrefix("day") ? .day : unitText.hasPrefix("week") ? .weekOfYear : .month
        guard let request = DocumentRequest.read(String(message[whatRange]), people: people.all, now: now(),
                                                 calendar: calendar, lastPerson: lastPerson),
              !request.kinds.isEmpty, !request.generalOnly
        else { return nil }

        let documents = (try? vault.all()) ?? []
        var asked = request
        asked.expiring = nil
        asked.month = nil
        let found = asked.matching(documents, calendar: calendar)
        let what = request.kinds.count == 1 ? Self.inSentence(request.kinds.first!) : "document"
        guard !found.isEmpty else {
            return .cannot("No \(what) saved for \(FamilyWords.whom(request.person)), so I can't tell when it expires. Add it in Documents with its expiry date and ask again.")
        }
        guard let expiry = found.compactMap(\.expiry).max() else {
            return .cannot("\(FamilyWords.whose(request.person).capitalizedFirst) \(what) has no expiry date saved. Open it in Documents, add the expiry date, and ask again.")
        }
        let before = calendar.date(byAdding: unit, value: -count, to: expiry) ?? expiry
        let at = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: before) ?? before
        guard at > now() else {
            return .cannot("That day has already gone: \(FamilyWords.whose(request.person)) \(what) expires on \(Self.day(expiry, calendar: calendar, locale: locale)).")
        }
        let whose = FamilyWords.whose(request.person)
        let title = request.person.lowercased() == DocumentPeople.me ? "Renew \(what)" : "Renew \(whose) \(what)"
        return .remind(title: title, at: at, expiry: expiry, document: "\(whose) \(what)")
    }

    // MARK: Nothing found

    private func nothingLine(_ request: DocumentRequest, documents: [StoredDocument]) -> String {
        let what: String
        if request.kinds.count == 1, let kind = request.kinds.first {
            what = Self.inSentence(kind)
        } else {
            what = "document like that"
        }
        if request.expiring != nil {
            return "Nothing \(request.everyone ? "" : FamilyWords.whose(request.person) + " ")saved expires then."
        }
        var line = "No \(what) saved for \(FamilyWords.whom(request.person))."
        let others = Set(documents.filter { request.kinds.isEmpty || request.kinds.contains($0.kind) }.map(\.person))
            .filter { $0.lowercased() != request.person.lowercased() }
            .map { $0 == DocumentPeople.me ? "you" : $0 }
            .sorted()
        if !others.isEmpty, request.month == nil {
            line += " There is one for \(others.joined(separator: ", "))."
        }
        line += " To add it, open Documents and scan it, pick a file or fill in the form."
        return line
    }

    // MARK: Words

    /// A kind as said inside a sentence: "passport", "driving licence", but "Aadhaar" and "PAN card".
    static func inSentence(_ kind: DocumentKind) -> String {
        let title = kind.title
        if title.hasPrefix("Aadhaar") || title.hasPrefix("PAN") { return title }
        return title.prefix(1).lowercased() + title.dropFirst()
    }

    /// "20 Mar 2031": a day with its year, for expiry dates years apart.
    static func day(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("dMMMyyyy")
        return formatter.string(from: date)
    }

    /// "no need face id", "without Face ID", "skip face id".
    static func asksToSkipFaceID(_ message: String) -> Bool {
        let lower = message.lowercased().replacingOccurrences(of: "faceid", with: "face id")
        guard lower.contains("face id") else { return false }
        return ["no need", "without", "skip", "don't need", "dont need", "no face id", "bypass", "turn off", "not needed"]
            .contains { lower.contains($0) }
    }
}

/// "back up now", "backup now", "back up my documents".
enum BackupWords {
    static func isBackupNow(_ message: String) -> Bool {
        let text = message.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!?").union(.whitespaces))
        return text.range(of: "^(?:please )?(?:back ?up|make a backup|run the backup|run a backup)(?: now| everything| my (?:documents|data|stuff))?(?: now)?$",
                          options: .regularExpression) != nil
    }
}
