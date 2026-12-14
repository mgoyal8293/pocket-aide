import Foundation
import Observation

/// The owner's switches, remembered between launches: the colour theme (System by default),
/// whether replies are spoken aloud (on by default), and the voice that speaks them (chosen
/// automatically by default).
@MainActor
@Observable
final class Preferences {
    enum Keys {
        static let theme = "themeChoice"
        static let speaksReplies = "speaksReplies"
        static let replyVoice = "replyVoice"
    }

    private(set) var theme: ThemeChoice
    private(set) var speaksReplies: Bool
    /// The identifier of the voice the owner picked, or nil for the automatic choice.
    private(set) var replyVoice: String?

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        theme = defaults.string(forKey: Keys.theme).flatMap(ThemeChoice.init(rawValue:)) ?? .default
        speaksReplies = defaults.object(forKey: Keys.speaksReplies) as? Bool ?? true
        replyVoice = defaults.string(forKey: Keys.replyVoice)
    }

    func setTheme(_ choice: ThemeChoice) {
        theme = choice
        defaults.set(choice.rawValue, forKey: Keys.theme)
    }

    func setSpeaksReplies(_ on: Bool) {
        speaksReplies = on
        defaults.set(on, forKey: Keys.speaksReplies)
    }

    /// Nil goes back to the automatic choice.
    func setReplyVoice(_ identifier: String?) {
        replyVoice = identifier
        if let identifier {
            defaults.set(identifier, forKey: Keys.replyVoice)
        } else {
            defaults.removeObject(forKey: Keys.replyVoice)
        }
    }
}
