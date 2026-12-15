import SwiftUI
import UIKit

@main
struct AideApp: App {
    @State private var chat = SharedChat.model
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // The morning mail notice's background refresh must be registered while the app launches.
        MailNotice.register(prepare: {
            await SharedChat.prepareMail()
        }, bills: {
            await SharedChat.checkBills()
        })
    }

    var body: some Scene {
        WindowGroup {
            ChatView(model: chat)
                .onAppear { applyTheme() }
                .onChange(of: chat.preferences.theme) { applyTheme() }
                .onChange(of: scenePhase) { applyTheme() }
        }
    }

    /// Light, Dark or System is set on the app's windows, so every colour, the keyboard and the
    /// system controls follow it; System hands the choice back to the phone.
    private func applyTheme() {
        let style = chat.preferences.theme.interfaceStyle
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}
