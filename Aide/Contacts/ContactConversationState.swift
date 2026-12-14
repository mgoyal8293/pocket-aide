import Foundation

/// A contact as a reply shows it: its saved fields, a Call and Message per number, and Edit.
struct ContactCard: Identifiable, Equatable, Sendable {
    struct Field: Equatable, Sendable {
        let label: String
        let value: String
    }

    /// The contact's identifier in Contacts, which Edit opens.
    let id: String
    let name: String
    let fields: [Field]
    /// The numbers as stored, for the Call and Message buttons.
    let phones: [ContactPhone]
}

/// A contact reply built in code from what Contacts returned: its text, what is spoken, the cards
/// under it, and the Undo it offers.
struct ContactOutput: Equatable, Sendable {
    var text: String
    var spoken: String?
    var cards: [ContactCard] = []
    /// The change Undo reverses, when the reply made one.
    var undo: UUID?
}

/// The question Friday asked about a contact and is waiting for the answer to. `said` is
/// everything the owner said for this contact so far, which every saved field is checked against.
enum ContactPrompt: Equatable, Sendable {
    case name(ContactParse, said: String)
    case number(ContactParse, said: String)
    case detail(ContactField, contactID: String, said: String)
}

/// What Undo reverses: a contact Friday created (deleted by its identifier), or a detail Friday
/// added (the contact put back as it was).
enum ContactUndo: Equatable, Sendable {
    case created(id: String, name: String)
    case changed(before: SavedContact)
}

/// What the conversation remembers about contacts, kept in code: the contact last talked about
/// ("add his email too"), the question waiting for an answer, the owner's message this turn (what
/// the model's tools are checked against) and what the tools left for the chat. The changes Undo
/// can reverse outlive a new conversation, since their buttons stay on screen.
final class ContactConversationState: @unchecked Sendable {
    private let lock = NSLock()
    private var _focus: SavedContact?
    private var _prompt: ContactPrompt?
    private var _message = ""
    private var _turn: ContactOutput?
    private var undos: [UUID: ContactUndo] = [:]

    init() {}

    var focus: SavedContact? {
        lock.lock(); defer { lock.unlock() }
        return _focus
    }

    func setFocus(_ contact: SavedContact?) {
        lock.lock(); defer { lock.unlock() }
        _focus = contact
    }

    var prompt: ContactPrompt? {
        lock.lock(); defer { lock.unlock() }
        return _prompt
    }

    func setPrompt(_ prompt: ContactPrompt?) {
        lock.lock(); defer { lock.unlock() }
        _prompt = prompt
    }

    /// The owner's message this turn.
    var message: String {
        lock.lock(); defer { lock.unlock() }
        return _message
    }

    func beginTurn(message: String) {
        lock.lock(); defer { lock.unlock() }
        _message = message
        _turn = nil
    }

    func noteTurn(_ output: ContactOutput) {
        lock.lock(); defer { lock.unlock() }
        guard var turn = _turn else {
            _turn = output
            return
        }
        turn.text += "\n\n" + output.text
        turn.cards += output.cards
        turn.undo = output.undo ?? turn.undo
        turn.spoken = nil
        _turn = turn
    }

    func takeTurn() -> ContactOutput? {
        lock.lock(); defer { lock.unlock() }
        let turn = _turn
        _turn = nil
        return turn
    }

    func offerUndo(_ undo: ContactUndo) -> UUID {
        lock.lock(); defer { lock.unlock() }
        let token = UUID()
        undos[token] = undo
        return token
    }

    /// Removes and returns the change behind an Undo button; nil when it is unknown or was used.
    func takeUndo(_ token: UUID) -> ContactUndo? {
        lock.lock(); defer { lock.unlock() }
        return undos.removeValue(forKey: token)
    }

    /// Forgets the conversation: a new one. Undo buttons still on screen keep working.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        _focus = nil
        _prompt = nil
        _turn = nil
        _message = ""
    }
}
