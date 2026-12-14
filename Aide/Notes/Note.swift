import Foundation

/// A calendar day - year, month and day - with no time of day and no time zone.
///
/// Notes are dated in days, never in instants: "paid the gas bill on the 3rd" is about a day, and
/// comparing moments instead is what dated notes a week out in the app this one follows. Day
/// arithmetic runs on a Gregorian calendar in UTC, so daylight saving can never move a day.
struct NoteDay: Codable, Hashable, Comparable, Sendable, CustomStringConvertible {
    let year: Int
    let month: Int
    let day: Int

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// Nil for a day that does not exist, such as 31 June or 29 February 2026.
    init?(year: Int, month: Int, day: Int) {
        guard (1...12).contains(month), day >= 1, day <= Self.daysIn(year: year, month: month) else {
            return nil
        }
        self.init(checkedYear: year, month: month, day: day)
    }

    private init(checkedYear year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// The day `date` falls on in `calendar`'s time zone, counted on the Gregorian calendar
    /// whatever calendar the phone is set to.
    init(_ date: Date, calendar: Calendar) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        self.init(checkedYear: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    static func daysIn(year: Int, month: Int) -> Int {
        guard (1...12).contains(month),
              let first = utc.date(from: DateComponents(year: year, month: month, day: 1)),
              let range = utc.range(of: .day, in: .month, for: first)
        else { return 0 }
        return range.count
    }

    /// Midday in UTC: a moment that is safely inside the day for arithmetic.
    private var anchor: Date {
        Self.utc.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    func adding(days: Int) -> NoteDay {
        NoteDay(Self.utc.date(byAdding: .day, value: days, to: anchor)!, calendar: Self.utc)
    }

    /// 1 is Sunday, 7 is Saturday, as `Calendar` counts them.
    var weekday: Int {
        Self.utc.component(.weekday, from: anchor)
    }

    /// Whole days from `other` to this day; negative when this day is earlier.
    func days(since other: NoteDay) -> Int {
        Self.utc.dateComponents([.day], from: other.anchor, to: anchor).day ?? 0
    }

    /// The first moment of this day in `calendar`'s time zone.
    func startDate(in calendar: Calendar) -> Date {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian.date(from: DateComponents(year: year, month: month, day: day))!
    }

    /// This day at midday UTC, for formatting with a formatter set to UTC.
    var formattingDate: Date { anchor }

    var firstOfMonth: NoteDay { NoteDay(checkedYear: year, month: month, day: 1) }
    var lastOfMonth: NoteDay { NoteDay(checkedYear: year, month: month, day: Self.daysIn(year: year, month: month)) }

    /// The first day of the month `count` months before this day's month.
    func monthsBack(_ count: Int) -> NoteDay {
        let index = year * 12 + (month - 1) - count
        return NoteDay(checkedYear: index / 12, month: index % 12 + 1, day: 1)
    }

    static func < (lhs: NoteDay, rhs: NoteDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    /// "2026-12-03"
    var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }
}

/// The days a note is about: one day ("on the 3rd"), or a run of them ("last month" is the whole
/// of that month). Both ends are included.
struct NoteSpan: Codable, Hashable, Sendable {
    let first: NoteDay
    let last: NoteDay

    init(first: NoteDay, last: NoteDay) {
        self.first = min(first, last)
        self.last = max(first, last)
    }

    init(day: NoteDay) {
        self.init(first: day, last: day)
    }

    static func month(of day: NoteDay) -> NoteSpan {
        NoteSpan(first: day.firstOfMonth, last: day.lastOfMonth)
    }

    static func year(_ year: Int) -> NoteSpan {
        NoteSpan(first: NoteDay(year: year, month: 1, day: 1)!, last: NoteDay(year: year, month: 12, day: 31)!)
    }

    var isSingleDay: Bool { first == last }

    func contains(_ day: NoteDay) -> Bool { first <= day && day <= last }

    func overlaps(_ other: NoteSpan) -> Bool { first <= other.last && other.first <= last }

    /// The same span with its end held to `day`, for "this month" read part way through it.
    func ending(atMost day: NoteDay) -> NoteSpan {
        NoteSpan(first: first, last: min(last, day))
    }
}

/// A fact the owner asked Friday to keep: his words exactly as he gave them, the day he saved it,
/// and - when his words name one - the day or days it is about.
struct Note: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    /// His words, verbatim, minus only the "note:" or "remember that" that addressed Friday.
    let text: String
    /// The moment it was saved.
    let savedAt: Date
    /// The phone's calendar day it was saved on, fixed then, so a later time-zone change never
    /// moves it.
    let savedDay: NoteDay
    /// The day or days his words named ("on the 3rd", "last month"), or nil when they named none.
    let about: NoteSpan?
    /// Set on a note saved from a picture: the picture, what was read from it and the reminder
    /// made for it. Nil on a plain note, and on every note saved before pictures could be kept.
    let picture: PictureNoteDetails?

    init(id: UUID = UUID(), text: String, savedAt: Date, savedDay: NoteDay, about: NoteSpan?,
         picture: PictureNoteDetails? = nil) {
        self.id = id
        self.text = text
        self.savedAt = savedAt
        self.savedDay = savedDay
        self.about = about
        self.picture = picture
    }

    /// The same note with its picture details replaced: a reminder added after the date was asked.
    func with(picture: PictureNoteDetails?) -> Note {
        Note(id: id, text: text, savedAt: savedAt, savedDay: savedDay, about: about, picture: picture)
    }

    /// Every word a question can find the note by: its text and, for a picture note, his words,
    /// the kind of item, the code and the text read from the picture.
    var searchableText: String {
        guard let picture else { return text }
        return [text, picture.words, picture.kind ?? "", picture.code ?? "", picture.recognisedText]
            .joined(separator: "\n")
    }

    /// What the note is dated: the day his words named, or else the day he saved it.
    var when: NoteSpan { about ?? NoteSpan(day: savedDay) }
}

/// How a note's date is written for the owner.
enum NoteDateText {
    /// "Thursday, December 3, 2026" for one day, "November 2026" for a whole month, "2025" for a
    /// whole year, "December 7, 2026 to December 13, 2026" otherwise.
    static func label(_ span: NoteSpan, locale: Locale) -> String {
        if span.isSingleDay {
            return format(span.first, locale: locale, template: nil)
        }
        if span.first == span.first.firstOfMonth, span.last == span.first.lastOfMonth {
            return format(span.first, locale: locale, template: "MMMMyyyy")
        }
        if span == NoteSpan.year(span.first.year) {
            return String(span.first.year)
        }
        return format(span.first, locale: locale, template: "MMMMdyyyy")
            + " to " + format(span.last, locale: locale, template: "MMMMdyyyy")
    }

    /// "Thu, Dec 3" - short, for lines in a list.
    static func short(_ span: NoteSpan, locale: Locale) -> String {
        if span.isSingleDay {
            return format(span.first, locale: locale, template: "EEEMMMdyyyy")
        }
        return label(span, locale: locale)
    }

    private static func format(_ day: NoteDay, locale: Locale, template: String?) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        if let template {
            formatter.setLocalizedDateFormatFromTemplate(template)
        } else {
            formatter.dateStyle = .full
            formatter.timeStyle = .none
        }
        return formatter.string(from: day.formattingDate)
    }
}
