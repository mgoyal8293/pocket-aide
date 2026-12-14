import Foundation

/// One message reduced to one line, cached on the phone so "what did I miss?" is quick. Never the
/// body: the sender, the subject, and a due date or amount copied from the message.
struct MailDigest: Codable, Equatable, Sendable {
    /// Gmail's message id, unique within its account.
    var id: String
    var account: String
    var sender: String
    var fromAddress: String
    /// "Credit card statement - due 5 Jan, ₹12,340".
    var line: String
    var date: Date
    var needsYou: Bool
    /// When it was written to the phone; it goes 7 days after, if it was not summarised first.
    var cachedAt: Date

    var webLink: URL { MailLinks.message(id, account: account) }

    init(_ message: MailMessage, cachedAt: Date) {
        id = message.id
        account = message.account
        sender = message.sender
        fromAddress = message.fromAddress
        line = MailFacts.line(subject: message.subject, snippet: message.snippet)
        date = message.date
        needsYou = MailFacts.needsYou(message)
        self.cachedAt = cachedAt
    }

    /// How long a digest is kept when it has not been summarised.
    static let kept: TimeInterval = 7 * 24 * 60 * 60

    /// The digests still within their 7 days.
    static func pruned(_ digests: [MailDigest], now: Date) -> [MailDigest] {
        digests.filter { now.timeIntervalSince($0.cachedAt) < kept }
    }
}

/// Where the digests and the time of the last summary are kept.
protocol MailDigestStore: AnyObject, Sendable {
    func digests() -> [MailDigest]
    func save(_ digests: [MailDigest])
    var lastSummary: Date? { get }
    func setLastSummary(_ date: Date)
    /// "Sign out everywhere": every digest and the summary time go.
    func deleteAll()
}

/// In memory: tests and the phone's conversation check.
final class MemoryMailDigestStore: MailDigestStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [MailDigest] = []
    private var summary: Date?

    init(_ digests: [MailDigest] = [], lastSummary: Date? = nil) {
        stored = digests
        summary = lastSummary
    }

    func digests() -> [MailDigest] {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    func save(_ digests: [MailDigest]) {
        lock.lock(); defer { lock.unlock() }
        stored = digests
    }

    var lastSummary: Date? {
        lock.lock(); defer { lock.unlock() }
        return summary
    }

    func setLastSummary(_ date: Date) {
        lock.lock(); defer { lock.unlock() }
        summary = date
    }

    func deleteAll() {
        lock.lock(); defer { lock.unlock() }
        stored = []
        summary = nil
    }
}

/// A file in Friday's own Application Support folder, written with file protection that still
/// lets it be read after the phone's first unlock, so the background refresh can add to it while
/// the phone is locked.
final class FileMailDigestStore: MailDigestStore, @unchecked Sendable {
    private struct Contents: Codable {
        var digests: [MailDigest]
        var lastSummary: Date?
    }

    private let lock = NSLock()
    let url: URL

    init(url: URL) {
        self.url = url
    }

    static func live() -> FileMailDigestStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("Mail", isDirectory: true)
        return FileMailDigestStore(url: folder.appendingPathComponent("digests.json"))
    }

    private func read() -> Contents {
        guard let data = try? Data(contentsOf: url),
              let contents = try? JSONDecoder().decode(Contents.self, from: data)
        else { return Contents(digests: [], lastSummary: nil) }
        return contents
    }

    private func write(_ contents: Contents) {
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        guard let data = try? JSONEncoder().encode(contents) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func digests() -> [MailDigest] {
        lock.lock(); defer { lock.unlock() }
        return read().digests
    }

    func save(_ digests: [MailDigest]) {
        lock.lock(); defer { lock.unlock() }
        var contents = read()
        contents.digests = digests
        write(contents)
    }

    var lastSummary: Date? {
        lock.lock(); defer { lock.unlock() }
        return read().lastSummary
    }

    func setLastSummary(_ date: Date) {
        lock.lock(); defer { lock.unlock() }
        var contents = read()
        contents.lastSummary = date
        write(contents)
    }

    func deleteAll() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url)
    }
}
