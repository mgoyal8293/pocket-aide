import SwiftUI

@main
struct AideApp: App {
    @State private var chat = ChatViewModel()

    var body: some Scene {
        WindowGroup {
            ChatView(model: chat)
        }
    }
}
