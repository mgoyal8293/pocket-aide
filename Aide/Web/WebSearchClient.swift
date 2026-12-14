import Foundation

/// One piece of text a search returned, with the page it came from.
struct WebSource: Equatable, Sendable {
    let title: String
    let url: URL
    let text: String
}

/// Anything that turns search words into sources. Only the words given leave the phone.
protocol WebSearching: Sendable {
    func search(_ query: String) async throws -> [WebSource]
}

/// Searches nothing and finds nothing.
struct NoWebSearch: WebSearching {
    func search(_ query: String) async throws -> [WebSource] { [] }
}

enum WebSearchError: Error, Equatable {
    case badResponse
}

/// The HTTP call, kept apart so tests never touch the network. An ephemeral session: no cookies,
/// no cache, nothing of the owner's sent along with the question.
enum WebFetch {
    typealias Call = @Sendable (URLRequest) async throws -> Data

    /// Who is asking, as Wikimedia's access policy requires; it names the app, not the owner.
    static let userAgent = "Friday/1.0 (https://github.com/mgoyal8293/pocket-aide)"

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    static let live: Call = { request in
        var request = request
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw WebSearchError.badResponse
        }
        return data
    }
}

/// Wikipedia's own search (the MediaWiki Action API), with the opening paragraphs of the top three
/// pages in the same call. No key, no account.
struct WikipediaSearch: WebSearching {
    var fetch: WebFetch.Call = WebFetch.live

    func search(_ query: String) async throws -> [WebSource] {
        try Self.parse(try await fetch(Self.request(query)))
    }

    static func request(_ query: String) -> URLRequest {
        var components = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "generator", value: "search"),
            URLQueryItem(name: "gsrsearch", value: query),
            URLQueryItem(name: "gsrlimit", value: "3"),
            URLQueryItem(name: "prop", value: "extracts|info"),
            URLQueryItem(name: "exintro", value: "1"),
            URLQueryItem(name: "explaintext", value: "1"),
            URLQueryItem(name: "exsentences", value: "5"),
            URLQueryItem(name: "exlimit", value: "3"),
            URLQueryItem(name: "inprop", value: "url"),
            URLQueryItem(name: "redirects", value: "1"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "formatversion", value: "2"),
        ]
        return URLRequest(url: components.url!)
    }

    private struct Response: Decodable {
        struct Query: Decodable {
            let pages: [Page]?
        }
        struct Page: Decodable {
            let title: String
            let index: Int?
            let extract: String?
            let fullurl: String?
        }
        let query: Query?
    }

    /// The pages in search order. A search with no hits has no `query` at all: no sources.
    static func parse(_ data: Data) throws -> [WebSource] {
        let response = try JSONDecoder().decode(Response.self, from: data)
        let pages = (response.query?.pages ?? []).sorted { ($0.index ?? .max) < ($1.index ?? .max) }
        return pages.compactMap { page in
            guard let text = page.extract?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  let link = page.fullurl, let url = URL(string: link), url.scheme == "https"
            else { return nil }
            return WebSource(title: page.title, url: url, text: text)
        }
    }
}

/// DuckDuckGo's Instant Answer API: a short answer, a definition or an abstract when it has one.
/// No key, no account. Often empty for a whole question, so Wikipedia's search is asked as well.
struct InstantAnswerSearch: WebSearching {
    var fetch: WebFetch.Call = WebFetch.live

    func search(_ query: String) async throws -> [WebSource] {
        try Self.parse(try await fetch(Self.request(query)))
    }

    static func request(_ query: String) -> URLRequest {
        var components = URLComponents(string: "https://api.duckduckgo.com/")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "no_html", value: "1"),
            URLQueryItem(name: "no_redirect", value: "1"),
            URLQueryItem(name: "skip_disambig", value: "1"),
            URLQueryItem(name: "t", value: "friday"),
        ]
        return URLRequest(url: components.url!)
    }

    /// The answer, definition and abstract that have text and an https page to link to. Fields
    /// are read loosely, since `Answer` is not always a string.
    static func parse(_ data: Data) throws -> [WebSource] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WebSearchError.badResponse
        }
        func string(_ key: String) -> String {
            ((object[key] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func link(_ key: String) -> URL? {
            guard let url = URL(string: string(key)), url.scheme == "https" else { return nil }
            return url
        }
        let heading = string("Heading")
        var sources: [WebSource] = []
        let answer = string("Answer")
        if !answer.isEmpty, let url = link("AbstractURL") ?? link("DefinitionURL") {
            sources.append(WebSource(title: heading.isEmpty ? "DuckDuckGo" : heading, url: url, text: answer))
        }
        let definition = string("Definition")
        if !definition.isEmpty, let url = link("DefinitionURL") {
            let source = string("DefinitionSource")
            sources.append(WebSource(title: source.isEmpty ? heading : source, url: url, text: definition))
        }
        let abstract = string("AbstractText")
        if !abstract.isEmpty, let url = link("AbstractURL") {
            sources.append(WebSource(title: heading.isEmpty ? string("AbstractSource") : heading, url: url, text: abstract))
        }
        return sources
    }
}

/// Both services at once. One failing is fine while the other answers; the same page from both is
/// kept once.
struct CombinedWebSearch: WebSearching {
    var instant: any WebSearching = InstantAnswerSearch()
    var wikipedia: any WebSearching = WikipediaSearch()

    func search(_ query: String) async throws -> [WebSource] {
        async let first = Self.attempt(instant, query)
        async let second = Self.attempt(wikipedia, query)
        let results = [await first, await second]
        var found: [[WebSource]] = []
        var failure: Error?
        for result in results {
            switch result {
            case .success(let sources): found.append(sources)
            case .failure(let error): failure = failure ?? error
            }
        }
        if found.isEmpty, let failure {
            throw failure
        }
        var seen = Set<String>()
        return found.flatMap { $0 }.filter { seen.insert(Self.key($0.url)).inserted }
    }

    private static func attempt(_ service: any WebSearching, _ query: String) async -> Result<[WebSource], Error> {
        do {
            return .success(try await service.search(query))
        } catch {
            return .failure(error)
        }
    }

    private static func key(_ url: URL) -> String {
        url.absoluteString.lowercased().replacingOccurrences(of: "%20", with: "_")
    }
}
