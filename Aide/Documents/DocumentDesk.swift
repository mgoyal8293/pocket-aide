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
}

/// Finding documents from the chat, all in code: "give me my aadhar details", "brother's PAN",
/// "water bill for November", "which cards expire next month". The model is never asked; a
/// document's numbers are shown masked to the last 4 and nothing with a number is spoken or kept
/// in the conversation summary.
struct DocumentDesk {
    let vault: DocumentVault
    let people: DocumentPeople
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date

    static let mostShown = 6

    /// The reply, or nil when the message is not about documents.
    func direct(_ message: String) -> DocumentOutput? {
        guard let request = DocumentRequest.read(message, people: people.all, now: now(), calendar: calendar) else {
            return nil
        }
        if request.intent == .add {
            let what = request.kinds.count == 1 ? request.kinds.first!.title : "a document"
            let text = "To add \(what), open Documents: scan it with the camera, pick a picture or PDF, or paste it. I read it on the phone and you confirm whose it is with one tap."
            return DocumentOutput(text: text, spoken: text, opensDocuments: true)
        }
        let documents = (try? vault.all()) ?? []
        let found = request.matching(documents, calendar: calendar)
        if found.isEmpty {
            // "bills" may be a picture note; leave it to the rest of Friday.
            if request.generalOnly { return nil }
            return DocumentOutput(text: nothingLine(request, documents: documents), spoken: nothingLine(request, documents: documents),
                                  opensDocuments: true)
        }
        return shown(found, request: request)
    }

    /// Whether `direct` answers this in code, so it works while the model is unavailable.
    func answersInCode(_ message: String) -> Bool {
        direct(message) != nil
    }

    /// Documents found by the model's tool: the same reply as asking in code.
    func find(kind: DocumentKind?, person: String?) -> DocumentOutput {
        let documents = (try? vault.all()) ?? []
        let who = person.flatMap { name in people.all.first { FuzzyWords.close($0.lowercased(), name.lowercased()) } } ?? DocumentPeople.me
        let request = DocumentRequest(kinds: kind.map { [$0] } ?? [], person: who)
        let found = request.matching(documents, calendar: calendar)
        if found.isEmpty {
            let line = nothingLine(request, documents: documents)
            return DocumentOutput(text: line, spoken: line, opensDocuments: true)
        }
        return shown(found, request: request)
    }

    private func shown(_ found: [StoredDocument], request: DocumentRequest) -> DocumentOutput {
        let listed = Array(found.prefix(Self.mostShown))
        let whose = request.everyone ? "" : DocumentPeople.possessive(request.person) + " "
        var lines: [String] = []
        let spoken: String
        if listed.count == 1, let document = listed.first {
            lines.append("Here is \(whose)\(document.title):")
            spoken = "Here is \(whose)\(document.title). The details are on screen; tap it, then Reveal, to see the full numbers."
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
            if let expiry = document.expiry, request.expiring != nil {
                line += " - expires " + DueDateFormat.shortDay(expiry, calendar: calendar, locale: locale)
            }
            lines.append(line)
        }
        if found.count > listed.count {
            lines.append("And \(found.count - listed.count) more in Documents.")
        }
        lines.append("Numbers are hidden; open it and tap Reveal (Face ID) to see them in full or share them.")
        return DocumentOutput(text: lines.joined(separator: "\n"), spoken: spoken, cards: listed.map(DocumentCard.init))
    }

    private func nothingLine(_ request: DocumentRequest, documents: [StoredDocument]) -> String {
        let what: String
        if request.kinds.count == 1, let kind = request.kinds.first {
            what = kind.title
        } else {
            what = "document like that"
        }
        if request.expiring != nil {
            return "Nothing \(request.everyone ? "" : DocumentPeople.possessive(request.person) + " ")saved expires then."
        }
        let whose = DocumentPeople.possessive(request.person)
        var line = "I don't have \(whose) \(what) saved."
        let others = Set(documents.filter { request.kinds.isEmpty || request.kinds.contains($0.kind) }.map(\.person))
            .filter { $0.lowercased() != request.person.lowercased() }
            .map { $0 == DocumentPeople.me ? "you" : $0 }
            .sorted()
        if !others.isEmpty, request.month == nil {
            line += " I have one for \(others.joined(separator: ", "))."
        }
        line += " To add it, open Documents and scan it, pick a file or paste it."
        return line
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
