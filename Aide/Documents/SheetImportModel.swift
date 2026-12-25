import Foundation
import LocalAuthentication
import Observation

/// Pictures of a sheet of cards handed from the chat to Documents. Kept in memory only, never
/// written anywhere, and gone once Documents takes them.
final class SheetImportInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var pictures: [Data] = []
    private var rows: [[[String]]] = []

    func put(_ pictures: [Data], rows: [[[String]]]) {
        lock.lock(); defer { lock.unlock() }
        self.pictures = pictures
        self.rows = rows
    }

    func take() -> (pictures: [Data], rows: [[[String]]])? {
        lock.lock(); defer { lock.unlock() }
        guard !pictures.isEmpty else { return nil }
        let taken = (pictures: pictures, rows: rows)
        pictures = []
        rows = []
        return taken
    }

    var isWaiting: Bool {
        lock.lock(); defer { lock.unlock() }
        return !pictures.isEmpty
    }
}

/// What an import from pictures is saving, so a save the app was closed in the middle of is
/// reported the next time Documents opens. It holds the cards' titles and last 4 digits only.
struct SheetImportJournal: Codable, Equatable {
    static let key = "sheetImportJournal"

    var total: Int
    /// "HDFC card •••• 1111" for each card saved so far.
    var saved: [String]

    static func load(_ defaults: UserDefaults) -> SheetImportJournal? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(SheetImportJournal.self, from: $0) }
    }

    func write(_ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key)
        }
    }

    static func clear(_ defaults: UserDefaults) {
        defaults.removeObject(forKey: key)
    }

    /// The line about an import that stopped part way, once; nil when none did.
    static func interrupted(_ defaults: UserDefaults) -> String? {
        guard let journal = load(defaults) else { return nil }
        clear(defaults)
        let left = max(0, journal.total - journal.saved.count)
        let saved = journal.saved.isEmpty
            ? "no card was saved"
            : "\(journal.saved.count) of \(journal.total) card\(journal.total == 1 ? " was" : "s were") saved (\(journal.saved.joined(separator: ", ")))"
        return "The last import from pictures stopped part way: \(saved), and \(left) \(left == 1 ? "was" : "were") not. Pick the pictures again - a card already in Documents is not added twice."
    }
}

/// The import from pictures of his sheet: the pictures read on the phone, one list of cards, his
/// fixes, and one Yes that saves every good row as if he had added each by hand. The pictures and
/// what was read from them live in memory only, for as long as the list is open.
@MainActor
@Observable
final class SheetImportModel: Identifiable {
    enum Stage: Equatable {
        case reading, ready, saving, done
    }

    /// A card already in Documents that misses something the sheet has.
    struct FillOffer: Identifiable, Equatable {
        let id: UUID
        var title: String
        var lastFour: String
        var adds: [FieldKey: String]
        /// The saved card's own numbers, opened with Face ID to compare; kept only until he answers.
        var secrets: [String: String]
    }

    let id = UUID()
    private(set) var stage: Stage = .reading
    private(set) var pictures: [Data]
    private(set) var reading: SheetCardImport.Reading?
    var cards: [SheetCardImport.Card] = []
    /// What happened when he saved: how many were saved, how many not, and why.
    private(set) var result: [String] = []
    private(set) var fillOffers: [FillOffer] = []
    /// Why the full numbers are not shown, after a Face ID that failed.
    private(set) var revealProblem: String?
    private(set) var revealedUntil: Date?
    /// Pictures that could not be read at all.
    private(set) var unreadable: [Int] = []

    @ObservationIgnored let library: DocumentLibrary
    @ObservationIgnored private let given: [[[String]]]?
    @ObservationIgnored private let authenticate: @Sendable (String) async -> Bool

    static let noCheckDigit = "CVV and expiry have no check digit, so a misread there can't be caught - open a row to compare it with its picture."
    static let photosLine = "The screenshots are still in Photos, and the card numbers in them aren't protected there - delete them in Photos when you're done. Friday never deletes a photo."

    init(library: DocumentLibrary, pictures: [Data], rows: [[[String]]]? = nil,
         authenticate: @escaping @Sendable (String) async -> Bool = SheetImportModel.faceID) {
        self.library = library
        self.pictures = pictures
        self.given = rows
        self.authenticate = authenticate
    }

    /// Face ID (or the passcode), asked every time.
    nonisolated static func faceID(_ reason: String) async -> Bool {
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    private var dependencies: ToolRegistry.Dependencies { library.dependencies }

    // MARK: Reading

    /// Reads every picture on the phone, each under the reading limit, and builds the list.
    func read() async {
        stage = .reading
        var all: [[[String]]] = []
        if let given, given.count == pictures.count {
            all = given
        } else {
            let reader = dependencies.sheetPictures
            let limit = dependencies.waits.reading
            for (index, data) in pictures.enumerated() {
                do {
                    all.append(try await Wait.run(within: limit) { try await reader.rows(in: data) })
                } catch {
                    unreadable.append(index)
                    all.append([])
                }
            }
        }
        reading = SheetCardImport.read(all)
        rebuild()
        stage = .ready
    }

    private func rebuild() {
        guard let reading else { return }
        cards = SheetCardImport.cards(reading, people: library.people, calendar: dependencies.calendar)
    }

    /// The lines above the list.
    var summary: [String] {
        let found = cards.count
        var lines = ["Found \(found) card\(found == 1 ? "" : "s"). \(flaggedCount == 0 ? "None needs" : "\(flaggedCount) need\(flaggedCount == 1 ? "s" : "")") fixing."]
        lines += reading?.notes ?? []
        if !unreadable.isEmpty {
            let names = unreadable.map { "\($0 + 1)" }.joined(separator: ", ")
            lines.append("Picture \(names) couldn't be read, so nothing came from it.")
        }
        return lines
    }

    var flaggedCount: Int { cards.filter { !$0.isReady }.count }

    /// The rows one Yes saves.
    var readyCount: Int { cards.filter { $0.included && $0.isReady }.count }

    // MARK: Changing the list

    /// He changed what a column means: the rows are read again with it.
    func setColumn(layout: Int, column: Int, to value: DocumentCSVImport.Column) {
        guard var reading, layout < reading.layouts.count, column < reading.layouts[layout].mapping.count else { return }
        reading.layouts[layout].mapping[column] = value
        self.reading = reading
        rebuild()
    }

    func card(_ id: UUID) -> SheetCardImport.Card? {
        cards.first { $0.id == id }
    }

    /// He typed a value on a row: the checks run again on it.
    func update(_ id: UUID, _ key: FieldKey, _ value: String) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        cards[index].raw[key] = trimmed.isEmpty ? nil : trimmed
        if ![FieldKey.cardNumber, .cvv, .expiry].contains(key) {
            cards[index].draft.set(key, trimmed)
        }
    }

    func setTitle(_ id: UUID, _ title: String) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[index].draft.title = title
    }

    func setIncluded(_ id: UUID, _ included: Bool) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[index].included = included
    }

    func setChecked(_ id: UUID, _ checked: Bool) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[index].checked = checked
    }

    // MARK: Full numbers

    func isRevealed(at date: Date) -> Bool {
        guard let revealedUntil else { return false }
        return date < revealedUntil
    }

    /// The full numbers and CVVs in the list, after Face ID, for 5 minutes.
    func reveal() async {
        revealProblem = nil
        if await authenticate("Show the card numbers read from the pictures") {
            revealedUntil = Date().addingTimeInterval(RevealWindow.length)
        } else {
            revealProblem = "Not shown: Face ID didn't confirm it's you."
        }
    }

    func hide() {
        revealedUntil = nil
    }

    // MARK: Saving

    /// One Yes: every ticked row with nothing to fix is saved as a card, as if added by hand. A
    /// card whose full number is already in Documents is not added again (one Face ID opens the
    /// saved cards with the same last 4 to compare). What was and was not saved is said, and why.
    func save() async {
        guard stage == .ready else { return }
        stage = .saving
        let vault = dependencies.documentVault
        let defaults = dependencies.appDefaults
        let chosen = cards.filter { $0.included && $0.isReady }
        let needFixing = cards.filter { !$0.isReady }.count
        let leftOut = cards.filter { !$0.included && $0.isReady }.count

        let numberKey = FieldKey.cardNumber.rawValue
        let lastFours = Set(chosen.map(\.lastFour))
        let candidates = ((try? vault.all()) ?? []).filter { document in
            document.lastFour[numberKey].map { lastFours.contains($0) } ?? false
        }
        var known: [UUID: [String: String]] = [:]
        if !candidates.isEmpty {
            do {
                known = try await vault.reveal(candidates.map(\.id), reason: "Check which of these cards are already in Documents")
            } catch {
                result = ["Nothing was saved: Face ID is needed to check which cards are already in Documents, so none is added twice (\(error.localizedDescription))."]
                stage = .ready
                return
            }
        }

        var journal = SheetImportJournal(total: chosen.count, saved: [])
        journal.write(defaults)
        let intake = dependencies.documentIntake
        var saved: [String] = []
        var already: [(card: SheetCardImport.Card, document: StoredDocument)] = []
        var failed: [String] = []
        var twice = 0
        var done = Set<String>()
        for card in chosen {
            guard let digits = card.digits else { continue }
            if done.contains(digits) {
                twice += 1
                continue
            }
            if let match = candidates.first(where: { known[$0.id]?[numberKey].map(SheetCardImport.digits) == digits }) {
                already.append((card, match))
                done.insert(digits)
                continue
            }
            do {
                let document = try intake.save(card.finalDraft, into: vault, now: dependencies.now(),
                                               calendar: dependencies.calendar).document
                done.insert(digits)
                let line = "\(document.title) •••• \(card.lastFour)"
                saved.append(line)
                journal.saved.append(line)
                journal.write(defaults)
                if !dependencies.documentPeople.all.contains(where: { $0.lowercased() == document.person.lowercased() }) {
                    dependencies.documentPeople.add(document.person)
                }
            } catch {
                failed.append("•••• \(card.lastFour) (\(error.localizedDescription))")
            }
        }
        SheetImportJournal.clear(defaults)

        fillOffers = already.compactMap { pair -> FillOffer? in
            let secrets = known[pair.document.id] ?? [:]
            let values = SheetCardImport.check(pair.card.raw).values
            var adds: [FieldKey: String] = [:]
            if (secrets[FieldKey.cvv.rawValue] ?? "").isEmpty, let cvv = values[.cvv] { adds[.cvv] = cvv }
            if pair.document.field(.expiry) == nil, let expiry = values[.expiry] { adds[.expiry] = expiry }
            if pair.document.field(.name) == nil, let name = pair.card.raw[.name] { adds[.name] = name }
            if pair.document.field(.bank) == nil, let bank = pair.card.draft.values[.bank] { adds[.bank] = bank }
            guard !adds.isEmpty else { return nil }
            return FillOffer(id: pair.document.id, title: pair.document.title, lastFour: pair.card.lastFour,
                             adds: adds, secrets: secrets)
        }

        var lines = [saved.isEmpty ? "No card was saved." : "Saved \(saved.count) card\(saved.count == 1 ? "" : "s") in Documents: \(saved.joined(separator: ", "))."]
        if !already.isEmpty {
            let names = already.map { "\($0.document.title) •••• \($0.card.lastFour)" }.joined(separator: ", ")
            lines.append("Not added again: \(already.count) \(already.count == 1 ? "is" : "are") already in Documents (\(names)).")
        }
        if !fillOffers.isEmpty {
            let what = Set(fillOffers.flatMap { $0.adds.keys }).map { $0.label.lowercased() }.sorted().joined(separator: ", ")
            lines.append("\(fillOffers.count) of those \(fillOffers.count == 1 ? "is" : "are") missing what the sheet has (\(what)). Tap Fill in what's missing to add only that - nothing saved is changed.")
        }
        if needFixing > 0 {
            lines.append("Not saved: \(needFixing) still need\(needFixing == 1 ? "s" : "") fixing.")
        }
        if leftOut > 0 {
            lines.append("Not saved: \(leftOut) you left out.")
        }
        if twice > 0 {
            lines.append("\(twice) \(twice == 1 ? "was" : "were") the same card as another row, so saved once.")
        }
        if !failed.isEmpty {
            lines.append("Not saved: \(failed.count) couldn't be saved - \(failed.joined(separator: "; ")). Try again: the ones saved are not added twice.")
        }
        lines.append(Self.photosLine)
        result = lines
        library.status = lines.first
        library.reload()
        library.syncCardReminders()
        stage = .done
    }

    /// Yes on "Fill in what's missing": only what a saved card lacks is added; nothing it has is
    /// changed.
    func fillMissing() {
        let vault = dependencies.documentVault
        var filled = 0
        var failed: [String] = []
        for offer in fillOffers {
            guard var document = ((try? vault.all()) ?? []).first(where: { $0.id == offer.id }) else { continue }
            var secrets: [String: String]?
            for (key, value) in offer.adds {
                if key.isSensitive {
                    var merged = secrets ?? offer.secrets
                    if (merged[key.rawValue] ?? "").isEmpty { merged[key.rawValue] = value }
                    secrets = merged
                } else if document.field(key) == nil {
                    document.fields[key.rawValue] = value
                    if key == .expiry {
                        document.expiry = DocumentDates.parse(value, calendar: dependencies.calendar)
                    }
                }
            }
            document.updatedAt = dependencies.now()
            do {
                try vault.save(document, secrets: secrets)
                filled += 1
            } catch {
                failed.append("\(offer.title) •••• \(offer.lastFour) (\(error.localizedDescription))")
            }
        }
        fillOffers = []
        var line = "Filled in what was missing on \(filled) card\(filled == 1 ? "" : "s"); nothing already saved was changed."
        if !failed.isEmpty { line += " Not filled: \(failed.joined(separator: "; "))." }
        result.insert(line, at: min(1, result.count))
        library.status = line
        library.reload()
    }

    /// No to filling in: the saved cards' numbers are let go.
    func declineFill() {
        fillOffers = []
    }

    /// The list is closed: the pictures and everything read from them are let go.
    func close() {
        pictures = []
        cards = []
        fillOffers = []
        reading = nil
        revealedUntil = nil
    }
}
