import Foundation

/// The photo library with a limit on the permission question and a thumbnail. The change block's
/// limit is kept by `PhotoDesk`, which knows what the change was and so can say what came of it
/// when the block answers late. Reads that return straight away pass through.
struct TimedPhotoStore: PhotoStore {
    let base: any PhotoStore
    var limits: WaitLimits = .standard

    func access() -> PhotoAccess { base.access() }

    /// No answer in time leaves access as it was (not yet decided), and the desk says so.
    func requestAccess() async -> PhotoAccess {
        let base = self.base
        return (try? await Wait.run(within: limits.permission) { await base.requestAccess() }) ?? base.access()
    }

    func albums() throws -> [PhotoAlbum] { try base.albums() }
    func assets(_ query: PhotoQuery) throws -> [PhotoAsset] { try base.assets(query) }
    func members(of albumID: String, among ids: [String]) throws -> Set<String> {
        try base.members(of: albumID, among: ids)
    }

    func apply(_ change: PhotoChange) async throws -> PhotoChangeResult {
        try await base.apply(change)
    }

    func thumbnail(id: String, side: Double) async -> Data? {
        let base = self.base
        return (try? await Wait.run(within: limits.other) { await base.thumbnail(id: id, side: side) }) ?? nil
    }
}

/// Contacts with a limit on the permission question, the one call that waits for iOS. Reads and
/// writes are direct calls that return or throw.
struct TimedContactStore: ContactStore {
    let base: any ContactStore
    var limits: WaitLimits = .standard

    func access() -> ContactAccess { base.access() }

    func requestAccess() async -> ContactAccess {
        let base = self.base
        return (try? await Wait.run(within: limits.permission) { await base.requestAccess() }) ?? base.access()
    }

    func all() throws -> [SavedContact] { try base.all() }
    func contact(id: String) throws -> SavedContact? { try base.contact(id: id) }
    func add(_ draft: ContactDraft) throws -> SavedContact { try base.add(draft) }
    func update(_ contact: SavedContact) throws -> SavedContact { try base.update(contact) }
    func delete(id: String) throws { try base.delete(id: id) }
}

/// Reminders with a limit on the permission question and on reads, which wait for EventKit to call
/// back. A read that times out changed nothing. Saves, deletes and moves are direct EventKit
/// calls that return or throw, so they are not cut short: stopping one part way would leave the
/// owner not knowing whether it happened.
struct TimedReminderStore: ReminderStore {
    let base: any ReminderStore
    var limits: WaitLimits = .standard

    func requestAccess() async -> ReminderAccess {
        let base = self.base
        return (try? await Wait.run(within: limits.permission) { await base.requestAccess() }) ?? .unanswered
    }

    func save(_ draft: ReminderDraft) async throws -> ReminderItem { try await base.save(draft) }

    func reminders(matching query: ReminderQuery) async throws -> [ReminderItem] {
        let base = self.base
        return try await Wait.run(within: limits.other) { try await base.reminders(matching: query) }
    }

    func reminder(id: String) async throws -> ReminderItem? {
        let base = self.base
        return try await Wait.run(within: limits.other) { try await base.reminder(id: id) }
    }

    func delete(id: String) async throws { try await base.delete(id: id) }
    func reschedule(id: String, to due: DueDate) async throws { try await base.reschedule(id: id, to: due) }
    func complete(id: String) async throws { try await base.complete(id: id) }
    func rename(id: String, to title: String) async throws { try await base.rename(id: id, to: title) }
    func setRepeat(id: String, to repeats: ReminderRepeat) async throws { try await base.setRepeat(id: id, to: repeats) }
}

/// News feeds with a limit on each download.
struct TimedNewsLoader: NewsLoader {
    let base: any NewsLoader
    var limits: WaitLimits = .standard

    func data(from url: URL) async throws -> Data {
        let base = self.base
        return try await Wait.run(within: limits.other) { try await base.data(from: url) }
    }
}
