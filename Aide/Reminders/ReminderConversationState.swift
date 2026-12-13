import Foundation

/// A delete or move waiting for the owner to tap Yes or Cancel. Nothing changes until Yes.
struct PendingReminderChange: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case delete
        case move(to: DueDate)
    }

    let id: UUID
    let reminder: ReminderItem
    let kind: Kind

    init(id: UUID = UUID(), reminder: ReminderItem, kind: Kind) {
        self.id = id
        self.reminder = reminder
        self.kind = kind
    }
}

/// What the conversation remembers about reminders, kept in code rather than in the model:
/// the reminders the last list showed (so "the 1pm one" means one of those), and the one change
/// waiting for Yes or Cancel.
final class ReminderConversationState: @unchecked Sendable {
    private let lock = NSLock()
    private var _lastListed: [ReminderItem] = []
    private var _pending: PendingReminderChange?
    private var _offeredThisTurn: PendingReminderChange?

    init() {}

    var lastListed: [ReminderItem] {
        lock.lock(); defer { lock.unlock() }
        return _lastListed
    }

    func setLastListed(_ items: [ReminderItem]) {
        lock.lock(); defer { lock.unlock() }
        _lastListed = items
    }

    var pending: PendingReminderChange? {
        lock.lock(); defer { lock.unlock() }
        return _pending
    }

    /// Holds a change for confirmation, replacing any earlier one that was never answered.
    /// Only one change is offered per reply, since the reply carries one Yes; a second one in the
    /// same turn is refused and returns false.
    @discardableResult
    func offer(_ change: PendingReminderChange) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard _offeredThisTurn == nil else { return false }
        _pending = change
        _offeredThisTurn = change
        return true
    }

    /// The change offered since the last call, so the chat can show its Yes and Cancel buttons.
    func takeOffered() -> PendingReminderChange? {
        lock.lock(); defer { lock.unlock() }
        let offered = _offeredThisTurn
        _offeredThisTurn = nil
        return offered
    }

    /// Removes and returns the pending change, but only when it is the one with this id.
    func takePending(_ id: UUID) -> PendingReminderChange? {
        lock.lock(); defer { lock.unlock() }
        guard let pending = _pending, pending.id == id else { return nil }
        _pending = nil
        return pending
    }

    /// Keeps the last list in step after a change was made.
    func replaceListed(id: String, with item: ReminderItem?) {
        lock.lock(); defer { lock.unlock() }
        if let item {
            _lastListed = _lastListed.map { $0.id == id ? item : $0 }
        } else {
            _lastListed.removeAll { $0.id == id }
        }
    }
}
