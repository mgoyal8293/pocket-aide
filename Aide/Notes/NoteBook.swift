import Foundation

/// Saving notes and answering questions about them, all in code. The tools, the fast path and
/// the self-test call this; the model never writes a date, an amount or a note's words.
struct NoteBook {
    let store: any NoteStore
    let calendar: Calendar
    let locale: Locale
    let now: @Sendable () -> Date

    /// How many notes a range answer lists before counting the rest.
    static let maximumListed = 10
    /// How many earlier matches a "when did I last" answer shows under the latest one.
    static let maximumEarlier = 2

    var today: NoteDay { NoteDay(now(), calendar: calendar) }

    // MARK: Saving

    enum SaveOutcome: Equatable {
        case saved(Note, reading: NoteDateReading)
        case empty
        case failed(String)
    }

    /// Saves his words as they are, dated by the day his words name or else today.
    func save(_ raw: String) -> SaveOutcome {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .empty }
        let savedAt = now()
        let day = NoteDay(savedAt, calendar: calendar)
        let reading = NoteDateReader.read(text, today: day, firstWeekday: calendar.firstWeekday)
        let note = Note(text: text, savedAt: savedAt, savedDay: day, about: reading.span)
        do {
            try store.add(note)
        } catch {
            return .failed(error.localizedDescription)
        }
        return .saved(note, reading: reading)
    }

    // MARK: Finding

    enum FindOutcome: Equatable {
        /// The most recent matching note, and the ones before it (newest first).
        case latest(Note, earlier: [Note], total: Int)
        /// The notes in the period asked about, newest first.
        case inPeriod([Note], period: NoteSpan, subject: String)
        case nothing(subject: String, period: NoteSpan?)
        /// The time words could not be read as dates that have been; nothing is guessed.
        case unreadablePeriod(String)
        /// Nothing was named to look for.
        case noSubject
        case failed(String)
    }

    /// Finds the notes about `subject`, in `period` when one is named. Date words in either are
    /// read backwards from today by `NoteDateReader`, the same reader that dated the notes.
    func find(subject rawSubject: String, period rawPeriod: String?) -> FindOutcome {
        let subject = rawSubject.trimmingCharacters(in: .whitespacesAndNewlines)
        let periodText = rawPeriod?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let today = self.today

        var period: NoteSpan?
        var subjectText = subject
        let periodReading = NoteDateReader.read(periodText, today: today, firstWeekday: calendar.firstWeekday)
        switch periodReading {
        case .span(let span, _):
            period = span
        case .unusable:
            return .unreadablePeriod(periodText)
        case .none:
            if !NoteMatcher.queryWords(periodText).isEmpty {
                return .unreadablePeriod(periodText)
            }
            // The time may have been left in the subject: "electricity last month".
            if case .span(let span, let phrase) = NoteDateReader.read(subject, today: today, firstWeekday: calendar.firstWeekday) {
                period = span
                subjectText = NoteDateReader.removing(phrase, from: subject)
            }
        }

        let query = NoteMatcher.queryWords(subjectText)
        guard !query.isEmpty || period != nil else { return .noSubject }

        let notes: [Note]
        do {
            notes = try store.all()
        } catch {
            return .failed(error.localizedDescription)
        }
        var matching = query.isEmpty ? notes : notes.filter { NoteMatcher.matches(query: query, noteText: $0.searchableText) }
        matching.sort(by: Self.newestFirst)
        let named = query.joined(separator: " ")

        if let period {
            let inPeriod = matching.filter { $0.when.overlaps(period) }
            return inPeriod.isEmpty ? .nothing(subject: named, period: period) : .inPeriod(inPeriod, period: period, subject: named)
        }
        guard let latest = matching.first else { return .nothing(subject: named, period: nil) }
        return .latest(latest, earlier: Array(matching.dropFirst().prefix(Self.maximumEarlier)), total: matching.count)
    }

    /// The notes whose words match `subject`, newest first - for deleting one.
    func matching(_ subject: String) throws -> [Note] {
        let query = NoteMatcher.queryWords(subject)
        guard !query.isEmpty else { return [] }
        return try store.all().filter { NoteMatcher.matches(query: query, noteText: $0.searchableText) }.sorted(by: Self.newestFirst)
    }

    /// Newest first by the day it is about, then by when it was saved.
    static func newestFirst(_ a: Note, _ b: Note) -> Bool {
        if a.when.last != b.when.last { return a.when.last > b.when.last }
        return a.savedAt > b.savedAt
    }

    // MARK: Citing a note

    /// A note as an answer quotes it: its words, its date and its amounts, each copied from the
    /// note. Answers use `checkedCitation`, which checks this against the stored record.
    func citation(_ note: Note) -> NoteCitation {
        let dateRange = NoteDateReader.locate(note.text, today: note.savedDay, firstWeekday: calendar.firstWeekday).range
        return NoteCitation(
            note: note,
            quote: note.text,
            dateLabel: NoteDateText.label(note.when, locale: locale),
            amounts: NoteAmounts.amounts(in: note.text, excluding: dateRange)
        )
    }

    /// The citation an answer shows. It is read back against the note as it is stored now and
    /// checked (`NoteCitation.isFaithful`); when anything fails the check, the answer falls back
    /// to the stored words and date alone, with no amounts.
    func checkedCitation(_ note: Note) -> NoteCitation {
        let stored = (try? store.all())?.first { $0.id == note.id } ?? note
        let cited = citation(stored)
        if cited.isFaithful(to: stored, locale: locale, firstWeekday: calendar.firstWeekday) {
            return cited
        }
        return NoteCitation(note: stored, quote: stored.text, dateLabel: NoteDateText.label(stored.when, locale: locale), amounts: [])
    }
}

/// One note as an answer cites it.
struct NoteCitation: Equatable {
    let note: Note
    let quote: String
    let dateLabel: String
    let amounts: [String]

    /// Checks the citation against `stored`, the note as it is saved:
    /// - the quote is the stored words exactly, and the date is the stored note's own date;
    /// - every amount is written in the note somewhere outside its date words, and a bare number
    ///   is not one of the numbers of the date shown (so "December 3, 2026" can never come back
    ///   as the amounts 3 and 2026).
    func isFaithful(to stored: Note, locale: Locale, firstWeekday: Int = 1) -> Bool {
        let label = NoteDateText.label(stored.when, locale: locale)
        guard note.id == stored.id, quote == stored.text, dateLabel == label else { return false }
        let dateRange = NoteDateReader.locate(stored.text, today: stored.savedDay, firstWeekday: firstWeekday).range
        let labelNumbers = Set(label.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty })
        return amounts.allSatisfy { amount in
            if amount.allSatisfy(\.isNumber), labelNumbers.contains(amount) {
                return false
            }
            var from = stored.text.startIndex
            while from < stored.text.endIndex, let found = stored.text.range(of: amount, range: from..<stored.text.endIndex) {
                if let dateRange, found.overlaps(dateRange) {
                    from = found.upperBound
                    continue
                }
                return true
            }
            return false
        }
    }
}

/// What Friday says about notes. Every reply is built here from saved notes.
enum NoteReply {
    static func saved(_ note: Note, reading: NoteDateReading, book: NoteBook) -> String {
        let label = NoteDateText.label(note.when, locale: book.locale)
        var lines: [String] = []
        switch reading {
        case .span(_, let phrase):
            lines.append("Saved your note, dated \(label) (from \"\(phrase)\"):")
        case .unusable(let phrase):
            lines.append("Saved your note, dated today, \(label). \"\(phrase)\" isn't a day that has been, so I didn't use it as the date:")
        case .none:
            lines.append("Saved your note, dated today, \(label):")
        }
        lines.append("\"\(note.text)\"")
        return lines.joined(separator: "\n")
    }

    static let empty = "There was nothing to save. Say \"note:\" and then what you want me to keep."

    static func saveFailed(_ reason: String) -> String {
        "I couldn't save that note (\(reason)). Nothing was saved."
    }

    /// The reply to a question, and the notes it shows (each gets a Share button).
    static func answer(_ outcome: NoteBook.FindOutcome, book: NoteBook) -> (text: String, shown: [Note]) {
        switch outcome {
        case .latest(let note, let earlier, let total):
            var lines = cited(note, book: book, lead: "Last time:")
            if !earlier.isEmpty {
                lines.append(total > earlier.count + 1
                    ? "Earlier ones (\(total - 1) in all, newest first):"
                    : "Earlier:")
                for older in earlier {
                    lines.append("• \(NoteDateText.short(older.when, locale: book.locale)) - \"\(older.text)\"")
                }
            }
            return (lines.joined(separator: "\n"), [note] + earlier)

        case .inPeriod(let notes, let period, let subject):
            let periodLabel = NoteDateText.label(period, locale: book.locale)
            if notes.count == 1 {
                let lines = cited(notes[0], book: book, lead: "One note from \(periodLabel), dated")
                return (lines.joined(separator: "\n"), notes)
            }
            let about = subject.isEmpty ? "" : " about \"\(subject)\""
            var lines = ["\(notes.count) notes\(about) from \(periodLabel):"]
            let listed = notes.prefix(NoteBook.maximumListed)
            for note in listed {
                lines.append("• \(NoteDateText.short(note.when, locale: book.locale)) - \"\(note.text)\"")
            }
            if notes.count > listed.count {
                lines.append("...and \(notes.count - listed.count) more.")
            }
            return (lines.joined(separator: "\n"), Array(listed))

        case .nothing(let subject, let period):
            let about = subject.isEmpty ? "" : " about \"\(subject)\""
            let when = period.map { " from \(NoteDateText.label($0, locale: book.locale))" } ?? ""
            return ("I have no note\(about)\(when). I only answer from the notes you've saved, so I won't guess.", [])

        case .unreadablePeriod(let words):
            return ("I couldn't tell which days \"\(words)\" means, so I haven't guessed. Try \"last month\", \"in November\" or \"on 3 December\".", [])

        case .noSubject:
            return ("What should I look for in your notes?", [])

        case .failed(let reason):
            return ("I couldn't read your notes (\(reason)). Nothing was changed.", [])
        }
    }

    /// "When was that?" about the note last shown.
    static func whenWasThat(_ note: Note, book: NoteBook) -> String {
        cited(note, book: book, lead: "That note is dated").joined(separator: "\n")
    }

    /// The date line, the quote, and the amounts, after checking each against the note.
    private static func cited(_ note: Note, book: NoteBook, lead: String) -> [String] {
        let citation = book.checkedCitation(note)
        var lines = ["\(lead) \(citation.dateLabel)", "\"\(citation.quote)\""]
        if citation.note.about == nil {
            lines[0] += " (the day it was saved)"
        }
        if !citation.amounts.isEmpty {
            lines.append("Amount in the note: \(citation.amounts.joined(separator: ", "))")
        }
        return lines
    }

    // MARK: Deleting

    static func confirmDelete(_ note: Note, book: NoteBook) -> String {
        guard let picture = note.picture else {
            return "Delete this note?\n\(NoteDateText.label(note.when, locale: book.locale)) - \"\(note.text)\""
        }
        var lines = ["Delete this note and its picture?\n\(NoteDateText.label(note.when, locale: book.locale)) - \"\(note.text)\""]
        if let reminder = picture.reminder {
            lines.append("It has a reminder, \"\(reminder.title)\". After Yes I'll ask whether to delete that too.")
        }
        return lines.joined(separator: "\n")
    }

    static func deleteNoMatch(_ subject: String) -> String {
        subject.isEmpty
            ? "Which note? Say a few of its words. Nothing was deleted."
            : "I have no note about \"\(subject)\", so nothing was deleted."
    }

    static func deleteWhich(_ notes: [Note], subject: String, book: NoteBook) -> String {
        var lines = ["More than one note matches \"\(subject)\". Which one? Say more of its words:"]
        for note in notes.prefix(5) {
            lines.append("• \(NoteDateText.short(note.when, locale: book.locale)) - \"\(note.text)\"")
        }
        return lines.joined(separator: "\n")
    }

    static let oneAtATime = "I can delete one note at a time. Tap Yes or Cancel on the first, then ask again."

    static func deleted(_ note: Note, book: NoteBook) -> String {
        let picture = note.picture == nil ? "" : " Its picture is gone too."
        return "Deleted the note dated \(NoteDateText.label(note.when, locale: book.locale)): \"\(note.text)\".\(picture)"
    }

    static let alreadyGone = "That note is no longer saved, so nothing was changed."

    static func undone(_ note: Note) -> String {
        "Undone - the note \"\(note.text)\" is no longer saved."
    }

    /// The text a Share button hands to the share sheet: the note and its date.
    static func shareText(_ note: Note, locale: Locale) -> String {
        "\(note.text)\n(\(NoteDateText.label(note.when, locale: locale)))"
    }
}
