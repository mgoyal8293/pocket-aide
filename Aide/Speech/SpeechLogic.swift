import Foundation

/// Which English the phone listens and speaks in: the phone's own English locale where it has
/// one (en-IN, en-CA, ...), otherwise en-US.
enum SpeechLocale {
    static let fallback = "en-US"

    /// - Parameters:
    ///   - current: the phone's region and language setting.
    ///   - preferredLanguages: the phone's language list, most preferred first.
    ///   - supported: the locales the recognizer supports, as identifiers ("en-IN" or "en_IN").
    /// - Returns: a BCP-47 identifier such as "en-IN".
    static func choose(current: Locale, preferredLanguages: [String], supported: Set<String>) -> String {
        let available = Set(supported.map(normalized))
        var candidates: [String] = []
        if current.language.languageCode?.identifier == "en", let region = current.region?.identifier {
            candidates.append("en-\(region)")
        }
        for language in preferredLanguages {
            let locale = Locale(identifier: language)
            guard locale.language.languageCode?.identifier == "en" else { continue }
            if let region = locale.language.region?.identifier {
                candidates.append("en-\(region)")
            }
        }
        for candidate in candidates where available.contains(normalized(candidate)) {
            return candidate
        }
        return fallback
    }

    /// "en_in" and "en-IN" compare equal.
    static func normalized(_ identifier: String) -> String {
        identifier.replacingOccurrences(of: "_", with: "-").lowercased()
    }
}

/// What happens when listening stops, by a tap or by silence.
enum SpeechSend {
    /// The text to send as the owner's message, or nil to send nothing.
    static func message(from transcript: String) -> String? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// The words shown in the box while listening: anything typed before the mic was tapped,
    /// then what has been heard so far.
    static func combined(typed: String, heard: String) -> String {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty { return heard }
        if heard.isEmpty { return typed }
        return typed + " " + heard
    }
}

/// How long listening waits.
enum ListeningTiming {
    /// Silence after the last words heard that ends listening and sends.
    static let silenceAfterSpeech: Duration = .seconds(2)
    /// How long it waits for the first word before giving up and sending nothing.
    static let waitForFirstWord: Duration = .seconds(6)
}

/// A permission the mic needs, as far as the app can tell.
enum SpeechPermission: Equatable {
    case granted
    case denied
    case restricted
}

/// The one line shown under the message box when listening cannot start. Typing keeps working.
enum SpeechProblemText {
    static func microphone(_ permission: SpeechPermission) -> String? {
        switch permission {
        case .granted:
            return nil
        case .denied:
            return "Friday can't use the microphone. Turn it on in Settings > Privacy & Security > Microphone > Friday, or type instead."
        case .restricted:
            return "The microphone is restricted on this iPhone, for example by Screen Time, so please type instead."
        }
    }

    static func speechRecognition(_ permission: SpeechPermission) -> String? {
        switch permission {
        case .granted:
            return nil
        case .denied:
            return "Friday can't use speech recognition. Turn it on in Settings > Privacy & Security > Speech Recognition > Friday, or type instead."
        case .restricted:
            return "Speech recognition is restricted on this iPhone, for example by Screen Time, so please type instead."
        }
    }

    /// The phone cannot turn this English into text without sending the audio to a server, so
    /// Friday does not listen at all.
    static func noOnDevice(_ locale: String) -> String {
        "This iPhone can't turn \(locale) speech into text on the phone itself, so Friday won't listen. Add it in Settings > General > Keyboard > Dictation Languages, or type instead."
    }

    static let unavailable = "Speech recognition isn't available right now. Please try again in a moment, or type instead."

    static func failed(_ reason: String) -> String {
        "Friday couldn't listen (\(reason)). Please type instead, or try again."
    }
}
