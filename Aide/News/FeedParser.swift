import Foundation

/// One item of a feed, as the publisher wrote it.
struct FeedItem: Equatable, Sendable {
    var title: String
    var link: URL?
    var published: Date?
    /// The item's description or summary, as plain text (tags removed, entities decoded).
    var summary: String
    /// The publisher Google News names in an item's `<source>` element; nil in a publisher's own feed.
    var sourceName: String?
}

struct ParsedFeed: Equatable, Sendable {
    var title: String?
    var items: [FeedItem]
}

enum FeedParserError: Error, Equatable {
    /// The document is not RSS or Atom (an HTML page, for example).
    case notAFeed
    /// The XML could not be read.
    case unreadable
}

/// Reads RSS 2.0, RSS 1.0 (RDF) and Atom with Foundation's `XMLParser`.
///
/// `XMLParser` ships with iOS, so there is no package to keep up to date, and the two formats
/// differ in only a handful of element names, which this delegate maps. Text is gathered as the
/// parser hands it over (including CDATA), so entities are decoded by the parser, not here.
final class FeedParser: NSObject, XMLParserDelegate {
    static func parse(_ data: Data) throws -> ParsedFeed {
        let delegate = FeedParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        let finished = parser.parse()
        guard let root = delegate.root else {
            throw finished ? FeedParserError.notAFeed : FeedParserError.unreadable
        }
        guard ["rss", "rdf:rdf", "feed"].contains(root) else { throw FeedParserError.notAFeed }
        // A feed cut short still gives the items read before the break.
        if !finished && delegate.items.isEmpty { throw FeedParserError.unreadable }
        return ParsedFeed(title: delegate.feedTitle, items: delegate.items)
    }

    private var root: String?
    private var stack: [String] = []
    /// The text of each open element; a child's text is added to its parent's when it closes,
    /// so markup nested in Atom content still reaches the content.
    private var texts: [String] = []
    private var feedTitle: String?
    private var items: [FeedItem] = []

    /// The item being read.
    private var current: Item?

    private struct Item {
        var title = ""
        var link: URL?
        var alternateLink: URL?
        var guidLink: URL?
        var published: Date?
        var updated: Date?
        var description: String?
        var content: String?
        var sourceName: String?
        var isPermaLink = true
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        let name = elementName.lowercased()
        if root == nil {
            root = name
            if !["rss", "rdf:rdf", "feed"].contains(name) {
                parser.abortParsing()
                return
            }
        }
        stack.append(name)
        texts.append("")
        if name == "item" || name == "entry" {
            current = Item()
            return
        }
        // Only the item's own children: an Atom <source> nests its own title and link.
        guard var item = current, stack.count >= 2, ["item", "entry"].contains(stack[stack.count - 2]) else { return }
        if name == "link", let href = attributes["href"] {
            // Atom: <link rel="alternate" href="..."/>; a link with no rel is alternate too.
            let rel = attributes["rel"] ?? "alternate"
            if rel == "alternate", item.alternateLink == nil,
               let url = URL(string: href.trimmingCharacters(in: .whitespacesAndNewlines)) {
                item.alternateLink = url
            }
        }
        if name == "guid" {
            item.isPermaLink = attributes["isPermaLink"]?.lowercased() != "false"
        }
        current = item
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if !texts.isEmpty { texts[texts.count - 1] += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if !texts.isEmpty { texts[texts.count - 1] += String(decoding: CDATABlock, as: UTF8.self) }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let name = elementName.lowercased()
        let raw = texts.popLast() ?? ""
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        defer {
            if !stack.isEmpty { stack.removeLast() }
            if !texts.isEmpty { texts[texts.count - 1] += raw }
        }

        if name == "item" || name == "entry" {
            if let item = current {
                finish(item)
            }
            current = nil
            return
        }

        guard current != nil else {
            // The feed's own title: <rss><channel><title>, <rdf:RDF><channel><title>, <feed><title>.
            if name == "title", feedTitle == nil, stack.count >= 2 {
                let parent = stack[stack.count - 2]
                if parent == "channel" || parent == "feed" {
                    feedTitle = NewsText.collapsed(value)
                }
            }
            return
        }

        guard var item = current, stack.count >= 2, ["item", "entry"].contains(stack[stack.count - 2]) else { return }
        switch name {
        case "title":
            item.title = value
        case "link":
            if item.link == nil, !value.isEmpty, let url = URL(string: value) {
                item.link = url
            }
        case "guid", "id":
            if item.isPermaLink, value.hasPrefix("http"), let url = URL(string: value) {
                item.guidLink = url
            }
        case "pubdate", "dc:date", "published":
            if item.published == nil { item.published = FeedDate.parse(value) }
        case "updated":
            item.updated = FeedDate.parse(value)
        case "description", "summary":
            if item.description == nil { item.description = value }
        case "content:encoded", "content":
            if item.content == nil { item.content = value }
        case "source":
            // RSS <source> names the publisher (Google News); Atom's nests a whole feed's details.
            if root == "rss", !value.isEmpty { item.sourceName = NewsText.collapsed(value) }
        default:
            break
        }
        current = item
    }

    private func finish(_ item: Item) {
        // A title is made plain only when it holds markup (an Atom type="html" title); a plain
        // title such as "Index falls <2% as rates rise > forecast" keeps every word.
        let title = NewsText.collapsed(NewsText.looksLikeMarkup(item.title)
            ? NewsText.plain(item.title) : NewsText.decodeEntities(item.title))
        guard !title.isEmpty else { return }
        let summary = NewsText.plain(item.description ?? item.content ?? "")
        items.append(FeedItem(
            title: title,
            link: item.link ?? item.alternateLink ?? item.guidLink,
            published: item.published ?? item.updated,
            summary: summary,
            sourceName: item.sourceName
        ))
    }
}

/// Feed dates: RFC 822 in RSS ("Mon, 14 Dec 2026 09:00:00 GMT", "+0530"), ISO 8601 in Atom.
enum FeedDate {
    private static let rfc822Formats = [
        "EEE, dd MMM yyyy HH:mm:ss zzz",
        "EEE, dd MMM yyyy HH:mm:ss Z",
        "EEE, d MMM yyyy HH:mm:ss zzz",
        "EEE, d MMM yyyy HH:mm:ss Z",
        "dd MMM yyyy HH:mm:ss zzz",
        "dd MMM yyyy HH:mm:ss Z",
        "EEE, dd MMM yyyy HH:mm zzz",
        "EEE, dd MMM yyyy HH:mm Z",
    ]

    private static let rfc822: [DateFormatter] = rfc822Formats.map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = format
        return formatter
    }

    private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func parse(_ raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let date = iso.date(from: text) ?? isoFractional.date(from: text) {
            return date
        }
        for formatter in rfc822 {
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}
