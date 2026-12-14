import Foundation

/// One line asked or answered from the Action Button, kept on the phone until Friday is next
/// opened, so the exchange is in the chat even if iOS ended the app in between.
struct InboxLine: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable {
        case owner
        case aide
        case notice
    }

    let role: Role
    let text: String
    /// News stories shown under a reply, so they are in the chat too.
    var news: [NewsCard]?

    init(role: Role, text: String, news: [NewsCard]? = nil) {
        self.role = role
        self.text = text
        self.news = news
    }

    init(_ message: ChatMessage) {
        switch message.role {
        case .owner: role = .owner
        case .aide: role = .aide
        case .notice: role = .notice
        }
        text = message.text
        news = message.news.isEmpty ? nil : message.news
    }

    var message: ChatMessage {
        switch role {
        case .owner: ChatMessage(role: .owner, text: text)
        case .aide: ChatMessage(role: .aide, text: text, news: news ?? [])
        case .notice: ChatMessage(role: .notice, text: text)
        }
    }
}

/// Where the Action Button's exchanges wait for the chat. A protocol so tests keep it in memory.
@MainActor
protocol ChatInbox: AnyObject {
    func lines() -> [InboxLine]
    func append(_ lines: [InboxLine])
    func clear()
}

@MainActor
final class MemoryChatInbox: ChatInbox {
    private var stored: [InboxLine] = []

    init(_ lines: [InboxLine] = []) {
        stored = lines
    }

    func lines() -> [InboxLine] { stored }
    func append(_ lines: [InboxLine]) { stored += lines }
    func clear() { stored = [] }
}

/// A small JSON file in Application Support, beside the notes and medicines.
@MainActor
final class FileChatInbox: ChatInbox {
    private let url: URL

    init(url: URL? = nil) {
        if let url {
            self.url = url
        } else {
            let folder = (try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
                ?? FileManager.default.temporaryDirectory
            self.url = folder.appendingPathComponent("action-button-inbox.json")
        }
    }

    func lines() -> [InboxLine] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([InboxLine].self, from: data)) ?? []
    }

    func append(_ new: [InboxLine]) {
        guard !new.isEmpty, let data = try? JSONEncoder().encode(lines() + new) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}
