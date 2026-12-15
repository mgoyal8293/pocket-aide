import Foundation

/// One Gmail account Friday is signed in to. Only its address and whether Google has ended the
/// sign-in are kept here; its tokens live in the Keychain (`MailKeychain`).
struct MailAccount: Codable, Equatable, Sendable, Identifiable {
    var address: String
    /// Google ended the sign-in (a Testing-mode token past 7 days, a password change, access
    /// revoked): "Sign in to <address> again".
    var needsSignIn = false

    var id: String { address }

    init(address: String, needsSignIn: Bool = false) {
        self.address = address
        self.needsSignIn = needsSignIn
    }
}

/// One message as the list read it: headers and Gmail's own snippet, never the body.
struct MailMessage: Equatable, Sendable {
    var id: String
    /// The address of the account it was read from.
    var account: String
    var fromName: String
    var fromAddress: String
    var subject: String
    /// Gmail's "short part of the message text", entities decoded.
    var snippet: String
    var date: Date
    var labels: [String]

    /// The Gmail web link for this message, in the account it came from.
    var webLink: URL { MailLinks.message(id, account: account) }

    /// "HDFC Bank", or the part before @ when the sender gave no name.
    var sender: String {
        let name = fromName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        return fromAddress.split(separator: "@").first.map(String.init) ?? fromAddress
    }

    /// Promotions and Social: left out of "needs you".
    var isBulk: Bool {
        labels.contains("CATEGORY_PROMOTIONS") || labels.contains("CATEGORY_SOCIAL")
    }
}

/// What one search asks Gmail for. The live client writes it as a Gmail `q`; the fake mailbox
/// in tests and the phone's conversation check reads it directly.
struct MailQuery: Equatable, Sendable {
    enum Bulk: Equatable, Sendable {
        /// Promotions and Social included.
        case any
        /// Promotions and Social left out - the pre-filter for "needs you".
        case exclude
        /// Only Promotions and Social, for their count.
        case only
    }

    /// A sender's name or address, or part of it.
    var from: String?
    /// Every word must appear in the sender, subject or text.
    var words: [String] = []
    /// At least one of these must appear.
    var anyWords: [String] = []
    var after: Date?
    var before: Date?
    var inboxOnly = false
    var bulk = Bulk.any
    /// One of Gmail's inbox categories ("Promotions"), for counting and clearing.
    var category: MailCategory?
    /// Leaves out what he sent himself ("who sends me most mail").
    var notFromMe = false
}

/// Gmail's inbox categories, as he names them.
enum MailCategory: String, Equatable, Sendable, CaseIterable {
    case promotions
    case social
    case updates
    case forums
    case primary

    /// "Promotions", as Gmail's tab shows it.
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// The label Gmail puts on a message in this category.
    var label: String {
        self == .primary ? "CATEGORY_PERSONAL" : "CATEGORY_" + rawValue.uppercased()
    }
}

/// A page of messages and how many there are in all, as Gmail estimates it.
struct MailListing: Equatable, Sendable {
    var messages: [MailMessage]
    var total: Int
}

/// One page of message ids from Gmail's own paging, and the token for the next page (nil on the
/// last one).
struct MailIDPage: Equatable, Sendable {
    var ids: [String]
    var next: String?
}

enum MailError: Error, Equatable, LocalizedError {
    /// No OAuth client ID has been entered in Settings > Gmail.
    case notSetUp
    case noAccounts
    /// Google ended the sign-in for this account.
    case signedOut(String)
    case notFound
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notSetUp: return "Gmail isn't set up yet"
        case .noAccounts: return "no Gmail account is signed in"
        case .signedOut(let account): return "Google ended the sign-in for \(account)"
        case .notFound: return "that mail is no longer there"
        case .failed(let reason): return reason
        }
    }
}

/// Reading and sending mail. The app talks to Gmail (`GmailService`); tests and the phone's
/// conversation check use a fake mailbox (`MemoryMailService`), so no real mail, address or token
/// is ever in the repository.
protocol MailService: Sendable {
    /// The accounts signed in, in the order they were added.
    func accounts() async -> [MailAccount]
    /// Messages matching the query, newest first, with headers and snippet.
    func list(account: String, query: MailQuery, limit: Int) async throws -> MailListing
    /// How many messages match, as Gmail estimates it.
    func count(account: String, query: MailQuery) async throws -> Int
    /// One message's plain text, fetched when he asks to open it. Never stored.
    func body(account: String, id: String) async throws -> String
    /// Sends a plain-text message from the account. Called only after Yes.
    func send(account: String, to: String, subject: String, body: String) async throws
    /// One page of the ids matching the query, newest first, with Gmail's own paging (at most
    /// `MailLimits.idPageSize` a page).
    func ids(account: String, query: MailQuery, pageToken: String?) async throws -> MailIDPage
    /// The From and Subject of these messages (metadata only, never a body), in the order given;
    /// a message that is gone is left out.
    func headers(account: String, ids: [String]) async throws -> [MailMessage]
    /// Adds and removes labels on at most `MailLimits.largestRelabel` messages in one call: TRASH
    /// added moves them to Trash, INBOX removed archives them. Called only after Yes, or for Undo.
    /// Nothing is ever deleted for good.
    func relabel(account: String, ids: [String], add: [String], remove: [String]) async throws
}

/// Gmail's own limits on the calls a cleanup makes.
enum MailLimits {
    /// Gmail's largest `messages.list` page.
    static let idPageSize = 500
    /// Gmail's limit of ids in one `messages.batchModify`.
    static let largestRelabel = 1000
}

/// No mail at all: the default, so tests that do not need it never reach a network.
struct NoMailService: MailService {
    func accounts() async -> [MailAccount] { [] }
    func list(account: String, query: MailQuery, limit: Int) async throws -> MailListing { MailListing(messages: [], total: 0) }
    func count(account: String, query: MailQuery) async throws -> Int { 0 }
    func body(account: String, id: String) async throws -> String { throw MailError.notFound }
    func send(account: String, to: String, subject: String, body: String) async throws { throw MailError.noAccounts }
    func ids(account: String, query: MailQuery, pageToken: String?) async throws -> MailIDPage { MailIDPage(ids: [], next: nil) }
    func headers(account: String, ids: [String]) async throws -> [MailMessage] { [] }
    func relabel(account: String, ids: [String], add: [String], remove: [String]) async throws { throw MailError.noAccounts }
}

enum MailLinks {
    /// The Gmail web link to one message, opened in the account it belongs to: the account's
    /// address takes the place of the `/u/0/` index, which depends on the order of signed-in
    /// accounts in the browser.
    static func message(_ id: String, account: String) -> URL {
        let user = account.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? account
        let message = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id
        return URL(string: "https://mail.google.com/mail/u/\(user)/#all/\(message)")
            ?? URL(string: "https://mail.google.com/")!
    }
}
