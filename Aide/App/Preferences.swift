import Foundation
import Observation

/// The owner's two switches, remembered between launches: the colour theme (System by default)
/// and whether replies are spoken aloud (on by default).
@MainActor
@Observable
final class Preferences {
    enum Keys {
        static let theme = "themeChoice"
        static let speaksReplies = "speaksReplies"
    }

    private(set) var theme: ThemeChoice
    private(set) var speaksReplies: Bool

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        theme = defaults.string(forKey: Keys.theme).flatMap(ThemeChoice.init(rawValue:)) ?? .default
        speaksReplies = defaults.object(forKey: Keys.speaksReplies) as? Bool ?? true
    }

    func setTheme(_ choice: ThemeChoice) {
        theme = choice
        defaults.set(choice.rawValue, forKey: Keys.theme)
    }

    func setSpeaksReplies(_ on: Bool) {
        speaksReplies = on
        defaults.set(on, forKey: Keys.speaksReplies)
    }
}
