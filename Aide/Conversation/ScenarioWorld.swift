import Foundation
import FoundationModels

/// The stores a scenario runs against: all in memory, filled from the scenario's setup, so neither
/// the tests nor the phone's Conversation check ever touch the owner's reminders, notes, contacts
/// or photos, or the network.
@MainActor
final class ScenarioWorld {
    /// Tuesday 15 December 2026, 10:00 - the catalogue's fixed test clock - in India.
    static let defaultClock = "2026-12-15T10:00"
    nonisolated static let timeZone = TimeZone(identifier: "Asia/Kolkata")!
    static let locale = Locale(identifier: "en_IN")

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        return calendar
    }

    let clock: ScenarioClock
    let reminders: ScenarioReminderStore
    let notes: MemoryNoteStore
    let contacts: MemoryContactStore
    let photos: MemoryPhotoStore
    let medicines: InMemoryMedicineStore
    /// A made-up Gmail; nothing real.
    let mail: MemoryMailService
    /// The documents vault: a new temporary folder with an in-memory box, never the phone's own.
    let documents: DocumentVault
    /// What the setup could not build; any of it fails the scenario.
    let setupProblems: [String]
    /// What the model does this turn; the runner swaps it before every message.
    let model: ScenarioModelBox
    /// What the scripted online models answer this turn; the runner swaps it before every message.
    let online: ScenarioOnlineBox
    /// What was sent online this turn.
    let onlineLog: OnlineLog
    let dependencies: ToolRegistry.Dependencies

    init(_ setup: ScenarioSetup?, clock start: String?) {
        let setup = setup ?? ScenarioSetup()
        let calendar = Self.calendar
        let clock = ScenarioClock(Self.date(start ?? Self.defaultClock) ?? Date())
        self.clock = clock
        let now = clock.now

        reminders = ScenarioReminderStore(
            items: (setup.reminders ?? []).map { Self.item($0) },
            access: Self.reminderAccess(setup.reminderAccess),
            writeFails: setup.reminderWriteFails ?? false)

        let dayBefore = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        notes = MemoryNoteStore((setup.notes ?? []).map { note in
            let saved = note.saved.flatMap(Self.date) ?? dayBefore
            return Note(text: note.text, savedAt: saved, savedDay: NoteDay(saved, calendar: calendar), about: nil)
        })

        contacts = MemoryContactStore((setup.contacts ?? []).enumerated().map { index, contact in
            SavedContact(id: contact.id ?? "c\(index + 1)", givenName: contact.given, familyName: contact.family ?? "",
                         phones: (contact.phones ?? []).map { ContactPhone($0, label: "mobile") },
                         emails: contact.emails ?? [], company: contact.company ?? "", note: contact.note ?? "")
        }, access: .full, grants: .full)

        let photoAccess = Self.photoAccess(setup.photoAccess)
        photos = MemoryPhotoStore(
            (setup.photos ?? []).map { photo in
                MemoryPhotoStore.Item(id: photo.id, created: photo.created.flatMap(Self.date) ?? now,
                                      kinds: Set((photo.kinds ?? []).compactMap(PhotoKind.init(rawValue:))), data: Data([1]))
            },
            albums: (setup.albums ?? []).enumerated().map { index, album in
                MemoryPhotoStore.Album(id: "album-\(index + 1)", title: album.title, members: album.members ?? [])
            },
            access: photoAccess, grants: photoAccess)

        let today = calendar.startOfDay(for: now)
        medicines = InMemoryMedicineStore((setup.medicines ?? []).map { medicine in
            Medicine(name: medicine.name, quantity: medicine.quantity,
                     doses: DoseSlots(morning: medicine.morning ?? 0, afternoon: medicine.afternoon ?? 0,
                                      lunch: medicine.lunch ?? 0, dinner: medicine.dinner ?? 0),
                     quantitySetOn: today)
        })

        // A document the setup cannot save fails the scenario: a "nothing found" reply must never
        // pass because the setup was broken.
        var problems: [String] = []
        let vault = DocumentVault.temporary()
        for document in setup.documents ?? [] {
            guard let kind = DocumentKind(rawValue: document.kind) else {
                problems.append("document \"\(document.title)\" has an unknown kind \"\(document.kind)\"")
                continue
            }
            if let text = document.expiry, Self.date(text) == nil {
                problems.append("document \"\(document.title)\" has an unreadable expiry \"\(text)\"")
            }
            let person = document.person ?? DocumentPeople.me
            if person != DocumentPeople.me, !(setup.people ?? []).contains(person) {
                problems.append("document \"\(document.title)\" is for \"\(person)\", who is not in the family list")
            }
            let stored = StoredDocument(kind: kind, person: person, title: document.title,
                                        fields: document.fields ?? [:], expiry: document.expiry.flatMap(Self.date),
                                        addedAt: dayBefore)
            do {
                try vault.save(stored, secrets: document.secrets)
            } catch {
                problems.append("document \"\(document.title)\" was not saved: \(error.localizedDescription)")
            }
        }
        let savedCount = ((try? vault.all()) ?? []).count
        let expectedCount = (setup.documents ?? []).filter { DocumentKind(rawValue: $0.kind) != nil }.count
        if savedCount != expectedCount {
            problems.append("\(savedCount) documents in the vault, the setup has \(expectedCount)")
        }
        documents = vault
        setupProblems = problems

        let offline = setup.offline ?? false
        let mailAccounts = (setup.mail?.accounts ?? []).map {
            MailAccount(address: $0.address, needsSignIn: $0.signedOut ?? false)
        }
        let firstAccount = mailAccounts.first?.address ?? ""
        let single = (setup.mail?.messages ?? []).map { message -> MemoryMailService.Stored in
            let sender = MailFacts.sender(message.from)
            let snippet = message.snippet ?? String((message.body ?? message.subject).prefix(120))
            return MemoryMailService.Stored(
                message: MailMessage(id: message.id, account: message.account ?? firstAccount,
                                     fromName: sender.name, fromAddress: sender.address,
                                     subject: message.subject, snippet: snippet,
                                     date: now.addingTimeInterval(-TimeInterval((message.ago ?? 60) * 60)),
                                     labels: message.labels ?? ["INBOX"]),
                body: message.body ?? snippet)
        }
        let many = (setup.mail?.many ?? []).flatMap { group -> [MemoryMailService.Stored] in
            let sender = MailFacts.sender(group.from)
            return (0..<max(group.count, 0)).map { index -> MemoryMailService.Stored in
                let minutes = (group.ago ?? 60) + index * (group.every ?? 60)
                return MemoryMailService.Stored(
                    message: MailMessage(id: "\(group.id)-\(index + 1)", account: group.account ?? firstAccount,
                                         fromName: sender.name, fromAddress: sender.address,
                                         subject: "\(group.subject) \(index + 1)", snippet: group.subject,
                                         date: now.addingTimeInterval(-TimeInterval(minutes * 60)),
                                         labels: group.labels ?? ["INBOX"]),
                    body: group.subject)
            }
        }
        mail = MemoryMailService(accounts: mailAccounts, messages: single + many, offline: offline)
        let model = ScenarioModelBox()
        self.model = model
        var dependencies = ToolRegistry.Dependencies(
            reminderStore: reminders,
            calendar: calendar,
            locale: Self.locale,
            now: { clock.now })
        dependencies.medicineStore = medicines
        dependencies.noteStore = notes
        dependencies.newsDesk = NewsDesk(
            loader: ScenarioNewsLoader(stories: setup.news ?? [], offline: offline),
            store: MemoryNewsSourceStore(), picker: TimeOrderPicker(), locale: Self.locale, now: { clock.now })
        dependencies.webSearch = ScenarioWebSearch(sources: setup.web ?? [], offline: offline)
        dependencies.contactStore = contacts
        dependencies.photoStore = photos
        dependencies.model = ModelCall { instructions, tools, prompt in
            try await model.current.respond(instructions, tools, prompt)
        }
        dependencies.pictureReader = ScenarioPictureReader(text: setup.pictureText)
        dependencies.mailService = mail
        dependencies.documentVault = vault
        dependencies.documentPeople = DocumentPeople.temporary(setup.people ?? [])
        let online = ScenarioOnlineBox()
        let onlineLog = OnlineLog()
        self.online = online
        self.onlineLog = onlineLog
        if let mode = setup.online {
            // Made-up details, never a real account; "no-token" is Settings with nothing in it.
            let credentials = mode == "on"
                ? OnlineCredentials(accountID: "0123456789abcdef0123456789abcdef", token: "scenario-token-not-a-real-one")
                : nil
            // Short limits, so a model that never answers is given up on quickly.
            dependencies.online = OnlineBrain(credentials: { credentials }, caller: ScenarioOnlineCaller(box: online),
                                              limits: OnlineLimits(first: .milliseconds(300), total: .milliseconds(700),
                                                                   least: .milliseconds(100)),
                                              log: onlineLog)
        }
        self.dependencies = dependencies
    }

    // MARK: What changed

    /// A count of everything in the stores, to tell what one turn changed.
    struct Snapshot: Equatable {
        var saved: Int
        var deleted: [String]
        var moved: [String: String]
        var completed: [String]
        var notes: [String]
        var contacts: [String]
        var albums: [String: Int]
        var mailsSent: Int
        var mailTrashed: Int
        var mailArchived: Int
        var documents: Int
    }

    func snapshot() -> Snapshot {
        Snapshot(
            saved: reminders.saved.count,
            deleted: reminders.deleted,
            moved: reminders.movedTo,
            completed: reminders.items.filter(\.isCompleted).map(\.id) + reminders.renamed.map { "renamed:\($0)" },
            notes: ((try? notes.all()) ?? []).map { "\($0.id)|\($0.text)" },
            contacts: ((try? contacts.all()) ?? []).map { "\($0.id)|\($0.name)|\($0.phones.map(\.number))|\($0.emails)|\($0.note)" },
            albums: Dictionary(photos.allAlbums.map { ($0.title, $0.members.count) }, uniquingKeysWith: { first, _ in first }),
            mailsSent: mail.sent.count,
            mailTrashed: mail.trashed.count,
            mailArchived: mail.archived.count,
            documents: ((try? documents.all()) ?? []).count)
    }

    // MARK: Reading the setup

    static func date(_ text: String) -> Date? {
        DueDateValidator(calendar: calendar).parse(text)?.date
    }

    static func due(_ text: String?) -> DueDate? {
        guard let text else { return nil }
        return DueDateValidator(calendar: calendar).parse(text)
    }

    /// The due date as the scenario files write it.
    nonisolated static func dueText(_ due: DueDate?) -> String {
        guard let due else { return "none" }
        let stamp = DueDateFormat.localTimestamp(due.date, timeZone: timeZone)
        return due.hasTime ? stamp : String(stamp.prefix(10))
    }

    private static func item(_ reminder: ScenarioSetup.Reminder) -> ReminderItem {
        ReminderItem(id: reminder.id, title: reminder.title, due: due(reminder.due),
                     isCompleted: reminder.completed ?? false,
                     repeats: reminder.repeat.flatMap(ReminderRepeat.init(code:)))
    }

    private static func reminderAccess(_ text: String?) -> ReminderAccess {
        switch text {
        case "denied": return .denied
        case "restricted": return .restricted
        default: return .granted
        }
    }

    private static func photoAccess(_ text: String?) -> PhotoAccess {
        switch text {
        case "limited": return .limited
        case "denied": return .denied
        default: return .full
        }
    }
}

/// The scenario's clock: fixed, moved on only by a turn's `advance`.
final class ScenarioClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date

    init(_ start: Date) {
        _now = start
    }

    var now: Date {
        lock.lock(); defer { lock.unlock() }
        return _now
    }

    func advance(minutes: Int) {
        lock.lock(); defer { lock.unlock() }
        _now = _now.addingTimeInterval(TimeInterval(minutes * 60))
    }
}

/// The model the next message reaches: the scripted stand-in in tests, the real one on the phone.
final class ScenarioModelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _current = ScriptedModel.call(nil)
    private var _reached = 0

    var current: ModelCall {
        lock.lock(); defer { lock.unlock() }
        _reached += 1
        return _current
    }

    func set(_ model: ModelCall) {
        lock.lock(); defer { lock.unlock() }
        _current = model
    }

    /// How many messages reached the model.
    var reached: Int {
        lock.lock(); defer { lock.unlock() }
        return _reached
    }
}

/// What the scripted online models answer this turn.
final class ScenarioOnlineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _current: ScenarioOnline?

    var current: ScenarioOnline? {
        lock.lock(); defer { lock.unlock() }
        return _current
    }

    func set(_ script: ScenarioOnline?) {
        lock.lock(); defer { lock.unlock() }
        _current = script
    }
}

/// The online models as the turn scripts them; never the network.
struct ScenarioOnlineCaller: OnlineModelCalling {
    let box: ScenarioOnlineBox

    struct Refused: Error {}

    func answer(model: String, system: String, user: String, credentials: OnlineCredentials) async throws -> String {
        let script = box.current
        let said = model == OnlineBrain.firstModel ? script?.first : script?.second
        guard let words = said, words != "error" else { throw Refused() }
        if words == "timeout" {
            try await Task.sleep(for: .seconds(30))
            throw Refused()
        }
        return words
    }
}

/// Reminders, in memory. Every query returns everything, as a store may over-fetch; the code
/// filters. Writes can be made to fail, and access refused.
final class ScenarioReminderStore: ReminderStore, @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [ReminderItem]
    private var _saved: [ReminderDraft] = []
    private var _deleted: [String] = []
    private var _movedTo: [String: String] = [:]
    private var _renamed: [String] = []
    private let access: ReminderAccess
    private let writeFails: Bool

    struct WriteFailure: LocalizedError {
        var errorDescription: String? { "Reminders refused the change" }
    }

    init(items: [ReminderItem], access: ReminderAccess, writeFails: Bool) {
        _items = items
        self.access = access
        self.writeFails = writeFails
    }

    var items: [ReminderItem] {
        lock.lock(); defer { lock.unlock() }
        return _items
    }

    var saved: [ReminderDraft] {
        lock.lock(); defer { lock.unlock() }
        return _saved
    }

    var deleted: [String] {
        lock.lock(); defer { lock.unlock() }
        return _deleted
    }

    /// Each reminder moved, with its due date as the scenario files write it.
    var movedTo: [String: String] {
        lock.lock(); defer { lock.unlock() }
        return _movedTo
    }

    func requestAccess() async -> ReminderAccess {
        access
    }

    func save(_ draft: ReminderDraft) async throws -> ReminderItem {
        if writeFails { throw WriteFailure() }
        lock.lock(); defer { lock.unlock() }
        _saved.append(draft)
        let item = ReminderItem(id: "new-\(_saved.count)", title: draft.title, due: draft.due, repeats: draft.repeats)
        _items.append(item)
        return item
    }

    func reminders(matching query: ReminderQuery) async throws -> [ReminderItem] {
        guard access == .granted else { throw ReminderStoreError.notFound }
        lock.lock(); defer { lock.unlock() }
        return _items
    }

    func reminder(id: String) async throws -> ReminderItem? {
        lock.lock(); defer { lock.unlock() }
        return _items.first { $0.id == id }
    }

    func delete(id: String) async throws {
        if writeFails { throw WriteFailure() }
        lock.lock(); defer { lock.unlock() }
        guard _items.contains(where: { $0.id == id }) else { throw ReminderStoreError.notFound }
        _items.removeAll { $0.id == id }
        _deleted.append(id)
    }

    func rename(id: String, to title: String) async throws {
        if writeFails { throw WriteFailure() }
        lock.lock(); defer { lock.unlock() }
        guard let index = _items.firstIndex(where: { $0.id == id }) else { throw ReminderStoreError.notFound }
        _items[index].title = title
        _renamed.append(id)
    }

    func setRepeat(id: String, to repeats: ReminderRepeat) async throws {
        if writeFails { throw WriteFailure() }
        lock.lock(); defer { lock.unlock() }
        guard let index = _items.firstIndex(where: { $0.id == id }) else { throw ReminderStoreError.notFound }
        _items[index].repeats = repeats
        _renamed.append(id)
    }

    var renamed: [String] {
        lock.lock(); defer { lock.unlock() }
        return _renamed
    }

    func complete(id: String) async throws {
        if writeFails { throw WriteFailure() }
        lock.lock(); defer { lock.unlock() }
        guard let index = _items.firstIndex(where: { $0.id == id }) else { throw ReminderStoreError.notFound }
        _items[index].isCompleted = true
    }

    func reschedule(id: String, to due: DueDate) async throws {
        if writeFails { throw WriteFailure() }
        lock.lock(); defer { lock.unlock() }
        guard let index = _items.firstIndex(where: { $0.id == id }) else { throw ReminderStoreError.notFound }
        _items[index].due = due
        _movedTo[id] = ScenarioWorld.dueText(due)
    }
}

/// What any web search finds, or no network at all.
struct ScenarioWebSearch: WebSearching {
    let sources: [ScenarioSetup.Source]
    let offline: Bool

    func search(_ query: String) async throws -> [WebSource] {
        if offline { throw URLError(.notConnectedToInternet) }
        return sources.compactMap { source in
            URL(string: source.url).map { WebSource(title: source.title, url: $0, text: source.text) }
        }
    }
}

/// Every news feed holds the scenario's stories, as RSS; or there is no network.
struct ScenarioNewsLoader: NewsLoader {
    let stories: [ScenarioSetup.Story]
    let offline: Bool

    func data(from url: URL) async throws -> Data {
        if offline { throw URLError(.notConnectedToInternet) }
        let items = stories.enumerated().map { index, story in
            """
            <item><title>\(Self.escaped(story.title))</title><link>\(Self.escaped(story.url))</link>\
            <description>\(Self.escaped(story.summary ?? story.title))</description>\
            <pubDate>Tue, 15 Dec 2026 0\(min(index, 9)):00:00 +0530</pubDate></item>
            """
        }.joined()
        let feed = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><rss version=\"2.0\"><channel><title>News</title>\(items)</channel></rss>"
        return Data(feed.utf8)
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// The text read from any picture given in the chat.
struct ScenarioPictureReader: PictureTextReading {
    let text: String?

    func text(in image: Data) async throws -> String {
        text ?? ""
    }
}
