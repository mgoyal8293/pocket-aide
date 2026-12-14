import Foundation

/// Which photos the owner means, read from his words: a kind, how many of the newest, the days
/// they were taken, the album they are in, or "those" - the photos just talked about.
struct PhotoRequest: Equatable, Sendable {
    var kind: PhotoKind?
    var count: Int?
    var span: NoteSpan?
    /// The date words as he said them ("yesterday", "in november").
    var when: String?
    /// Date words naming a day still to come, which no photo was taken on.
    var futureWhen: String?
    /// The album he named as where they are now.
    var album: String?
    /// "those", "them": the photos last shown or sorted.
    var those = false

    /// Whether anything narrows the photos down. "Move the photos to Goa" alone does not.
    var isNarrowed: Bool {
        those || kind != nil || count != nil || span != nil || album != nil || futureWhen != nil
    }
}

/// A photo request read in code.
enum PhotoCommand: Equatable, Sendable {
    case listAlbums
    case createAlbum(String)
    case show(PhotoRequest)
    case add(PhotoRequest, to: String)
    case move(PhotoRequest, to: String)
    /// Asked to delete photos: never done.
    case delete
}

/// Reads photo requests from the owner's words. Only a message that names photos (photos,
/// pictures, screenshots, videos, selfies, albums) - or says "those" straight after photos were
/// talked about - is taken, so "move it to 5pm" stays a reminder.
enum PhotoWords {
    private static let noun = "(?:photo|picture|pic|image|screen ?shot|video|clip|selfie)s?"
    private static let numberWords: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30, "fifty": 50,
        "a hundred": 100, "hundred": 100, "a couple of": 2, "a few": 3,
    ]
    private static let months = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
        "november", "december", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
    ]
    /// Words that mean another of Friday's areas; a message naming one is left to it.
    private static let otherAreas = "\\b(?:notes?|reminders?|contacts?|medicines?|meds|tablets?|pills?|news|headlines?)\\b"
    private static let pronouns =
        "(?:all (?:of )?)?(?:those|these|them|it|they|this|that|both|both of them|the same(?: ones)?|this one|that one|those ones|these ones)"

    // MARK: Reading a command

    /// The command in `text`, or nil when it is not a photo request. `albums` are the owner's album
    /// titles, so "the photos in Goa" is read as an album; `hasSelection` says whether photos were
    /// just talked about, so "add those to Family too" can refer to them.
    static func command(_ raw: String, today: NoteDay, firstWeekday: Int = 1, albums: [String] = [],
                        hasSelection: Bool = false) -> PhotoCommand? {
        let text = clean(raw)
        let lower = text.lowercased()
        guard !lower.isEmpty, !has(otherAreas, lower) else { return nil }

        if isAlbumList(lower) {
            return .listAlbums
        }
        if let title = newAlbumTitle(text) {
            return .createAlbum(title)
        }
        if has("^(?:delete|trash|erase|remove|bin|get rid of|throw away|throw out|wipe)\\b", lower) {
            let rest = lower.replacingOccurrences(of: "^\\S+(?: rid of| away| out)?\\s*", with: "", options: .regularExpression)
            if has("\\b\(noun)\\b", rest) || (hasSelection && has("^\(pronouns)\\b", rest)) {
                return .delete
            }
            return nil
        }
        if let groups = captures("^(put|add|move|copy|save|file|place|drop|sort)\\s+(.+)\\s+(?:to|into|onto|in)\\s+(.+)$", text),
           let verb = groups[1]?.lowercased(), let middle = groups[2], let rawTarget = groups[3],
           let target = albumTitle(rawTarget),
           let request = selection(middle, today: today, firstWeekday: firstWeekday, albums: albums, hasSelection: hasSelection) {
            return verb == "move" ? .move(request, to: target) : .add(request, to: target)
        }
        if let groups = captures("^(?:show|find|get|see|view|display|pull up|open|list)(?: me)?(?: all)?\\s+(.+)$", text),
           let middle = groups[1],
           let request = selection(middle, today: today, firstWeekday: firstWeekday, albums: albums, hasSelection: hasSelection),
           !request.those || has("\\b\(noun)\\b", middle.lowercased()) {
            return .show(request)
        }
        return nil
    }

    /// Whether the message could be about photos at all, before albums are read for it.
    static func mightBePhotos(_ raw: String, hasSelection: Bool) -> Bool {
        let lower = clean(raw).lowercased()
        return has("\\b\(noun)\\b", lower) || has("\\balbums?\\b", lower) || (hasSelection && has("\\b\(pronouns)\\b", lower))
    }

    /// "cancel", "never mind": the question asked is dropped.
    static func isCancel(_ raw: String) -> Bool {
        let lower = clean(raw).lowercased()
        return ["cancel", "never mind", "nevermind", "no", "stop", "forget it", "don't", "dont", "no thanks"].contains(lower)
    }

    /// The album named in answer to "Which album should I save these to?": "Goa", "to Goa", "the
    /// Goa album", "a new album called Trip", "save them to Goa". Nil when it is plainly something else.
    static func albumAnswer(_ raw: String) -> String? {
        let text = clean(raw)
        let lower = text.lowercased()
        let notNames: Set<String> = ["yes", "ok", "okay", "sure", "yeah", "yep", "go ahead", "do it", "thanks", "thank you"]
        guard !lower.isEmpty, !has(otherAreas, lower), !notNames.contains(lower) else { return nil }
        if let groups = captures("^(?:put|add|save|file|place|drop|move|copy|keep|store)\\s+\(pronouns)(?:\\s+\(noun))?\\s+(?:to|into|onto|in)\\s+(.+)$", text),
           let target = groups[1] {
            return albumTitle(target)
        }
        // A request that names no album ("save this", "save this with the info") is not one:
        // taking the whole sentence for an album name is what made "save this with the info"
        // ask to make an album called that.
        if has("^(?:put|add|save|file|place|drop|move|copy|keep|store)\\b", lower) && !has("\\s(?:to|into|onto|in)\\s", lower) {
            return nil
        }
        // Asking for what is in the picture names an album only as "save it to Receipts with the
        // info", taken above; "save the information in this image" names none.
        if asksToRead(text) && !looksLikeAName(text) {
            return nil
        }
        let stripped = text.replacingOccurrences(of: "^(?:(?:save|put|add|move|keep|file)(?: (?:it|them|these|this|those|both|all))? )?(?:to|into|in) ",
                                                 with: "", options: [.regularExpression, .caseInsensitive])
        guard stripped.split(separator: " ").count <= 6, !has("\\?$", raw.trimmingCharacters(in: .whitespaces)) else { return nil }
        return albumTitle(stripped)
    }

    /// Asks for what is in a picture - its text, details or information ("save this with the info",
    /// "read the text in it", "what does it say") - which Friday cannot read yet.
    static func asksToRead(_ raw: String) -> Bool {
        let lower = clean(raw).lowercased()
        return has("\\b(?:info|information|details?|text|writing|contents?)\\b", lower)
            || has("^(?:read|scan|extract|transcribe|copy out)\\b", lower)
            || has("\\bwhat (?:does|do) (?:it|this|that|they|these) say\\b|\\bwhat(?:'s| is) (?:in|on) (?:it|this|that)\\b", lower)
    }

    /// "Bank details", "Car info": a short answer with no verb and no "it" or "this" - an album
    /// name, even with a word `asksToRead` looks for.
    static func looksLikeAName(_ raw: String) -> Bool {
        let lower = clean(raw).lowercased()
        let words = lower.split(separator: " ")
        guard !words.isEmpty, words.count <= 4, !has("\\b\(pronouns)\\b", lower) else { return false }
        return !has("^(?:the|its|all|any|what|whats|what's|read|scan|extract|transcribe|copy|save|put|add|keep|store|file|place|drop|move|get|show|tell|give|can|could|please|with|and)\\b", lower)
    }

    /// "save it", "save this picture", "yes": a save with no album named.
    static func isSaveWithoutAlbum(_ raw: String) -> Bool {
        let lower = clean(raw).lowercased()
        let agreed = ["yes", "ok", "okay", "sure", "yeah", "yep", "go ahead", "do it", "please do"]
        if agreed.contains(lower) { return true }
        return has("^(?:(?:yes|ok|okay|sure)[,]? )?(?:save|keep|store|add|put|file)(?: \(pronouns))?(?: \(noun))?(?: (?:please|for me|now))?$", lower)
    }

    // MARK: Parts

    private static func isAlbumList(_ lower: String) -> Bool {
        let patterns = [
            "^(?:show|list|see|view|open|what are|which are)(?: me)?(?: all)?(?: of)?(?: my| the)? (?:photo )?albums$",
            "^(?:what|which)(?: photo)? albums (?:do i have|have i got|are there)$",
            "^(?:my |all my )?(?:photo )?albums$",
        ]
        return patterns.contains { has($0, lower) }
    }

    private static func newAlbumTitle(_ text: String) -> String? {
        let patterns = [
            "^(?:create|make|start|add|set up)(?: me)? (?:a |an )?(?:new )?(?:photo )?album(?: called| named)?:? (.+)$",
            "^new (?:photo )?album(?: called| named)?:? (.+)$",
        ]
        for pattern in patterns {
            if let groups = captures(pattern, text), let raw = groups[1] {
                let title = unquoted(raw)
                return title.isEmpty ? nil : title
            }
        }
        return nil
    }

    /// The album he named as where the photos go, without "the", "album", "called", "too".
    /// Nil for a day or a time ("move it to tomorrow", "to 5pm") or another of Friday's areas.
    static func albumTitle(_ raw: String) -> String? {
        var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // "Receipts with the info": the album is Receipts; the rest is a request Friday answers apart.
        title = title.replacingOccurrences(
            of: "\\s+(?:with|and|plus|including|along with)\\s+(?:the |its |all the |all its |all of the )?(?:info|information|details?|text|words|writing|numbers?|contents?)\\b.*$",
            with: "", options: [.regularExpression, .caseInsensitive])
        title = title.replacingOccurrences(of: "\\s+(?:too|as well|also|please|now)$", with: "",
                                           options: [.regularExpression, .caseInsensitive])
        title = title.replacingOccurrences(of: "^(?:the |an |a |my )?(?:new )?(?:photo )?album(?:,)?(?: called| named)?\\s+",
                                           with: "", options: [.regularExpression, .caseInsensitive])
        title = title.replacingOccurrences(of: "^(?:the |my )", with: "", options: [.regularExpression, .caseInsensitive])
        title = title.replacingOccurrences(of: "\\s+album$", with: "", options: [.regularExpression, .caseInsensitive])
        title = unquoted(title)
        let lower = title.lowercased()
        guard !title.isEmpty, title.count <= 60, lower != "album", lower != "an album", lower != "a new album" else { return nil }
        if has(otherAreas, lower) || has("\\b(?:calendar|files|the library|my library|library|camera roll|recents)\\b", lower) {
            return nil
        }
        if has("\\b\\d{1,2}(?::\\d{2})? ?(?:am|pm)\\b|\\b\\d{1,2}:\\d{2}\\b|\\b(?:noon|midnight|tonight|morning|evening|afternoon)\\b", lower) {
            return nil
        }
        if case .none = NoteDateReader.read(lower, today: NoteDay(year: 2026, month: 1, day: 1)!) {
            return title
        }
        return nil
    }

    /// Which photos the words before "to ..." or after "show" mean.
    static func selection(_ raw: String, today: NoteDay, firstWeekday: Int, albums: [String],
                          hasSelection: Bool) -> PhotoRequest? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var lower = text.lowercased()
        if has("^\(pronouns)(?: \(noun))?(?: too| as well| also)?$", lower) {
            guard hasSelection || has("\\b\(noun)\\b", lower) else { return nil }
            return PhotoRequest(those: true)
        }
        guard has("\\b\(noun)\\b", lower) else { return nil }

        var request = PhotoRequest()
        if has("\\bscreen ?shots?\\b", lower) {
            request.kind = .screenshot
        } else if has("\\b(?:videos?|clips?)\\b", lower) {
            request.kind = .video
        } else if has("\\bselfies?\\b", lower) {
            request.kind = .selfie
        }

        // The album they are in: one of his album titles, or any words followed by "album".
        for title in albums.sorted(by: { $0.count > $1.count }) {
            let pattern = "\\b(?:from|in|out of|inside) (?:the |my )?(?:album )?" + NSRegularExpression.escapedPattern(for: title.lowercased()) + "(?: album)?(?=$|\\s|,)"
            if let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                request.album = title
                text = remove(range, from: text)
                lower = text.lowercased()
                break
            }
        }
        if request.album == nil {
            let explicit = [
                "\\b(?:from|in|out of|inside) (?:the |my )?album (?:called |named )?([^,]+?)(?=$|,| taken| from| on| in)",
                "\\b(?:from|in|out of|inside) (?:the |my )?([^,]+?) album\\b",
            ]
            for pattern in explicit {
                if let found = captures(pattern, text), let name = found[1], let range = text.range(of: found[0] ?? "", options: .caseInsensitive) {
                    request.album = unquoted(name)
                    text = remove(range, from: text)
                    lower = text.lowercased()
                    break
                }
            }
        }

        request.count = count(in: lower)

        // "from November" reads as "in November".
        let monthAlternatives = months.joined(separator: "|")
        let dated = lower.replacingOccurrences(of: "\\bfrom (\(monthAlternatives))\\b", with: "in $1", options: .regularExpression)
        switch NoteDateReader.read(dated, today: today, firstWeekday: firstWeekday) {
        case .span(let span, let phrase):
            request.span = span
            request.when = displayed(phrase)
        case .unusable(let phrase):
            request.futureWhen = displayed(phrase)
        case .none:
            break
        }
        return request
    }

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// Date words for a reply, with month and day names capitalised: "in November".
    static func displayed(_ phrase: String) -> String {
        phrase.split(separator: " ").map { word -> String in
            let text = String(word)
            return months.contains(text.lowercased()) || weekdays.contains(text.lowercased()) ? text.capitalized : text
        }.joined(separator: " ")
    }

    /// "the last 5 screenshots", "3 photos", "the latest selfie".
    static func count(in lower: String) -> Int? {
        let words = numberWords.keys.sorted { $0.count > $1.count }.joined(separator: "|")
        if let found = captures("\\b(\\d{1,4}|\(words)) (?:[a-z]+ )?\(noun)\\b", lower), let value = found[1] {
            return Int(value) ?? numberWords[value]
        }
        if has("\\b(?:last|latest|newest|most recent) (?:photo|picture|pic|image|screen ?shot|video|clip|selfie)\\b", lower) {
            return 1
        }
        return nil
    }

    // MARK: Text

    /// The message without Friday's name, "please" or "can you" around it, or end punctuation.
    static func clean(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?").union(.whitespacesAndNewlines))
        let lead = "^(?:(?:hey |ok |okay )?friday[,!]? |please |can you |could you |would you |will you )"
        while let range = text.range(of: lead, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
        }
        text = text.replacingOccurrences(of: ",? please$", with: "", options: [.regularExpression, .caseInsensitive])
        return text.trimmingCharacters(in: CharacterSet(charactersIn: ".!?,").union(.whitespaces))
    }

    private static func unquoted(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'\u{201C}\u{201D}").union(.whitespaces))
    }

    private static func remove(_ range: Range<String.Index>, from text: String) -> String {
        var result = text
        result.replaceSubrange(range, with: " ")
        return result.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func has(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The groups of the first match, case-insensitive; group 0 is the whole match.
    private static func captures(_ pattern: String, _ text: String) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}
