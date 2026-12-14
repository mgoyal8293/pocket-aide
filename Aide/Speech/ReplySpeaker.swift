import AVFoundation
import Foundation

/// Reads a reply aloud. A protocol so the chat can be given a silent one.
@MainActor
protocol ReplySpeaking: AnyObject {
    func speak(_ text: String, language: String)
    func stop()
}

/// Speaks with the best English voice installed on the phone - the owner's own pick from the
/// voice picker, or else a premium or enhanced female voice where there is one (`VoiceChoice`) -
/// at the system's natural rate and pitch.
///
/// The audio session is `.ambient`, so the Ring/Silent switch silences it, as it does other
/// system sounds, and it plays alongside music instead of stopping it.
@MainActor
final class ReplySpeaker: ReplySpeaking {
    private let synthesizer = AVSpeechSynthesizer()
    /// The voice the owner picked, read from `Preferences` at each reply.
    private let savedVoice: @MainActor () -> String?

    init(savedVoice: @escaping @MainActor () -> String? = { nil }) {
        self.savedVoice = savedVoice
    }

    func speak(_ text: String, language: String) {
        let chosen = VoiceChoice.voice(from: VoiceOption.installed(), language: language, saved: savedVoice())
        let voice = chosen.flatMap { AVSpeechSynthesisVoice(identifier: $0.id) }
            ?? AVSpeechSynthesisVoice(language: language)
            ?? AVSpeechSynthesisVoice(language: SpeechLocale.fallback)
        say(text, voice: voice)
    }

    /// The voice picker's "Play sample": one voice by its identifier, or the system's own voice
    /// for the language when there is none.
    func playSample(_ voiceID: String?, language: String) {
        let voice = voiceID.flatMap { AVSpeechSynthesisVoice(identifier: $0) }
            ?? AVSpeechSynthesisVoice(language: language)
            ?? AVSpeechSynthesisVoice(language: SpeechLocale.fallback)
        say(VoiceChoice.sample, voice: voice)
    }

    func stop() {
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    private func say(_ text: String, voice: AVSpeechSynthesisVoice?) {
        stop()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, mode: .default)
        try? session.setActive(true)
        synthesizer.speak(UtteranceStyle.utterance(text, voice: voice))
    }
}
