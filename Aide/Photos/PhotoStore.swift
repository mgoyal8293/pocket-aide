import Foundation

/// What Friday may do with the photo library.
enum PhotoAccess: Equatable, Sendable {
    case notDetermined
    /// Full access: every photo and album. Albums need it.
    case full
    /// Only the photos the owner chose to share; no albums.
    case limited
    case denied
    case restricted
}

/// The kinds of photo the owner can name, from PhotoKit's media types and subtypes.
enum PhotoKind: String, Equatable, Hashable, Sendable {
    case screenshot
    case video
    case selfie

    func noun(_ count: Int) -> String {
        let one = count == 1
        switch self {
        case .screenshot: return one ? "screenshot" : "screenshots"
        case .video: return one ? "video" : "videos"
        case .selfie: return one ? "selfie" : "selfies"
        }
    }
}

/// One user album: its identifier, its title and how many items it holds.
struct PhotoAlbum: Equatable, Sendable {
    let id: String
    let title: String
    let count: Int
}

/// One photo or video in the library.
struct PhotoAsset: Equatable, Sendable {
    let id: String
    let created: Date?
}

/// Which photos to read: taken in [from, to), of a kind, in an album, the newest `limit` of them.
struct PhotoQuery: Equatable, Sendable {
    var from: Date?
    var to: Date?
    var kind: PhotoKind?
    var albumID: String?
    var limit: Int?
}

/// Every change one command makes, carried out in a single change block so iOS asks once.
///
/// There is no way here to delete a photo from the library: a change can only create an album,
/// create new photos from pictures given in the chat, add photos to an album and take photos out
/// of an album. Taking a photo out of an album leaves it in the library.
struct PhotoChange: Equatable, Sendable {
    /// A new album to create; the photos go into it.
    var createAlbum: String?
    /// The existing album the photos go into.
    var addTo: String?
    /// Photos already in the library to add.
    var add: [String] = []
    /// Pictures given in the chat to save as new photos, then add.
    var newImages: [Data] = []
    /// The album photos are taken out of (a move, or an Undo).
    var removeFrom: String?
    var remove: [String] = []
    /// An album Friday made, removed again by Undo. Removing an album never removes its photos
    /// from the library.
    var deleteAlbum: String?
}

/// What a change block made: the album the photos went into, and the new photos' identifiers.
struct PhotoChangeResult: Equatable, Sendable {
    let albumID: String?
    let created: [String]
}

enum PhotoStoreError: LocalizedError, Equatable {
    case noAccess
    case albumGone

    var errorDescription: String? {
        switch self {
        case .noAccess: return "Friday does not have full access to Photos"
        case .albumGone: return "that album is no longer in Photos"
        }
    }
}

/// Where photos are read and sorted. The app uses `PhotoKitStore` (the owner's library); tests use
/// `MemoryPhotoStore`.
protocol PhotoStore: Sendable {
    func access() -> PhotoAccess
    /// Asks iOS the first time (its alert shows the usage description); afterwards returns the
    /// answer already given.
    func requestAccess() async -> PhotoAccess
    /// The owner's own albums.
    func albums() throws -> [PhotoAlbum]
    /// The photos matching `query`, newest first.
    func assets(_ query: PhotoQuery) throws -> [PhotoAsset]
    /// Which of `ids` are already in the album.
    func members(of albumID: String, among ids: [String]) throws -> Set<String>
    /// Makes every part of `change` in one change block.
    func apply(_ change: PhotoChange) async throws -> PhotoChangeResult
    /// A small JPEG of the photo, for the strip under a reply.
    func thumbnail(id: String, side: Double) async -> Data?
}

/// A photo library kept in memory: the default when nothing else is given, and the fake store
/// tests use. It counts the change blocks it was asked for.
final class MemoryPhotoStore: PhotoStore, @unchecked Sendable {
    struct Item: Equatable {
        let id: String
        let created: Date
        let kinds: Set<PhotoKind>
        var data: Data?
    }

    struct Album: Equatable {
        let id: String
        let title: String
        var members: [String]
    }

    private let lock = NSLock()
    private var _items: [Item]
    private var _albums: [Album]
    private var _access: PhotoAccess
    private let grantsAs: PhotoAccess
    private var _accessRequests = 0
    private var _changeBlocks: [PhotoChange] = []
    private var nextID = 1
    let failure: Error?

    init(_ items: [Item] = [], albums: [Album] = [], access: PhotoAccess = .full, grants: PhotoAccess = .full,
         failure: Error? = nil) {
        _items = items
        _albums = albums
        _access = access
        grantsAs = grants
        self.failure = failure
    }

    var items: [Item] {
        lock.lock(); defer { lock.unlock() }
        return _items
    }

    var allAlbums: [Album] {
        lock.lock(); defer { lock.unlock() }
        return _albums
    }

    func album(titled title: String) -> Album? {
        allAlbums.first { $0.title == title }
    }

    var accessRequests: Int {
        lock.lock(); defer { lock.unlock() }
        return _accessRequests
    }

    /// Every change block asked for, in order.
    var changeBlocks: [PhotoChange] {
        lock.lock(); defer { lock.unlock() }
        return _changeBlocks
    }

    func access() -> PhotoAccess {
        lock.lock(); defer { lock.unlock() }
        return _access
    }

    func requestAccess() async -> PhotoAccess {
        answerAccessRequest()
    }

    private func answerAccessRequest() -> PhotoAccess {
        lock.lock(); defer { lock.unlock() }
        if _access == .notDetermined {
            _accessRequests += 1
            _access = grantsAs
        }
        return _access
    }

    func albums() throws -> [PhotoAlbum] {
        lock.lock(); defer { lock.unlock() }
        guard _access == .full else { throw PhotoStoreError.noAccess }
        return _albums.map { PhotoAlbum(id: $0.id, title: $0.title, count: $0.members.count) }
    }

    func assets(_ query: PhotoQuery) throws -> [PhotoAsset] {
        lock.lock(); defer { lock.unlock() }
        guard _access == .full else { throw PhotoStoreError.noAccess }
        var found = _items
        if let albumID = query.albumID {
            let members = Set(_albums.first { $0.id == albumID }?.members ?? [])
            found = found.filter { members.contains($0.id) }
        }
        if let from = query.from { found = found.filter { $0.created >= from } }
        if let to = query.to { found = found.filter { $0.created < to } }
        if let kind = query.kind { found = found.filter { $0.kinds.contains(kind) } }
        found.sort { $0.created > $1.created }
        if let limit = query.limit { found = Array(found.prefix(limit)) }
        return found.map { PhotoAsset(id: $0.id, created: $0.created) }
    }

    func members(of albumID: String, among ids: [String]) throws -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        let members = Set(_albums.first { $0.id == albumID }?.members ?? [])
        return Set(ids.filter { members.contains($0) })
    }

    func apply(_ change: PhotoChange) async throws -> PhotoChangeResult {
        try applyLocked(change)
    }

    private func applyLocked(_ change: PhotoChange) throws -> PhotoChangeResult {
        lock.lock(); defer { lock.unlock() }
        _changeBlocks.append(change)
        if let failure { throw failure }
        guard _access == .full else { throw PhotoStoreError.noAccess }
        var created: [String] = []
        for data in change.newImages {
            let id = "new-photo-\(nextID)"
            nextID += 1
            _items.append(Item(id: id, created: Date(), kinds: [], data: data))
            created.append(id)
        }
        var albumID = change.addTo
        if let title = change.createAlbum {
            let id = "new-album-\(nextID)"
            nextID += 1
            _albums.append(Album(id: id, title: title, members: []))
            albumID = id
        }
        if let albumID {
            guard let index = _albums.firstIndex(where: { $0.id == albumID }) else { throw PhotoStoreError.albumGone }
            for id in change.add + created where !_albums[index].members.contains(id) {
                _albums[index].members.append(id)
            }
        }
        if let source = change.removeFrom {
            guard let index = _albums.firstIndex(where: { $0.id == source }) else { throw PhotoStoreError.albumGone }
            _albums[index].members.removeAll { change.remove.contains($0) }
        }
        if let gone = change.deleteAlbum {
            guard _albums.contains(where: { $0.id == gone }) else { throw PhotoStoreError.albumGone }
            // The album only; every photo stays in `items`.
            _albums.removeAll { $0.id == gone }
        }
        return PhotoChangeResult(albumID: albumID, created: created)
    }

    func thumbnail(id: String, side: Double) async -> Data? {
        nil
    }
}
