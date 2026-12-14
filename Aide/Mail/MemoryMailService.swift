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
    /// Every request fails as if there were no network.
    private let offline: Bool

    init(accounts: [MailAccount], messages: [Stored] = [], offline: Bool = false) {
        _accounts = accounts
        stored = messages
        self.offline = offline
    }

    var sent: [Sent] {
        lock.lock(); defer { lock.unlock() }
        return _sent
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
            if query.inboxOnly, !message.labels.contains("INBOX") { return false }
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
}
