import Foundation

/// Where a tool leaves a reply that must reach the owner exactly as the tool built it.
///
/// A reminder listing is built in code from what Reminders returned. The model is told about it,
/// but the chat shows the text posted here instead of anything the model writes, so a listing can
/// never be invented, shortened or reworded.
final class ToolReplyBoard: @unchecked Sendable {
    private let lock = NSLock()
    private var posts: [String] = []

    init() {}

    func post(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        if !posts.contains(text) {
            posts.append(text)
        }
    }

    /// Everything posted since the last call, emptying the board.
    func take() -> [String] {
        lock.lock(); defer { lock.unlock() }
        let taken = posts
        posts = []
        return taken
    }

    func clear() {
        _ = take()
    }
}
