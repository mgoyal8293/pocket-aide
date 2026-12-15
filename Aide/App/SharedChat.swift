import Foundation

/// The one conversation in the app. The chat screen and the Action Button's "Ask Friday" both use
/// it, so a request made from the button is answered by the same session and tools as the chat,
/// and is in the chat when Friday is opened.
@MainActor
enum SharedChat {
    static let model = ChatViewModel(inbox: FileChatInbox())

    /// The morning notice's background refresh: new mail read into digests, and the count that
    /// needs him.
    static func prepareMail() async -> Int? {
        await model.prepareMail()
    }

    /// The morning check of bill mail, and the notice's bills line.
    static func checkBills() async -> String? {
        await model.checkBills()
    }
}
