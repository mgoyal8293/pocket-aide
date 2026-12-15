import Foundation

/// A made-up mailbox in memory, for the tests and the phone's conversation check: it reads a
/// `MailQuery` the way Gmail's search would for these cases, and records what was sent. Never
/// real mail.
final class MemoryMailService: MailService, @unchecked Sendable {
    struct Stored: Sendable {
        var message: MailMessage
        var body: String
    }

    struct Sent: Equatable, Sendable {
        var account: String
        var to: String
        var subject: String
        var body: String
    }

    private let lock = NSLock()
    private var _accounts: [MailAccount]
    private var stored: [Stored]
    private var _sent: [Sent] = []
    private var _relabels = 0
    private var _headerReads = 0
    /// Every request fails as if there were no network.
    private let offline: Bool
    /// Ids per page, so tests can make Gmail's paging take several pages.
    private let pageSize: Int
    /// The label changes that go through before every later one fails, as when Gmail stops
    /// answering part way through a cleanup. Nil: all go through.
    var relabelsBeforeFailing: Int?
    /// The label changes answered before every later one is made but never answered, as when
    /// Gmail does the work and the answer is lost. Nil: all are answered.
    var relabelsBeforeHanging: Int?

    init(accounts: [MailAccount], messages: [Stored] = [], offline: Bool = false, pageSize: Int = MailLimits.idPageSize) {
        _accounts = accounts
        stored = messages
        self.offline = offline
        self.pageSize = max(1, pageSize)
    }

    var sent: [Sent] {
        lock.lock(); defer { lock.unlock() }
        return _sent
    }

    /// How many label-change calls were made.
    var relabels: Int {
        lock.lock(); defer { lock.unlock() }
        return _relabels
    }

    /// How many messages' headers were read.
    var headerReads: Int {
        lock.lock(); defer { lock.unlock() }
        return _headerReads
    }

    /// The messages now in Trash, and those archived (out of the inbox, not in Trash).
    var trashed: [String] {
        lock.lock(); defer { lock.unlock() }
        return stored.filter { $0.message.labels.contains("TRASH") }.map(\.message.id)
    }

    var archived: [String] {
        lock.lock(); defer { lock.unlock() }
        return stored.filter { !$0.message.labels.contains("TRASH") && !$0.message.labels.contains("INBOX") }.map(\.message.id)
    }

    /// One message's labels now.
    func labels(_ id: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return stored.first { $0.message.id == id }?.message.labels ?? []
    }

    func accounts() async -> [MailAccount] {
        lock.lock(); defer { lock.unlock() }
        return _accounts
    }

    private func usable(_ account: String) throws {
        if offline { throw URLError(.notConnectedToInternet) }
        lock.lock(); defer { lock.unlock() }
        guard let found = _accounts.first(where: { $0.address == account }) else { throw MailError.noAccounts }
        if found.needsSignIn { throw MailError.signedOut(account) }
    }

    private func matching(_ account: String, _ query: MailQuery) -> [MailMessage] {
        lock.lock(); defer { lock.unlock() }
        return stored.map(\.message).filter { message in
            guard message.account == account else { return false }
            // Gmail's search leaves Trash out.
            if message.labels.contains("TRASH") { return false }
            if query.inboxOnly, !message.labels.contains("INBOX") { return false }
            if let category = query.category {
                let tagged = message.labels.contains(category.label)
                let untagged = !message.labels.contains { $0.hasPrefix("CATEGORY_") }
                if !(tagged || (category == .primary && untagged)) { return false }
            }
            if query.notFromMe, message.fromAddress.lowercased() == account.lowercased() { return false }
            switch query.bulk {
            case .any: break
            case .exclude: if message.isBulk { return false }
            case .only: if !message.isBulk { return false }
            }
            if let after = query.after, message.date < after { return false }
            if let before = query.before, message.date >= before { return false }
            let sender = (message.fromName + " " + message.fromAddress).lowercased()
            if let from = query.from, !sender.contains(from.lowercased()) { return false }
            let text = (sender + " " + message.subject + " " + message.snippet).lowercased()
            if !query.words.allSatisfy({ text.contains($0.lowercased()) }) { return false }
            if !query.anyWords.isEmpty, !query.anyWords.contains(where: { text.contains($0.lowercased()) }) { return false }
            return true
        }
        .sorted { $0.date > $1.date }
    }

    func list(account: String, query: MailQuery, limit: Int) async throws -> MailListing {
        try usable(account)
        let found = matching(account, query)
        return MailListing(messages: Array(found.prefix(limit)), total: found.count)
    }

    func count(account: String, query: MailQuery) async throws -> Int {
        try usable(account)
        return matching(account, query).count
    }

    func body(account: String, id: String) async throws -> String {
        try usable(account)
        lock.lock(); defer { lock.unlock() }
        guard let found = stored.first(where: { $0.message.account == account && $0.message.id == id }) else {
            throw MailError.notFound
        }
        return found.body
    }

    func send(account: String, to: String, subject: String, body: String) async throws {
        try usable(account)
        lock.lock(); defer { lock.unlock() }
        _sent.append(Sent(account: account, to: to, subject: subject, body: body))
    }

    func ids(account: String, query: MailQuery, pageToken: String?) async throws -> MailIDPage {
        try usable(account)
        let all = matching(account, query).map(\.id)
        let start = min(Int(pageToken ?? "0") ?? 0, all.count)
        let end = min(start + min(pageSize, MailLimits.idPageSize), all.count)
        return MailIDPage(ids: Array(all[start..<end]), next: end < all.count ? String(end) : nil)
    }

    func headers(account: String, ids: [String]) async throws -> [MailMessage] {
        try usable(account)
        lock.lock(); defer { lock.unlock() }
        _headerReads += ids.count
        return ids.compactMap { id in stored.first { $0.message.account == account && $0.message.id == id }?.message }
    }

    func relabel(account: String, ids: [String], add: [String], remove: [String]) async throws {
        try usable(account)
        let hangs = try applyLabels(account: account, ids: ids, add: add, remove: remove)
        if hangs {
            try await Task.sleep(for: .seconds(60))
        }
    }

    /// The change itself; true when its answer should never come.
    private func applyLabels(account: String, ids: [String], add: [String], remove: [String]) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard ids.count <= MailLimits.largestRelabel else {
            throw MailError.failed("Gmail answered 400: more than 1000 ids in one call")
        }
        if let allowed = relabelsBeforeFailing, _relabels >= allowed {
            throw MailError.failed("Gmail answered 500")
        }
        let hangs = relabelsBeforeHanging.map { _relabels >= $0 } ?? false
        _relabels += 1
        let wanted = Set(ids)
        for index in stored.indices where stored[index].message.account == account && wanted.contains(stored[index].message.id) {
            var labels = stored[index].message.labels.filter { !remove.contains($0) }
            for label in add where !labels.contains(label) { labels.append(label) }
            stored[index].message.labels = labels
        }
        return hangs
    }
}
