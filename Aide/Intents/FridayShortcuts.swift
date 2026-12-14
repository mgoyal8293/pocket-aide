import AppIntents

/// Puts "Ask Friday" in the Shortcuts app and in Settings > Action Button > Shortcut.
///
/// iOS lists an app's action there only through an App Shortcut, and an App Shortcut must have
/// at least one phrase containing the app's name. The one phrase is the bare app name and
/// nothing else; Friday is meant to be asked from the Action Button, not by a Siri phrase.
struct FridayShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskFridayIntent(),
            phrases: ["\(.applicationName)"],
            shortTitle: "Ask Friday",
            systemImageName: "waveform"
        )
    }
}
