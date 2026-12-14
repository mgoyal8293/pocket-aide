import Foundation

/// A delete or move waiting for the owner to tap Yes or Cancel. Nothing changes until Yes.
struct PendingReminderChange: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case delete
        case move(to: DueDate)
        /// A reminder like one that already exists, created only on Yes.
        case create(ReminderDraft)
        /// A reminder marked done (completed, history kept) on Yes.
        case complete
        /// A new title on Yes.
        case rename(String)
        /// Several reminders deleted on one Yes ("delete all reminders", "clear today's").
        case deleteMany([ReminderItem])
        /// A new repeat for a reminder ("make gym only weekdays", "make it monthly").
        case setRepeat(ReminderRepeat)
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

/// One exchange in short form, for the running summary.
struct ConversationTurn: Equatable, Sendable {
    let owner: String
    let reply: String
}

/// The last listing asked for, so "what about tomorrow?" can repeat it with a new range.
struct ListedRequest: Equatable, Sendable {
    let range: ReminderRange
    let includeCompleted: Bool
}

/// What a position in the last list points at.
enum ListedPosition: Equatable, Sendable {
    case item(ReminderItem)
    /// That reminder was shown but has since been deleted.
    case deleted(ReminderItem)
    /// The last list had no such position (or there was no list).
    case outOfRange(count: Int)
}

/// What the conversation remembers, kept in code rather than in the model: the topic, the
/// reminders the last list showed with their positions (so "the second one" or "the 1pm one"
/// means one of those), the reminder last created or picked out (so "move it" means that one),
/// the last few turns in short form, and the one change waiting for Yes or Cancel.
///
/// A fresh model session is made for every message, and `ConversationSummary` turns this into
/// the text its instructions carry, so the thread survives without the model remembering it.
final class ReminderConversationState: @unchecked Sendable {
    /// After this long with no message, the next one starts a fresh conversation.
    static let freshStartGap: TimeInterval = 3 * 60 * 60
    /// The most turns held; the summary may carry fewer to fit its budget.
    static let maximumTurns = 6

    private let lock = NSLock()
    /// Exactly as shown, in the order shown; position 1 is the first line.
    private var _shown: [ReminderItem] = []
    /// Ids from `_shown` deleted since, kept so later positions do not shift.
    private var _deletedIDs: Set<String> = []
    private var _lastRequest: ListedRequest?
    private var _focus: ReminderItem?
    private var _topic: String?
    private var _turns: [ConversationTurn] = []
    private var _lastMessageAt: Date?
    private var _pending: PendingReminderChange?
    private var _offeredThisTurn: PendingReminderChange?
    /// Counts every exchange recorded, so "the reply just before this message" can be told apart
    /// from an older one. Never trimmed with the turns.
    private var _turnCount = 0
    /// The exchange in which a list, a created reminder or a change card was last shown.
    private var _shownAtTurn: Int?
    /// What is read aloud for a reminder reply built in code this turn: the title first, then a
    /// short time ("buy medicine, today at 2:27 AM").
    private var _spoken: [String] = []
    /// "Which one do you mean?" after "delete this" with several shown: each button's reminder.
    private var _choices: [UUID: ReminderItem] = [:]
    private var _choiceRequest: ReminderFollowUp?
    /// The owner's words this turn, so a tool can tell "at midnight" said from a midnight the model
    /// wrote for a date with no time.
    private var _ownerMessage: String?
    /// A reminder being put together over several messages, waiting for its missing part.
    private var _draft: ReminderDraftState?
    /// The reminder last created in this conversation, for "delete the last one I added".
    private var _lastCreated: ReminderItem?
    /// The last move made on Yes - the reminder as it was before - for "undo".
    private var _lastMove: ReminderItem?
    /// "Which one do you mean?" asked in words: the change asked for and the reminders named.
    private var _asking: (request: ReminderFollowUp, items: [ReminderItem])?

    init() {}

    var draft: ReminderDraftState? {
        lock.lock(); defer { lock.unlock() }
        return _draft
    }

    func setDraft(_ draft: ReminderDraftState?) {
        lock.lock(); defer { lock.unlock() }
        _draft = draft
    }

    var lastCreated: ReminderItem? {
        lock.lock(); defer { lock.unlock() }
        return _lastCreated
    }

    func noteCreated(_ item: ReminderItem) {
        lock.lock(); defer { lock.unlock() }
        _lastCreated = item
    }

    var lastMove: ReminderItem? {
        lock.lock(); defer { lock.unlock() }
        return _lastMove
    }

    func noteMoved(from before: ReminderItem?) {
        lock.lock(); defer { lock.unlock() }
        _lastMove = before
    }

    var asking: (request: ReminderFollowUp, items: [ReminderItem])? {
        lock.lock(); defer { lock.unlock() }
        return _asking
    }

    /// Remembers "Which one do you mean?" and the reminders it named; they are also the list shown,
    /// so "the second one" counts among them.
    func setAsking(_ request: ReminderFollowUp?, items: [ReminderItem]) {
        lock.lock()
        _asking = request.map { ($0, items) }
        lock.unlock()
        if request != nil {
            setLastListed(items)
        }
    }

    var ownerMessage: String? {
        lock.lock(); defer { lock.unlock() }
        return _ownerMessage
    }

    func setOwnerMessage(_ message: String?) {
        lock.lock(); defer { lock.unlock() }
        _ownerMessage = message
    }

    // MARK: The last list

    /// The reminders the last list showed that still exist, in the order shown.
    var lastListed: [ReminderItem] {
        lock.lock(); defer { lock.unlock() }
        return _shown.filter { !_deletedIDs.contains($0.id) }
    }

    /// The last list as shown, position by position, with whether each was deleted since.
    var shownPositions: [(item: ReminderItem, deleted: Bool)] {
        lock.lock(); defer { lock.unlock() }
        return _shown.map { ($0, _deletedIDs.contains($0.id)) }
    }

    var lastRequest: ListedRequest? {
        lock.lock(); defer { lock.unlock() }
        return _lastRequest
    }

    /// Remembers a listing that was shown: what it showed and, when given, what was asked for.
    func setLastListed(_ items: [ReminderItem], request: ListedRequest? = nil) {
        lock.lock(); defer { lock.unlock() }
        _shown = items
        _deletedIDs = []
        _shownAtTurn = _turnCount
        // One reminder shown is the one "it" means next.
        _focus = items.count == 1 ? items[0] : nil
        if let request {
            _lastRequest = request
            _topic = "reminders"
        }
    }

    /// The reminder at a 1-based position in the last list, as the owner counts them.
    func item(atPosition position: Int) -> ListedPosition {
        lock.lock(); defer { lock.unlock() }
        guard position >= 1, position <= _shown.count else {
            return .outOfRange(count: _shown.count)
        }
        let item = _shown[position - 1]
        return _deletedIDs.contains(item.id) ? .deleted(item) : .item(item)
    }

    // MARK: The reminder "it" means

    /// The reminder last created, picked out on its own, or moved.
    var focus: ReminderItem? {
        lock.lock(); defer { lock.unlock() }
        return _focus
    }

    func setFocus(_ item: ReminderItem) {
        lock.lock(); defer { lock.unlock() }
        _focus = item
        _topic = "reminders"
        _shownAtTurn = _turnCount
    }

    /// True when the reply just before this message showed reminders - a list, a reminder created,
    /// or a delete or move waiting for Yes - so "delete this" or "move it" can only mean one of
    /// those. A tap, or any other reply since, ends it.
    var shownJustBefore: Bool {
        lock.lock(); defer { lock.unlock() }
        guard let shown = _shownAtTurn else { return false }
        return shown == _turnCount - 1
    }

    // MARK: What is read aloud

    /// Keeps a title-first line to read aloud for this turn's reminder reply.
    func noteSpoken(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        _spoken.append(line)
    }

    /// The lines kept since the last call, emptying them.
    func takeSpoken() -> [String] {
        lock.lock(); defer { lock.unlock() }
        let taken = _spoken
        _spoken = []
        return taken
    }

    // MARK: "Which one do you mean?"

    /// Remembers the buttons under "Which one do you mean?" and what was asked.
    func setChoices(_ choices: [UUID: ReminderItem], for request: ReminderFollowUp) {
        lock.lock(); defer { lock.unlock() }
        _choices = choices
        _choiceRequest = request
    }

    /// The reminder a tapped button names and what was asked; the buttons are used up.
    func takeChoice(_ id: UUID) -> (item: ReminderItem, request: ReminderFollowUp)? {
        lock.lock(); defer { lock.unlock() }
        guard let item = _choices[id], let request = _choiceRequest else { return nil }
        _choices = [:]
        _choiceRequest = nil
        return (item, request)
    }

    // MARK: Topic and turns

    var topic: String? {
        lock.lock(); defer { lock.unlock() }
        return _topic
    }

    /// Names the subject of the conversation when something other than reminders is talked
    /// about ("medicines"), so the summary says what "it" now means.
    func setTopic(_ topic: String) {
        lock.lock(); defer { lock.unlock() }
        _topic = topic
    }

    var turns: [ConversationTurn] {
        lock.lock(); defer { lock.unlock() }
        return _turns
    }

    /// Keeps one exchange, dropping the oldest beyond `maximumTurns`.
    func recordTurn(owner: String, reply: String) {
        lock.lock(); defer { lock.unlock() }
        _turns.append(ConversationTurn(owner: owner, reply: reply))
        _turnCount += 1
        if _turns.count > Self.maximumTurns {
            _turns.removeFirst(_turns.count - Self.maximumTurns)
        }
    }

    /// Drops the remembered turns only, for when even one message no longer fits the model.
    func forgetTurns() {
        lock.lock(); defer { lock.unlock() }
        _turns = []
    }

    // MARK: Starting fresh

    /// Notes a message or a tap at `now`. Returns true when the gap since the last one was long
    /// enough that the conversation was started fresh first.
    @discardableResult
    func noteMessage(at now: Date) -> Bool {
        lock.lock()
        let stale = _lastMessageAt.map { now.timeIntervalSince($0) >= Self.freshStartGap } ?? false
        lock.unlock()
        if stale {
            reset()
        }
        lock.lock(); defer { lock.unlock() }
        _lastMessageAt = now
        return stale
    }

    /// Notes a Yes or Cancel tap at `now`. A tap answers what is on screen, so it never starts
    /// fresh, but it counts as activity for the gap before the next message.
    func noteTap(at now: Date) {
        lock.lock(); defer { lock.unlock() }
        _lastMessageAt = now
    }

    /// Forgets the whole thread: list, request, topic, turns and any change waiting for Yes.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        _shown = []
        _deletedIDs = []
        _lastRequest = nil
        _focus = nil
        _topic = nil
        _turns = []
        _pending = nil
        _offeredThisTurn = nil
        _shownAtTurn = nil
        _spoken = []
        _choices = [:]
        _choiceRequest = nil
        _draft = nil
        _asking = nil
        _lastCreated = nil
        _lastMove = nil
    }

    // MARK: The change waiting for Yes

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
        _focus = change.reminder
        _topic = "reminders"
        _shownAtTurn = _turnCount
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

    /// Keeps the last list and the reminder "it" means in step after a change was made. A deleted
    /// one keeps its place in the list, so "the third one" still means the third line shown.
    func replaceListed(id: String, with item: ReminderItem?) {
        lock.lock(); defer { lock.unlock() }
        if let item {
            _shown = _shown.map { $0.id == id ? item : $0 }
            if _focus?.id == id {
                _focus = item
                // "Moved ..." shows it, so "delete it" next still means it.
                _shownAtTurn = _turnCount
            }
        } else {
            if _shown.contains(where: { $0.id == id }) {
                _deletedIDs.insert(id)
            }
            if _focus?.id == id { _focus = nil }
        }
    }
}
