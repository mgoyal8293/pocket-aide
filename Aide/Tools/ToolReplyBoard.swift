import Foundation

/// Where a tool leaves a reply that must reach the owner exactly as the tool built it.
///
/// A reminder listing is built in code from what Reminders returned. The model is told about it,
/// but the chat shows the text posted here instead of anything the model writes, so a listing can
/// never be invented, shortened or reworded.
final class ToolReplyBoard: @unchecked Sendable {
    private let lock = NSLock()
    private var posts: [String] = []
    private var asides: [String] = []

    init() {}

    func post(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        if !posts.contains(text) {
            posts.append(text)
        }
    }

    /// A tool outcome the model normally reports in its own words (a reminder created). It is
    /// shown only when a built reply replaces the model's words in the same turn, so the outcome
    /// is never lost.
    func postAside(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        if !asides.contains(text) {
            asides.append(text)
        }
    }

    /// Everything posted since the last call, emptying the board.
    func take() -> [String] {
        lock.lock(); defer { lock.unlock() }
        let taken = posts
        posts = []
        return taken
    }

    /// The asides posted since the last call, emptying them.
    func takeAsides() -> [String] {
        lock.lock(); defer { lock.unlock() }
        let taken = asides
        asides = []
        return taken
    }

    func clear() {
        _ = take()
        _ = takeAsides()
    }
}

/// What a tool tells the model about a reply the owner is shown as built.
enum ToolReplyText {
    static func shown(_ text: String) -> String {
        "The owner is shown this text exactly as written below. Do not repeat, change or add to it; reply only with: OK.\n\n" + text
    }

    static func confirmation(_ text: String, change: String) -> String {
        "The owner is shown this with Yes and Cancel buttons. Nothing has been \(change); it happens only if they tap Yes. Do not say it was \(change). Reply only with: Please confirm.\n\n" + text
    }
}
