import Foundation

/// The Cloudflare account and API token he pasted into Settings. Never logged, never shown in full.
struct OnlineCredentials: Equatable, Sendable {
    var accountID: String
    var token: String

    /// A Cloudflare account id: 32 hexadecimal characters.
    static func isAccountID(_ text: String) -> Bool {
        text.range(of: "^[0-9a-fA-F]{32}$", options: .regularExpression) != nil
    }

    /// An API token: one line of letters, digits, "-" and "_", at least 20 long.
    static func isToken(_ text: String) -> Bool {
        text.range(of: "^[A-Za-z0-9_-]{20,}$", options: .regularExpression) != nil
    }
}

/// One online model answering one request: the model's words, or an error.
protocol OnlineModelCalling: Sendable {
    func answer(model: String, system: String, user: String, credentials: OnlineCredentials) async throws -> String
}

/// How long the online understanding may take. The first model has `first`; the second gets what
/// is left of `total`, and is not tried with less than `least`.
struct OnlineLimits: Equatable, Sendable {
    var first: Duration
    var total: Duration
    var least: Duration

    static let standard = OnlineLimits(first: .milliseconds(2500), total: .milliseconds(4500), least: .milliseconds(500))
}

/// What was sent the last time, kept on the phone for the tests and the scenarios: the masked words
/// and the whole changing part of the prompt. Never his token.
final class OnlineLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _words: String?
    private var _prompt: String?
    private var _models: [String] = []

    init() {}

    func record(words: String, prompt: String) {
        lock.lock(); defer { lock.unlock() }
        _words = words
        _prompt = prompt
    }

    func tried(_ model: String) {
        lock.lock(); defer { lock.unlock() }
        _models.append(model)
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        _words = nil
        _prompt = nil
        _models = []
    }

    /// The request words as sent, masked; nil when nothing was sent.
    var words: String? {
        lock.lock(); defer { lock.unlock() }
        return _words
    }

    var prompt: String? {
        lock.lock(); defer { lock.unlock() }
        return _prompt
    }

    /// The models asked, in order.
    var models: [String] {
        lock.lock(); defer { lock.unlock() }
        return _models
    }
}

/// Understanding a request Friday's own rules did not, by asking a free online model - only the
/// masked words of the request, the intent list, the clock and, for a follow-up, the last turn or
/// two. Workers AI's Gemma 4 first, with thinking off; on a timeout, an error or an answer that does
/// not check out, Llama 4 Scout once, in the time left; then nothing, and Friday carries on with the
/// phone's own model and rules.
final class OnlineBrain: Sendable {
    static let firstModel = "@cf/google/gemma-4-26b-a4b-it"
    static let secondModel = "@cf/meta/llama-4-scout-17b-16e-instruct"

    let credentials: @Sendable () -> OnlineCredentials?
    let caller: any OnlineModelCalling
    let limits: OnlineLimits
    let log: OnlineLog

    init(credentials: @escaping @Sendable () -> OnlineCredentials?, caller: any OnlineModelCalling,
         limits: OnlineLimits = .standard, log: OnlineLog = OnlineLog()) {
        self.credentials = credentials
        self.caller = caller
        self.limits = limits
        self.log = log
    }

    /// The phone's own: the details from the Keychain, read at each request so a change in
    /// Settings counts at once.
    static func live() -> OnlineBrain {
        let keychain = OnlineKeychain(secrets: KeychainMailSecrets(service: OnlineKeychain.service))
        return OnlineBrain(credentials: { keychain.credentials }, caller: CloudflareWorkersAI())
    }

    /// Whether an account id and a token are both set.
    var isConfigured: Bool {
        credentials() != nil
    }

    /// The answer, checked; nil when nothing is set, both models failed, or neither answer checked
    /// out. `earlier` is the last turn or two as lines ("Owner: ...", "Friday: ..."), for a
    /// follow-up only; it is masked here like the words.
    func understand(_ words: String, earlier: [String] = [], now: Date, calendar: Calendar) async -> OnlineAnswer? {
        guard let credentials = credentials() else { return nil }
        let mask = OnlineMask.mask(words)
        var next = mask.originals.count + 1
        let maskedEarlier = earlier.map { line -> String in
            // Numbers in the earlier turns are masked too, never put back: only his request's own
            // placeholders can come back as slot values.
            let masked = OnlineMask.mask(line, startingAt: next)
            next += masked.originals.count
            return masked.text.replacingOccurrences(of: "\\[N([0-9]+)\\]", with: "[number]", options: .regularExpression)
        }
        let system = OnlinePrompt.system
        let user = OnlinePrompt.user(words: mask.text, earlier: maskedEarlier, now: now, calendar: calendar)
        log.record(words: mask.text, prompt: user)

        let clock = ContinuousClock()
        let started = clock.now
        let caller = self.caller
        for (index, model) in [Self.firstModel, Self.secondModel].enumerated() {
            let elapsed = started.duration(to: clock.now)
            let limit = index == 0 ? limits.first : limits.total - elapsed
            guard limit >= limits.least else { break }
            log.tried(model)
            do {
                let content = try await Wait.run(within: limit) {
                    try await caller.answer(model: model, system: system, user: user, credentials: credentials)
                }
                if let answer = OnlinePrompt.validate(content, mask: mask, calendar: calendar) {
                    return answer
                }
            } catch {
                if Task.isCancelled { return nil }
                continue
            }
        }
        return nil
    }
}

/// Workers AI over its REST API: POST /accounts/{account_id}/ai/run/{model} with the token as a
/// Bearer header, chat messages, temperature 0 and a short answer. Gemma 4 is asked with thinking
/// off. Neither model is on Cloudflare's JSON-mode list, so the JSON is asked for in the prompt and
/// checked in code.
struct CloudflareWorkersAI: OnlineModelCalling {
    enum Failure: Error, Equatable, LocalizedError {
        case badAccount
        /// Workers AI said no: 401/403 a token problem, 429 the day's free allowance or the
        /// per-minute limit used up, 5xx Cloudflare's side.
        case status(Int)
        case unreadable

        var errorDescription: String? {
            switch self {
            case .badAccount: return "the account id is not one Cloudflare uses"
            case .status(let code): return "Workers AI answered \(code)"
            case .unreadable: return "Workers AI's answer could not be read"
            }
        }
    }

    var session: URLSession = .shared

    static func endpoint(model: String, accountID: String) -> URL? {
        guard OnlineCredentials.isAccountID(accountID) else { return nil }
        return URL(string: "https://api.cloudflare.com/client/v4/accounts/\(accountID)/ai/run/\(model)")
    }

    /// The request, apart from sending it, so the tests can read exactly what would go.
    static func request(model: String, system: String, user: String, credentials: OnlineCredentials) throws -> URLRequest {
        guard let url = endpoint(model: model, accountID: credentials.accountID) else { throw Failure.badAccount }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body(model: model, system: system, user: user),
                                                      options: [.sortedKeys])
        return request
    }

    static func body(model: String, system: String, user: String) -> [String: Any] {
        var body: [String: Any] = [
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
            "temperature": 0,
        ]
        if model == OnlineBrain.firstModel {
            // Gemma 4 thinks first unless told not to; thinking used the whole budget in the
            // measurement and returned nothing.
            body["max_completion_tokens"] = 300
            body["chat_template_kwargs"] = ["enable_thinking": false]
        } else {
            body["max_tokens"] = 300
        }
        return body
    }

    func answer(model: String, system: String, user: String, credentials: OnlineCredentials) async throws -> String {
        let request = try Self.request(model: model, system: system, user: user, credentials: credentials)
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Failure.status(code) }
        guard let text = Self.content(data) else { throw Failure.unreadable }
        return text
    }

    /// The model's words from either answer shape Workers AI uses: `result.response` (a string, or
    /// the object itself), or `result.choices[0].message.content` as OpenAI writes it.
    static func content(_ data: Data) -> String? {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let result = top["result"] as? [String: Any] ?? top
        if let text = result["response"] as? String {
            return text
        }
        if let object = result["response"] as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: object),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        if let choices = result["choices"] as? [[String: Any]], let first = choices.first,
           let message = first["message"] as? [String: Any], let text = message["content"] as? String {
            return text
        }
        return nil
    }
}

/// The Cloudflare details in the Keychain, under their own service name.
struct OnlineKeychain: Sendable {
    static let service = "io.github.mgoyal8293.pocketaide.online"
    let secrets: any MailSecrets

    private static let accountKey = "accountID"
    private static let tokenKey = "token"

    var accountID: String? {
        nonEmpty(secrets.string(Self.accountKey))
    }

    var token: String? {
        nonEmpty(secrets.string(Self.tokenKey))
    }

    /// Both, or nil: with only one set Friday works exactly as with neither.
    var credentials: OnlineCredentials? {
        guard let accountID, let token else { return nil }
        return OnlineCredentials(accountID: accountID, token: token)
    }

    func setAccountID(_ value: String?) {
        secrets.set(nonEmpty(value), for: Self.accountKey)
    }

    func setToken(_ value: String?) {
        secrets.set(nonEmpty(value), for: Self.tokenKey)
    }

    func clear() {
        secrets.set(nil, for: Self.accountKey)
        secrets.set(nil, for: Self.tokenKey)
    }

    /// "••••••••3f9a": only the last 4 shown.
    static func masked(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return String(repeating: "•", count: 8) + String(value.suffix(4))
    }

    private func nonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty ?? true) ? nil : trimmed
    }
}
