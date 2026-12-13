import AVFoundation
import Foundation

/// Reads a reply aloud. A protocol so the chat can be given a silent one.
@MainActor
protocol ReplySpeaking: AnyObject {
    func speak(_ text: String, language: String)
    func stop()
}

/// Speaks with the system's on-device voice, in the English used for listening.
///
/// The audio session is `.ambient`, so the Ring/Silent switch silences it, as it does other
/// system sounds, and it plays alongside music instead of stopping it.
@MainActor
final class ReplySpeaker: ReplySpeaking {
    private let synthesizer = AVSpeechSynthesizer()

    func speak(_ text: String, language: String) {
        stop()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, mode: .default)
        try? session.setActive(true)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: language)
            ?? AVSpeechSynthesisVoice(language: SpeechLocale.fallback)
        synthesizer.speak(utterance)
    }

    func stop() {
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }
}
