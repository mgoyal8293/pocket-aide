import AVFoundation
import Foundation

/// How good a voice sounds. Apple ships a small "default" voice with the phone; "enhanced" and
/// "premium" voices are larger downloads from Settings and sound far more natural.
enum VoiceQuality: Int, Comparable, CaseIterable {
    case standard = 0
    case enhanced = 1
    case premium = 2

    static func < (lhs: VoiceQuality, rhs: VoiceQuality) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .premium: "Premium"
        case .enhanced: "Enhanced"
        case .standard: "Standard"
        }
    }
}

/// A voice's gender as the system reports it. Many voices report none.
enum VoiceGender: Equatable {
    case female
    case male
    case unspecified
}

/// One installed voice, reduced to what the choice needs, so the choice can be tested without the
/// phone's own voice list.
struct VoiceOption: Equatable, Identifiable {
    /// The system's identifier, such as "com.apple.voice.premium.en-US.Zoe".
    let id: String
    let name: String
    /// BCP-47, such as "en-IN".
    let language: String
    let quality: VoiceQuality
    let gender: VoiceGender
    /// The owner's own recorded voice (Personal Voice). Never chosen or listed.
    var isPersonal = false

    var isEnglish: Bool {
        SpeechLocale.normalized(language).hasPrefix("en")
    }

    /// The joke voices (Bubbles, Zarvox, ...) and the robotic Eloquence voices: listed in the
    /// picker, but never chosen on their own.
    var isNovelty: Bool {
        id.contains("speech.synthesis.voice") || id.contains("eloquence")
    }

    var genderLabel: String? {
        switch gender {
        case .female: "Female"
        case .male: "Male"
        case .unspecified: nil
        }
    }
}

/// One section of the voice picker.
struct VoiceGroup: Equatable, Identifiable {
    let quality: VoiceQuality
    let voices: [VoiceOption]

    var id: VoiceQuality { quality }
}

/// Which voice reads replies.
enum VoiceChoice {
    /// The voice to speak with.
    ///
    /// The owner's own pick, when it is still installed. Otherwise the best English voice, in
    /// this order: premium female, enhanced female, premium of any gender, enhanced of any
    /// gender, then the standard voice. Within each step a voice in the listening English
    /// (en-IN, en-US, ...) comes first. Nil means "the system's own voice for the language".
    static func voice(from voices: [VoiceOption], language: String, saved: String?) -> VoiceOption? {
        let usable = voices.filter { $0.isEnglish && !$0.isPersonal }
        if let saved, let picked = usable.first(where: { $0.id == saved }) {
            return picked
        }
        return automatic(from: usable, language: language)
    }

    /// The choice when the owner has not picked one.
    static func automatic(from voices: [VoiceOption], language: String) -> VoiceOption? {
        let candidates = voices.filter { $0.isEnglish && !$0.isPersonal && !$0.isNovelty }
        return candidates.min { rank($0, language) < rank($1, language) }
    }

    /// Lower is better: the step, then the listening English first, then female first, then
    /// the name so the choice does not change from one launch to the next.
    private static func rank(_ voice: VoiceOption, _ language: String) -> (Int, Int, Int, String) {
        (step(voice), matches(voice, language) ? 0 : 1, voice.gender == .female ? 0 : 1, voice.name)
    }

    /// 0 premium female, 1 enhanced female, 2 premium, 3 enhanced, 4 standard.
    static func step(_ voice: VoiceOption) -> Int {
        let female = voice.gender == .female
        switch voice.quality {
        case .premium: return female ? 0 : 2
        case .enhanced: return female ? 1 : 3
        case .standard: return 4
        }
    }

    private static func matches(_ voice: VoiceOption, _ language: String) -> Bool {
        SpeechLocale.normalized(voice.language) == SpeechLocale.normalized(language)
    }

    /// The picker's sections: English voices, best quality first, by name within each.
    static func groups(_ voices: [VoiceOption]) -> [VoiceGroup] {
        let english = voices.filter { $0.isEnglish && !$0.isPersonal }
        return VoiceQuality.allCases.reversed().compactMap { quality in
            let these = english
                .filter { $0.quality == quality }
                .sorted { ($0.name, $0.language) < ($1.name, $1.language) }
            return these.isEmpty ? nil : VoiceGroup(quality: quality, voices: these)
        }
    }

    /// True when no enhanced or premium English voice is installed, so the one-line download hint
    /// is shown.
    static func needsBetterVoice(_ voices: [VoiceOption]) -> Bool {
        !voices.contains { $0.isEnglish && !$0.isPersonal && $0.quality > .standard }
    }

    /// The one line shown when only standard voices are installed.
    static let downloadHint =
        "For a more natural voice, download a Premium English voice: Settings > Accessibility > Read & Speak (Spoken Content on some iOS versions) > Voices > English, pick a voice such as Zoe or Ava, and tap the download button."

    /// What "Play sample" says.
    static let sample = "Hi, I'm Friday. This is how I'll sound when I read your replies."
}

/// The utterance settings. Rate and pitch stay at the system's own defaults: a slowed rate or a
/// changed pitch is what makes a voice sound laboured.
enum UtteranceStyle {
    static func utterance(_ text: String, voice: AVSpeechSynthesisVoice?) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.pitchMultiplier = 1.0
        return utterance
    }
}

extension VoiceOption {
    init(_ voice: AVSpeechSynthesisVoice) {
        let quality: VoiceQuality
        switch voice.quality {
        case .premium: quality = .premium
        case .enhanced: quality = .enhanced
        default: quality = .standard
        }
        let gender: VoiceGender
        switch voice.gender {
        case .female: gender = .female
        case .male: gender = .male
        default: gender = .unspecified
        }
        self.init(id: voice.identifier, name: voice.name, language: voice.language, quality: quality,
                  gender: gender, isPersonal: voice.voiceTraits.contains(.isPersonalVoice))
    }

    /// The voices installed on this phone.
    static func installed() -> [VoiceOption] {
        AVSpeechSynthesisVoice.speechVoices().map(VoiceOption.init)
    }
}
