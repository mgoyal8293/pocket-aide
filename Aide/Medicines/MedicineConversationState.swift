import Foundation

/// A button under one of Friday's replies that does something when tapped: open a medicine from
/// the list, or start a refill, a dosage change or a quantity update for the one shown.
struct ChatAction: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case openMedicine(UUID)
        case refill(UUID)
        case changeDosage(UUID)
        case updateQuantity(UUID)
    }

    let id: UUID
    let title: String
    let kind: Kind

    init(id: UUID = UUID(), title: String, kind: Kind) {
        self.id = id
        self.title = title
        self.kind = kind
    }
}

/// A medicine reply built in code from the store: its text, any buttons under it, the removal
/// waiting for Yes, and whether iOS should be asked for notifications once it is shown.
struct MedicineOutput: Equatable, Sendable {
    var text: String
    var actions: [ChatAction] = []
    var confirmation: UUID?
    var asksNotificationPermission = false
}

/// The question Friday asked last and is waiting for the answer to, so a bare "30" or "half" is
/// understood without the model.
enum MedicinePrompt: Equatable, Sendable {
    /// How many tablets are being added.
    case refill(UUID)
    /// The new total.
    case quantity(UUID)
    /// Tablets per slot, asked one slot at a time in `DoseSlots.names` order.
    case dosage(UUID, answered: [Double])
    /// A medicine being added: its name, then the tablets in hand, then each slot.
    case add(name: String?, quantity: Double?, answered: [Double])
}

/// A removal waiting for Yes or Cancel. Nothing is removed until Yes.
struct PendingMedicineRemoval: Equatable, Sendable {
    let id: UUID
    let medicineID: UUID
    let name: String
}

/// What the conversation remembers about medicines, kept in code: the medicine last talked about
/// (what "it" means), the names last listed, the question waiting for an answer, the removal
/// waiting for Yes, and what this turn's medicine tools left for the chat (buttons, Yes and
/// Cancel, a notification question).
final class MedicineConversationState: @unchecked Sendable {
    struct Named: Equatable, Sendable {
        let id: UUID
        let name: String
    }

    private let lock = NSLock()
    private var _focus: Named?
    private var _listed: [Named] = []
    private var _prompt: MedicinePrompt?
    private var _pendingRemoval: PendingMedicineRemoval?
    private var _turn: MedicineOutput?

    init() {}

    var focus: Named? {
        lock.lock(); defer { lock.unlock() }
        return _focus
    }

    func setFocus(_ medicine: Medicine?) {
        lock.lock(); defer { lock.unlock() }
        _focus = medicine.map { Named(id: $0.id, name: $0.name) }
    }

    var listed: [Named] {
        lock.lock(); defer { lock.unlock() }
        return _listed
    }

    func setListed(_ medicines: [Medicine]) {
        lock.lock(); defer { lock.unlock() }
        _listed = medicines.map { Named(id: $0.id, name: $0.name) }
        if medicines.count == 1 {
            _focus = Named(id: medicines[0].id, name: medicines[0].name)
        }
    }

    var prompt: MedicinePrompt? {
        lock.lock(); defer { lock.unlock() }
        return _prompt
    }

    func setPrompt(_ prompt: MedicinePrompt?) {
        lock.lock(); defer { lock.unlock() }
        _prompt = prompt
    }

    var pendingRemoval: PendingMedicineRemoval? {
        lock.lock(); defer { lock.unlock() }
        return _pendingRemoval
    }

    func offerRemoval(_ removal: PendingMedicineRemoval) {
        lock.lock(); defer { lock.unlock() }
        _pendingRemoval = removal
    }

    /// Removes and returns the pending removal, but only when it is the one with this id.
    func takeRemoval(_ id: UUID) -> PendingMedicineRemoval? {
        lock.lock(); defer { lock.unlock() }
        guard let pending = _pendingRemoval, pending.id == id else { return nil }
        _pendingRemoval = nil
        return pending
    }

    /// Whether this id is the removal waiting for Yes or Cancel.
    func owns(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return _pendingRemoval?.id == id
    }

    /// A medicine tool's output this turn: its buttons and any Yes or notification question are
    /// kept for the chat. The text reaches the owner through the reply board.
    func noteTurn(_ output: MedicineOutput) {
        lock.lock(); defer { lock.unlock() }
        guard var turn = _turn else {
            _turn = output
            return
        }
        turn.text += "\n\n" + output.text
        turn.actions += output.actions
        turn.confirmation = turn.confirmation ?? output.confirmation
        turn.asksNotificationPermission = turn.asksNotificationPermission || output.asksNotificationPermission
        _turn = turn
    }

    /// What the medicine tools left this turn, emptying it; nil when none ran.
    func takeTurn() -> MedicineOutput? {
        lock.lock(); defer { lock.unlock() }
        let turn = _turn
        _turn = nil
        return turn
    }

    /// Forgets everything: a new conversation.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        _focus = nil
        _listed = []
        _prompt = nil
        _pendingRemoval = nil
        _turn = nil
    }
}
