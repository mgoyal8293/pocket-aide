import Foundation

/// One thumbnail in the strip under a message: a photo in the library (by its identifier), or a
/// picture given in the chat (its small JPEG).
struct PhotoThumb: Identifiable, Equatable, Sendable {
    let id: String
    var assetID: String?
    var data: Data?
}

/// The thumbnails under a message, and how many photos there are in all.
struct PhotoStrip: Equatable, Sendable {
    var thumbs: [PhotoThumb]
    var total: Int

    static let largest = 12

    init(assetIDs: [String]) {
        thumbs = assetIDs.prefix(Self.largest).map { PhotoThumb(id: $0, assetID: $0) }
        total = assetIDs.count
    }

    init(pictures: [DroppedPicture]) {
        thumbs = pictures.prefix(Self.largest).map { PhotoThumb(id: $0.id.uuidString, assetID: $0.assetID, data: $0.thumbnail) }
        total = pictures.count
    }
}

/// A picture given in the chat through the photo picker: the library photo it is, when iOS says,
/// and its data, for saving as a new photo when it is not one already.
struct DroppedPicture: Identifiable, Equatable, Sendable {
    let id: UUID
    var assetID: String?
    var data: Data?
    /// A small JPEG for the strip.
    var thumbnail: Data?

    init(id: UUID = UUID(), assetID: String?, data: Data?, thumbnail: Data?) {
        self.id = id
        self.assetID = assetID
        self.data = data
        self.thumbnail = thumbnail
    }
}

/// A photo reply built in code: its text, the strip of thumbnails, and the Yes or Undo it offers.
struct PhotoOutput: Equatable, Sendable {
    var text: String
    var spoken: String?
    var strip: PhotoStrip?
    /// The change waiting for Yes.
    var confirmation: UUID?
    /// The change Undo reverses.
    var undo: UUID?
}

/// The photos last shown or sorted ("those"), and where they were picked from.
struct PhotoPick: Equatable, Sendable {
    let ids: [String]
    /// "the last 5 screenshots taken yesterday"
    let description: String
    let sourceAlbumID: String?
    let sourceTitle: String?
}

/// An add or move shown with Yes and Cancel, made only on Yes.
struct PendingPhotoChange: Equatable, Sendable {
    let id: UUID
    let change: PhotoChange
    let pick: PhotoPick
    let targetTitle: String
    let createsAlbum: Bool
    let isMove: Bool
    /// The photos not already in the target album: what Undo takes out again.
    let newlyAdded: [String]
    /// Set when the photos are pictures given in the chat.
    let pictures: [DroppedPicture]
    /// How many items the target album held when the change was offered, when it already existed:
    /// read back after a change block that did not answer in time, to tell whether it happened.
    var targetCountBefore: Int? = nil
}

/// What Undo reverses, by album and photo identifiers.
struct PhotoUndo: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Photos added to an album, and for a move, the album they were taken out of.
        case sorted(albumID: String, title: String, added: [String], restoreTo: String?, restoreTitle: String?,
                    restore: [String], madeAlbum: Bool, newPhotos: Int)
        /// An empty album Friday made.
        case madeAlbum(albumID: String, title: String)
    }

    let kind: Kind
}

/// The question waiting for an answer: which album the pictures given in the chat go to, or -
/// for pictures sent from the message box with no words - whether they are a note or for an album.
enum PhotoPrompt: Equatable, Sendable {
    case album([DroppedPicture])
    case noteOrAlbum([DroppedPicture])
}

/// What the conversation remembers about photos, kept in code: the photos last talked about, the
/// question waiting for an answer, the change waiting for Yes, the owner's message this turn and
/// what the tools left for the chat. Undo outlives a new conversation, since its button stays.
final class PhotoConversationState: @unchecked Sendable {
    private let lock = NSLock()
    private var _selection: PhotoPick?
    private var _prompt: PhotoPrompt?
    private var _pending: PendingPhotoChange?
    private var _message = ""
    private var _turn: PhotoOutput?
    private var undos: [UUID: PhotoUndo] = [:]

    init() {}

    var selection: PhotoPick? {
        lock.lock(); defer { lock.unlock() }
        return _selection
    }

    func setSelection(_ pick: PhotoPick?) {
        lock.lock(); defer { lock.unlock() }
        _selection = pick
    }

    var prompt: PhotoPrompt? {
        lock.lock(); defer { lock.unlock() }
        return _prompt
    }

    func setPrompt(_ prompt: PhotoPrompt?) {
        lock.lock(); defer { lock.unlock() }
        _prompt = prompt
    }

    var pending: PendingPhotoChange? {
        lock.lock(); defer { lock.unlock() }
        return _pending
    }

    /// Only the newest change waits for Yes.
    func offer(_ change: PendingPhotoChange) {
        lock.lock(); defer { lock.unlock() }
        _pending = change
    }

    /// Removes and returns the waiting change, but only when it is the one with this id.
    func takePending(_ id: UUID) -> PendingPhotoChange? {
        lock.lock(); defer { lock.unlock() }
        guard let pending = _pending, pending.id == id else { return nil }
        _pending = nil
        return pending
    }

    var message: String {
        lock.lock(); defer { lock.unlock() }
        return _message
    }

    func beginTurn(message: String) {
        lock.lock(); defer { lock.unlock() }
        _message = message
        _turn = nil
    }

    func noteTurn(_ output: PhotoOutput) {
        lock.lock(); defer { lock.unlock() }
        guard var turn = _turn else {
            _turn = output
            return
        }
        turn.text += "\n\n" + output.text
        turn.strip = output.strip ?? turn.strip
        turn.confirmation = output.confirmation ?? turn.confirmation
        turn.undo = output.undo ?? turn.undo
        turn.spoken = nil
        _turn = turn
    }

    func takeTurn() -> PhotoOutput? {
        lock.lock(); defer { lock.unlock() }
        let turn = _turn
        _turn = nil
        return turn
    }

    func offerUndo(_ undo: PhotoUndo) -> UUID {
        lock.lock(); defer { lock.unlock() }
        let token = UUID()
        undos[token] = undo
        return token
    }

    func takeUndo(_ token: UUID) -> PhotoUndo? {
        lock.lock(); defer { lock.unlock() }
        return undos.removeValue(forKey: token)
    }

    /// Another of Friday's areas answered: "those" no longer means these photos.
    func moveOn() {
        lock.lock(); defer { lock.unlock() }
        _selection = nil
        _prompt = nil
    }

    /// A new conversation. Undo buttons still on screen keep working.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        _selection = nil
        _prompt = nil
        _pending = nil
        _turn = nil
        _message = ""
    }
}
