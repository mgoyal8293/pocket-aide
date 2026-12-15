import Foundation

/// How a `MailQuery` is written as Gmail's `q` search, and the message to send as RFC 2822 text.
/// Plain code, so it can be tested.
enum GmailQuery {
    static func q(_ query: MailQuery) -> String {
        var parts: [String] = []
        if query.inboxOnly { parts.append("in:inbox") }
        switch query.bulk {
        case .any: break
        case .exclude: parts.append("-category:promotions -category:social")
        case .only: parts.append("{category:promotions category:social}")
        }
        if let category = query.category { parts.append("category:\(category.rawValue)") }
        if query.notFromMe { parts.append("-from:me") }
        if let from = query.from, !from.isEmpty {
            parts.append("from:(\(from))")
        }
        parts += query.words.map(term)
        if !query.anyWords.isEmpty {
            parts.append("{" + query.anyWords.map(term).joined(separator: " ") + "}")
        }
        // A time in seconds is exact in any time zone; a date would be read as midnight Pacific.
        if let after = query.after { parts.append("after:\(Int(after.timeIntervalSince1970))") }
        if let before = query.before { parts.append("before:\(Int(before.timeIntervalSince1970))") }
        return parts.joined(separator: " ")
    }

    private static func term(_ word: String) -> String {
        let clean = word.replacingOccurrences(of: "\"", with: "")
        return clean.contains(" ") ? "\"\(clean)\"" : clean
    }

    /// A plain-text message as RFC 2822 text, base64url encoded for `messages.send`'s `raw`.
    static func raw(from: String, to: String, subject: String, body: String) -> String {
        let encodedSubject = subject.allSatisfy(\.isASCII)
            ? subject
            : "=?UTF-8?B?" + Data(subject.utf8).base64EncodedString() + "?="
        let text = [
            "From: \(from)",
            "To: \(to)",
            "Subject: \(encodedSubject)",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: 8bit",
            "",
            body,
        ].joined(separator: "\r\n")
        return GoogleOAuth.base64URL(Data(text.utf8))
    }
}

/// Gmail's REST API, straight from the phone: no server in between.
final class GmailService: MailService, @unchecked Sendable {
    static let base = "https://gmail.googleapis.com/gmail/v1/users/me"

    let auth: GoogleAuth
    private let session: URLSession

    init(auth: GoogleAuth = .shared, session: URLSession = .shared) {
        self.auth = auth
        self.session = session
    }

    func accounts() async -> [MailAccount] {
        guard auth.keychain.clientID != nil else { return [] }
        return auth.keychain.accounts
    }

    /// One authorised GET or POST; a 401 renews the token once and tries again.
    private func call(_ account: String, _ make: (String) -> URLRequest) async throws -> Data {
        var token = try await auth.accessToken(for: account)
        for attempt in 0..<2 {
            var request = make(token)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 15
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, attempt == 0 {
                token = try await auth.accessToken(for: account, forceRefresh: true)
                continue
            }
            if status == 404 { throw MailError.notFound }
            if status == 429 { throw MailError.failed("Gmail asked Friday to slow down (its per-minute limit); try again in a minute") }
            guard (200..<300).contains(status) else {
                throw MailError.failed("Gmail answered \(status)")
            }
            return data
        }
        throw MailError.failed("Gmail refused the sign-in")
    }

    private struct ListResponse: Decodable {
        struct Ref: Decodable { let id: String }
        let messages: [Ref]?
        let resultSizeEstimate: Int?
        let nextPageToken: String?
    }

    private struct Header: Decodable {
        let name: String
        let value: String
    }

    private struct Part: Decodable {
        struct Body: Decodable { let data: String? }
        let mimeType: String?
        let headers: [Header]?
        let body: Body?
        let parts: [Part]?
    }

    private struct MessageResponse: Decodable {
        let id: String
        let labelIds: [String]?
        let snippet: String?
        let internalDate: String?
        let payload: Part?
    }

    private func listURL(_ query: MailQuery, limit: Int) -> URL {
        var components = URLComponents(string: Self.base + "/messages")!
        components.queryItems = [
            URLQueryItem(name: "q", value: GmailQuery.q(query)),
            URLQueryItem(name: "maxResults", value: String(max(1, min(limit, 100)))),
        ]
        return components.url!
    }

    func list(account: String, query: MailQuery, limit: Int) async throws -> MailListing {
        let url = listURL(query, limit: limit)
        let data = try await call(account) { _ in URLRequest(url: url) }
        let listed = try JSONDecoder().decode(ListResponse.self, from: data)
        let ids = (listed.messages ?? []).map(\.id)
        var messages: [MailMessage] = []
        try await withThrowingTaskGroup(of: MailMessage?.self) { group in
            for id in ids {
                group.addTask { try await self.metadata(account: account, id: id) }
            }
            for try await message in group {
                if let message { messages.append(message) }
            }
        }
        messages.sort { $0.date > $1.date }
        return MailListing(messages: messages, total: max(listed.resultSizeEstimate ?? 0, messages.count))
    }

    func count(account: String, query: MailQuery) async throws -> Int {
        let url = listURL(query, limit: 1)
        let data = try await call(account) { _ in URLRequest(url: url) }
        let listed = try JSONDecoder().decode(ListResponse.self, from: data)
        return listed.resultSizeEstimate ?? (listed.messages?.count ?? 0)
    }

    /// Headers and snippet only: `format=metadata`.
    private func metadata(account: String, id: String) async throws -> MailMessage? {
        var components = URLComponents(string: Self.base + "/messages/" + id)!
        components.queryItems = [
            URLQueryItem(name: "format", value: "metadata"),
            URLQueryItem(name: "metadataHeaders", value: "From"),
            URLQueryItem(name: "metadataHeaders", value: "Subject"),
        ]
        guard let url = components.url else { return nil }
        let data: Data
        do {
            data = try await call(account) { _ in URLRequest(url: url) }
        } catch MailError.notFound {
            return nil
        }
        let message = try JSONDecoder().decode(MessageResponse.self, from: data)
        let headers = message.payload?.headers ?? []
        func header(_ name: String) -> String {
            headers.first { $0.name.lowercased() == name.lowercased() }?.value ?? ""
        }
        let sender = MailFacts.sender(header("From"))
        let millis = Double(message.internalDate ?? "") ?? 0
        return MailMessage(id: message.id, account: account, fromName: sender.name, fromAddress: sender.address,
                           subject: header("Subject"), snippet: MailFacts.decoded(message.snippet ?? ""),
                           date: Date(timeIntervalSince1970: millis / 1000), labels: message.labelIds ?? [])
    }

    // MARK: Cleanup: ids, headers and labels

    /// `messages.list` with Gmail's own paging: ids only, up to 500 a page. A page costs 5 quota
    /// units and a header read (`messages.get`, metadata) 20, against 6,000 a minute per account
    /// (https://developers.google.com/workspace/gmail/api/reference/quota).
    func ids(account: String, query: MailQuery, pageToken: String?) async throws -> MailIDPage {
        var components = URLComponents(string: Self.base + "/messages")!
        var items = [
            URLQueryItem(name: "q", value: GmailQuery.q(query)),
            URLQueryItem(name: "maxResults", value: String(MailLimits.idPageSize)),
        ]
        if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        components.queryItems = items
        guard let url = components.url else { return MailIDPage(ids: [], next: nil) }
        let data = try await call(account) { _ in URLRequest(url: url) }
        let page = try JSONDecoder().decode(ListResponse.self, from: data)
        let next = page.nextPageToken.flatMap { $0.isEmpty ? nil : $0 }
        return MailIDPage(ids: (page.messages ?? []).map(\.id), next: next)
    }

    /// From and Subject only (`format=metadata`, the cheapest read Gmail has), a few at a time so
    /// one account stays inside Gmail's per-minute limit.
    func headers(account: String, ids: [String]) async throws -> [MailMessage] {
        var found: [String: MailMessage] = [:]
        let atOnce = 8
        var start = 0
        while start < ids.count {
            try Task.checkCancellation()
            let slice = Array(ids[start..<min(start + atOnce, ids.count)])
            try await withThrowingTaskGroup(of: MailMessage?.self) { group in
                for id in slice {
                    group.addTask { try await self.metadata(account: account, id: id) }
                }
                for try await message in group {
                    if let message { found[message.id] = message }
                }
            }
            start += atOnce
        }
        return ids.compactMap { found[$0] }
    }

    /// `messages.batchModify`: one call for up to 1000 ids. Only labels change - adding TRASH is
    /// Gmail's Trash, which keeps mail 30 days. The permanent delete endpoints are never called.
    func relabel(account: String, ids: [String], add: [String], remove: [String]) async throws {
        guard !ids.isEmpty, let url = URL(string: Self.base + "/messages/batchModify") else { return }
        var payload: [String: Any] = ["ids": Array(ids.prefix(MailLimits.largestRelabel))]
        if !add.isEmpty { payload["addLabelIds"] = add }
        if !remove.isEmpty { payload["removeLabelIds"] = remove }
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await call(account) { _ in
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            return request
        }
    }

    func body(account: String, id: String) async throws -> String {
        var components = URLComponents(string: Self.base + "/messages/" + id)!
        components.queryItems = [URLQueryItem(name: "format", value: "full")]
        guard let url = components.url else { throw MailError.notFound }
        let data = try await call(account) { _ in URLRequest(url: url) }
        let message = try JSONDecoder().decode(MessageResponse.self, from: data)
        guard let payload = message.payload else { return MailFacts.decoded(message.snippet ?? "") }
        if let plain = Self.text(in: payload, type: "text/plain") {
            return plain
        }
        if let html = Self.text(in: payload, type: "text/html") {
            return Self.stripped(html)
        }
        return MailFacts.decoded(message.snippet ?? "")
    }

    private static func text(in part: Part, type: String) -> String? {
        if part.mimeType?.lowercased() == type, let encoded = part.body?.data, let text = decodeBase64URL(encoded) {
            return text
        }
        for child in part.parts ?? [] {
            if let found = text(in: child, type: type) { return found }
        }
        return nil
    }

    static func decodeBase64URL(_ text: String) -> String? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// An HTML body as plain lines: tags out, entities decoded, blank runs squeezed.
    static func stripped(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<br\\s*/?>|</p>|</div>|</tr>|</li>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        text = MailFacts.decoded(text)
        text = text.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: " *\\n *", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func send(account: String, to: String, subject: String, body: String) async throws {
        guard let url = URL(string: Self.base + "/messages/send") else { return }
        let raw = GmailQuery.raw(from: account, to: to, subject: subject, body: body)
        let payload = try JSONSerialization.data(withJSONObject: ["raw": raw])
        _ = try await call(account) { _ in
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = payload
            return request
        }
    }

    /// The signed-in account's address, from Gmail's own profile.
    static func profileAddress(accessToken: String, session: URLSession) async throws -> String {
        var request = URLRequest(url: URL(string: base + "/profile")!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        struct Profile: Decodable { let emailAddress: String }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let profile = try? JSONDecoder().decode(Profile.self, from: data)
        else { throw MailError.failed("Gmail didn't say which account signed in") }
        return profile.emailAddress
    }
}
