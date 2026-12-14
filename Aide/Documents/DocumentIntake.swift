import Foundation
import FoundationModels
import PDFKit
import UIKit

/// A file waiting to be kept with a document.
struct PendingFile: Equatable, Sendable {
    var data: Data
    var type: DocumentFile.FileType
}

/// A document read and labelled, waiting for his one-tap confirmation.
struct DocumentDraft: Identifiable, Equatable, Sendable {
    let id = UUID()
    var kind: DocumentKind
    /// True when the kind came from the model or nowhere: the screen marks it as a guess.
    var kindIsGuess: Bool
    var person: String
    var title: String
    /// Found fields, by key. He may change them; what he types joins `words`.
    var values: [FieldKey: String]
    /// Fields code is not sure of; the first is asked about in one short question.
    var unsure: [FieldKey]
    /// The text read from the scan, picture or PDF.
    var readText: String
    /// His own words: what he pasted, said or typed into a field.
    var words: String
    var files: [PendingFile]
    /// Why the text could not be read, when it could not.
    var problem: String?
    /// The name he gave the file, for a batch import.
    var sourceName: String?

    /// "Is 1234 5678 9012 the Aadhaar number?" - one short question about the first unsure field.
    var question: String? {
        guard let key = unsure.first, let value = values[key] else { return nil }
        let what = key == .number ? "the \(kind.title) number" : "the \(key.label.lowercased())"
        return "Is \(value) \(what)?"
    }

    /// He answered Yes: the field is kept.
    mutating func confirmUnsure() {
        guard !unsure.isEmpty else { return }
        unsure.removeFirst()
    }

    /// He answered No: the field is dropped.
    mutating func rejectUnsure() {
        guard !unsure.isEmpty else { return }
        values[unsure.removeFirst()] = nil
    }

    /// He typed a value: it is his words now, so the never-invent check finds it there.
    mutating func set(_ key: FieldKey, _ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        values[key] = trimmed.isEmpty ? nil : trimmed
        unsure.removeAll { $0 == key }
        if !trimmed.isEmpty, !DocumentFacts.appears(trimmed, in: [readText, words]) {
            words += (words.isEmpty ? "" : "\n") + trimmed
        }
    }
}

/// Labels a document's kind when code cannot tell. It is given the text with every digit hidden
/// (`SensitiveText.forModel`) and may only answer with a kind from the fixed list.
protocol DocumentLabeling: Sendable {
    func kind(fromSafeText text: String) async -> DocumentKind?
}

struct NoDocumentLabel: DocumentLabeling {
    func kind(fromSafeText text: String) async -> DocumentKind? { nil }
}

/// The on-device model picks one kind from the list, when it is available.
struct OnDeviceDocumentLabel: DocumentLabeling {
    func kind(fromSafeText text: String) async -> DocumentKind? {
        guard case .available = SystemLanguageModel.default.availability, !text.isEmpty else { return nil }
        let list = DocumentKind.allCases.map(\.title).joined(separator: ", ")
        let session = LanguageModelSession(instructions: "You sort saved documents. Answer with exactly one item from this list and nothing else: \(list).")
        let answer = try? await session.respond(to: "Which kind of document is this text from?\n\(String(text.prefix(800)))").content
        return DocumentIntake.acceptedKind(answer)
    }
}

/// Reads the text of a PDF: its own text when it has some (Adobe Scan's files do), else the
/// pictures of its first pages read on the phone.
protocol PDFTextReading: Sendable {
    func text(in pdf: Data) async throws -> String
}

struct PDFKitTextReader: PDFTextReading {
    let pictures: any PictureTextReading

    func text(in pdf: Data) async throws -> String {
        guard let document = PDFDocument(data: pdf) else { throw PictureReadingError.unreadableImage }
        let own = (document.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if own.count >= 20 { return own }
        var texts: [String] = []
        for index in 0..<min(document.pageCount, 3) {
            guard let page = document.page(at: index) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let scale = 2000 / max(bounds.width, bounds.height, 1)
            let image = page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
            guard let jpeg = image.jpegData(compressionQuality: 0.9) else { continue }
            texts.append(try await pictures.text(in: jpeg))
        }
        return texts.joined(separator: "\n")
    }
}

struct NoPDFText: PDFTextReading {
    func text(in pdf: Data) async throws -> String { "" }
}

/// Turns a scan, picture, PDF or pasted text into a draft, and a confirmed draft into a saved
/// document. Reading is done on the phone under the hang fix's limits; numbers, dates and amounts
/// are found by code (`DocumentFieldFinder`); the model may only pick the kind, from the text with
/// every digit hidden; and every field kept must appear in the text read or his words.
struct DocumentIntake {
    let pictures: any PictureTextReading
    let pdfs: any PDFTextReading
    let labeler: any DocumentLabeling
    let people: DocumentPeople
    var limits: WaitLimits = .standard

    // MARK: Reading

    func draft(files: [PendingFile], pasted: String = "", words: String = "", name: String? = nil) async -> DocumentDraft {
        var texts: [String] = []
        var problem: String?
        for file in files {
            do {
                let pictures = self.pictures
                let pdfs = self.pdfs
                let data = file.data
                let isPDF = file.type == .pdf
                let text = try await Wait.run(within: limits.reading) { () async throws -> String in
                    if isPDF {
                        return try await pdfs.text(in: data)
                    }
                    return try await pictures.text(in: data)
                }
                texts.append(text)
            } catch let error where WaitError.isStop(error) {
                problem = (error as? WaitError) == .timedOut ? "reading it took too long, so I stopped" : "reading it was stopped"
                break
            } catch {
                problem = error.localizedDescription
            }
        }
        let read = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
        let ownWords = [pasted, words].filter { !$0.isEmpty }.joined(separator: "\n")
        return await draft(readText: read, words: ownWords, files: files, problem: problem, name: name)
    }

    /// `knownKind` is the kind already known from the number code found (a picture note moved to
    /// Documents), used when the text itself does not say.
    func draft(readText: String, words: String, files: [PendingFile] = [], problem: String? = nil,
               name: String? = nil, knownKind: DocumentKind? = nil) async -> DocumentDraft {
        let found = DocumentFieldFinder.find(text: readText, words: words)
        var kind = DocumentKind.byNumber(found) ?? Self.kind(inWords: words) ?? Self.kind(inWords: readText) ?? knownKind
        var guess = false
        if kind == nil {
            let safe = SensitiveText.forModel([name ?? "", readText, words].joined(separator: "\n"))
            if !safe.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let labeler = self.labeler
                kind = (try? await Wait.run(within: limits.model) { await labeler.kind(fromSafeText: safe) }) ?? nil
            }
            guess = true
        }
        let chosen = kind ?? .other
        var values: [FieldKey: String] = [:]
        var unsure: [FieldKey] = []
        for (key, field) in found where chosen.fields.contains(key) || (key == .number && chosen == .other) {
            values[key] = field.value
            if !field.sure { unsure.append(key) }
        }
        // A card's or bill's number found where the kind uses another field.
        if chosen == .card, values[.cardNumber] == nil, let number = found[.number], Luhn.isValid(number.value) {
            values[.cardNumber] = number.value
        }
        let person = Self.person(in: words + "\n" + (name ?? ""), people: people.all)
        return DocumentDraft(kind: chosen, kindIsGuess: guess, person: person,
                             title: DocumentTitle.make(chosen, values: values), values: values,
                             unsure: unsure.sorted { $0.rawValue < $1.rawValue }, readText: readText, words: words,
                             files: files, problem: problem, sourceName: name)
    }

    /// Only a kind on the fixed list, by its title or name.
    static func acceptedKind(_ answer: String?) -> DocumentKind? {
        guard let answer = answer?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)),
              !answer.isEmpty else { return nil }
        return DocumentKind.allCases.first { $0.title.lowercased() == answer || $0.rawValue.lowercased() == answer }
            ?? DocumentKind.allCases.first { answer.contains($0.title.lowercased()) }
    }

    /// The kind his words or the document's own words name, specific kinds first.
    static func kind(inWords text: String) -> DocumentKind? {
        let lower = text.lowercased()
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        if has("income tax department|permanent account number|\\bpan card\\b|\\bpan\\b") { return .pan }
        if has("unique identification|\\baa?dh?aa?r\\b|\\buidai\\b") { return .aadhaar }
        if has("\\bpassport\\b|republic of india.*passport") { return .passport }
        if has("driving licen[cs]e|\\bdriving\\b|transport department|\\bdl no") { return .drivingLicence }
        if has("election commission|\\bvoter\\b|\\bepic\\b") { return .voterID }
        if has("property tax|house tax|municipal corporation.*tax|assessment year") { return .propertyTax }
        if has("water (?:bill|charges|supply|tax)|jal board|water works") { return .waterBill }
        if has("health insurance|mediclaim|health policy|hospitali[sz]ation") { return .healthInsurance }
        if has("term (?:insurance|plan|policy)|life insurance|sum assured|death benefit") { return .termInsurance }
        if has("credit card|debit card|card number|valid thru") { return .card }
        if has("\\bifsc\\b|account number|a/c no|savings account|passbook|cancelled cheque") { return .bankAccount }
        if has("\\bbill\\b|invoice|receipt|amount due|amount paid") { return .otherBill }
        return nil
    }

    /// The person his words name from the family list, else him.
    static func person(in words: String, people: [String]) -> String {
        let tokens = FuzzyWords.tokens(words)
        for candidate in people where candidate.lowercased() != DocumentPeople.me {
            if FuzzyWords.find(candidate, in: tokens) != nil { return candidate }
        }
        return DocumentPeople.me
    }

    // MARK: Saving

    /// Keeps the files and saves the document. Every field is checked against the text read and
    /// his words; one that appears in neither is dropped and named. Sensitive fields are sealed;
    /// the rest are kept plain.
    func save(_ draft: DocumentDraft, into vault: DocumentVault, now: Date, calendar: Calendar,
              replacing existing: StoredDocument? = nil) throws -> (document: StoredDocument, dropped: [FieldKey]) {
        let wanted = draft.values.filter { draft.kind.fields.contains($0.key) || ($0.key == .number && draft.kind == .other) }
        let (kept, dropped) = DocumentFacts.checked(wanted, sources: [draft.readText, draft.words])
        var secrets: [String: String] = [:]
        var plain: [String: String] = [:]
        for (key, value) in kept {
            // Never a PIN or a password, whatever the field was called.
            if key.isSensitive { secrets[key.rawValue] = value } else { plain[key.rawValue] = value }
        }
        var files = existing?.files ?? []
        var added: [String] = []
        do {
            for file in draft.files {
                let stored = try vault.addFile(file.data, type: file.type)
                files.append(stored)
                added.append(stored.name)
            }
            var readText = SensitiveText.redacted(draft.readText)
            for value in secrets.values where value.count >= 4 {
                readText = readText.replacingOccurrences(of: value, with: SensitiveText.masked(value))
            }
            let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
            var document = StoredDocument(
                id: existing?.id ?? UUID(), kind: draft.kind, person: draft.person,
                title: title.isEmpty ? DocumentTitle.make(draft.kind, values: kept) : title,
                fields: plain, files: files, readText: readText,
                expiry: kept[.expiry].flatMap { DocumentDates.parse($0, calendar: calendar) },
                billDate: (kept[.billDate] ?? kept[.period]).flatMap { DocumentDates.parse($0, calendar: calendar) },
                addedAt: existing?.addedAt ?? now, updatedAt: now)
            if let existing, secrets.isEmpty, !existing.lastFour.isEmpty {
                // Nothing sensitive changed: the sealed numbers stay as they were.
                document.lastFour = existing.lastFour
                try vault.save(document, secrets: nil)
            } else {
                try vault.save(document, secrets: secrets)
            }
            // As the vault keeps it, with the last 4 of each number it made.
            let stored = (try? vault.all())?.first { $0.id == document.id } ?? document
            return (stored, dropped)
        } catch {
            vault.removeFiles(added)
            throw error
        }
    }
}

/// The title a document gets unless he gives one: "HDFC card", "SBI account", "Water bill Nov
/// 2026", "Aadhaar".
enum DocumentTitle {
    static func make(_ kind: DocumentKind, values: [FieldKey: String]) -> String {
        switch kind {
        case .card:
            return [values[.bank], "card"].compactMap { $0 }.joined(separator: " ")
        case .bankAccount:
            return values[.bank].map { "\($0) account" } ?? kind.title
        case .healthInsurance, .termInsurance:
            return [values[.insurer], kind.title.lowercased()].compactMap { $0 }.joined(separator: " ").capitalizedFirst
        case .waterBill, .propertyTax, .otherBill:
            return [kind.title, values[.period] ?? values[.billDate]].compactMap { $0 }.joined(separator: " ")
        default:
            return kind.title
        }
    }
}

extension String {
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}
