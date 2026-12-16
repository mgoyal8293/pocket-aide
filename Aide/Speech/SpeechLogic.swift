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

/// What the Action Button's listening sends when it stops. The mic in the message box sends
/// nothing: it only types (`Dictation`).
enum SpeechSend {
    /// The text to send as the owner's message, or nil to send nothing.
    static func message(from transcript: String) -> String? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// Words spoken into the message box. They go in at the cursor, after whatever is already in the
/// box, which is never erased; they stay there to be read and corrected, and nothing is sent until
/// he taps send (owner: "on mic press it should type only, no auto send ... I will send myself").
///
/// The recognizer reports the words so far again and again. After a pause it may start over and
/// report only the new words; the words from before the pause are kept, not replaced. A report
/// that only repeats or extends the words already in the box - a partial result growing, a final
/// result, the same final again when listening stops - never types them a second time.
struct Dictation: Equatable, Sendable {
    /// The box's text before the cursor, and after it, when the mic was tapped (or when he last
    /// typed into the box while it listened).
    private(set) var before: String
    private(set) var after: String
    /// Words heard before the recognizer started over.
    private(set) var kept = ""
    /// The words heard since it last started over.
    private(set) var latest = ""
    /// Words already in the box because he typed into it while listening - the recognizer's
    /// current line, and everything heard since listening began - so its next reports of them add
    /// only what follows.
    private(set) var alreadyInBox: [String] = []
    /// When the latest words arrived, in seconds on any steady clock.
    private(set) var latestAt: TimeInterval?

    /// A gap this long between two reports, with no words heard in it, is a pause: the
    /// recognizer may have started over. Reports arrive several times a second while he speaks,
    /// and the recognizer starts over after about one to two seconds of silence.
    static let pauseGap: TimeInterval = 0.8

    /// - Parameters:
    ///   - draft: what is in the box now.
    ///   - cursor: where the cursor is, in UTF-16 units as `UITextView` counts them; nil, or past
    ///     the end, puts the words at the end.
    init(draft: String, cursor: Int?) {
        let utf16 = draft.utf16
        let offset = min(max(cursor ?? utf16.count, 0), utf16.count)
        var index = utf16.index(utf16.startIndex, offsetBy: offset)
        // A cursor inside a character that is more than one unit moves to the character's end.
        while index < draft.endIndex, index.samePosition(in: draft) == nil {
            index = utf16.index(after: index)
        }
        before = String(draft[..<index])
        after = String(draft[index...])
    }

    /// Everything heard so far.
    var heard: String {
        Self.joined(kept, latest)
    }

    /// The recognizer's latest words, and when they arrived (seconds on a steady clock; nil when
    /// not known). The recognizer's own word times are not used: in partial results they are not
    /// accurate until the result is final.
    mutating func hear(_ words: String, at time: TimeInterval? = nil) {
        var next = words.trimmingCharacters(in: .whitespacesAndNewlines)
        // A blank result - the final one after a pause can be empty - takes nothing away.
        guard !next.isEmpty else { return }
        var gap: TimeInterval?
        if let time, let latestAt { gap = time - latestAt }
        // He typed while it listened: what of this line is already in the box is not typed again.
        if !alreadyInBox.isEmpty {
            // The longest first: everything heard, then the current line.
            let rest = alreadyInBox.sorted { $0.count > $1.count }.lazy.compactMap { Self.dropping($0, from: next) }.first
            if let rest {
                latestAt = time
                guard !rest.isEmpty else { return }
                next = rest
            } else {
                alreadyInBox = []
            }
        }
        // Every word since listening began, said again in one report (a final result holding the
        // words from before the pause and after it): it replaces them all, never added to them.
        if !kept.isEmpty, let rest = Self.dropping(kept, from: next), !rest.isEmpty {
            kept = ""
            latest = next
            latestAt = time
            return
        }
        if Self.startedOver(previous: latest, next: next, gap: gap) {
            kept = Self.joined(kept, latest)
        }
        latest = next
        latestAt = time
    }

    /// He typed or corrected the box while it listened: his box is kept exactly as it is, with
    /// the cursor where he left it, and only words said after this go in.
    mutating func boxEdited(_ box: String, cursor: Int?) {
        var fresh = Dictation(draft: box, cursor: cursor)
        let line = latest
        let everything = heard
        fresh.alreadyInBox = latest.isEmpty ? alreadyInBox : [line, everything].filter { !$0.isEmpty }
        fresh.latestAt = latestAt
        self = fresh
    }

    /// The box's text now: what was before the cursor, the words heard, then what was after it.
    var text: String {
        let words = heard
        guard !words.isEmpty else { return before + after }
        var result = throughWords
        if let first = after.first, !first.isWhitespace, !first.isPunctuation { result += " " }
        return result + after
    }

    /// The box's text up to the end of the words heard.
    private var throughWords: String {
        let words = heard
        guard !words.isEmpty else { return before }
        var result = before
        if let last = before.last, !last.isWhitespace { result += " " }
        return result + words
    }

    /// What stopping leaves: the box's text, and what is sent - nothing from the mic in the box;
    /// only the Action Button's listening (`sendsWhenDone`) sends by itself.
    func stopped(sendsWhenDone: Bool) -> (box: String, send: String?) {
        (text, sendsWhenDone ? SpeechSend.message(from: text) : nil)
    }

    /// Where the cursor goes: just after the words heard, in UTF-16 units.
    var cursorAfterWords: Int {
        throughWords.utf16.count
    }

    /// Whether the recognizer started over after a pause, rather than revising or extending the
    /// same words.
    ///
    /// - The same words, or the same words and more ("it typed the same line" then "it typed the
    ///   same line twice"): the line growing - never a start over, whatever the gap.
    /// - After a pause (`gap` of `pauseGap` or more): a start over, unless the new words are as
    ///   many and mostly the old ones revised ("I need", a pause, "Hi need milk").
    /// - Otherwise: the new words are fewer, and less than half of the last words are still at
    ///   their start ("remind me to buy milk", then "remind" - the same first word, started over).
    static func startedOver(previous: String, next: String, gap: TimeInterval? = nil) -> Bool {
        guard !previous.isEmpty else { return false }
        let old = words(previous)
        let new = words(next)
        guard !old.isEmpty, !new.isEmpty else { return false }
        if new.count >= old.count, Array(new.prefix(old.count)) == old {
            return false
        }
        if let gap, gap >= pauseGap {
            return !(new.count >= old.count && inOrder(old, new) * 2 >= old.count)
        }
        guard new.count < old.count else { return false }
        let shared = zip(old, new).prefix { $0 == $1 }.count
        return shared * 2 < old.count
    }

    /// How many of `old`'s words appear in `new` in the same order.
    private static func inOrder(_ old: [String], _ new: [String]) -> Int {
        var table = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in stride(from: old.count - 1, through: 0, by: -1) {
            for j in stride(from: new.count - 1, through: 0, by: -1) {
                table[i][j] = old[i] == new[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        return table[0][0]
    }

    /// `text` without the words of `prefix` at its start (punctuation and case aside), as the
    /// recognizer wrote the rest; nil when `text` does not start with them.
    static func dropping(_ prefix: String, from text: String) -> String? {
        let wanted = words(prefix)
        guard !wanted.isEmpty else { return text }
        var pieces = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var matched = 0
        while matched < wanted.count, let first = pieces.first {
            pieces.removeFirst()
            let word = String(first.lowercased().filter { !$0.isPunctuation })
            if word.isEmpty { continue }
            guard word == wanted[matched] else { return nil }
            matched += 1
        }
        guard matched == wanted.count else { return nil }
        return pieces.joined(separator: " ")
    }

    /// "On mic press, it" -> ["on", "mic", "press", "it"].
    private static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).map { word in
            String(word.filter { !$0.isPunctuation })
        }.filter { !$0.isEmpty }
    }

    private static func joined(_ first: String, _ second: String) -> String {
        if first.isEmpty { return second }
        if second.isEmpty { return first }
        return first + " " + second
    }
}

/// How long listening waits.
enum ListeningTiming {
    /// Silence after the last words heard that ends listening. The words stay in the box.
    static let silenceAfterSpeech: Duration = .seconds(2)
    /// How long it waits for the first word before giving up.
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
