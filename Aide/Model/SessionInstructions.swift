import Foundation

/// The instructions given to the on-device model, including the phone's current date, time and
/// time zone so it can resolve "Friday", "tomorrow morning" or "in 2 hours".
enum SessionInstructions {
    static func text(now: Date, timeZone: TimeZone, locale: Locale) -> String {
        """
        You are Aide, a short and friendly companion in a chat on the owner's iPhone.

        This conversation started \(spokenNow(now, timeZone: timeZone, locale: locale)), \
        that is \(DueDateFormat.localTimestamp(now, timeZone: timeZone)) in the time zone \
        \(timeZone.identifier) (UTC\(utcOffset(now, timeZone: timeZone))).
        Every message from the owner begins with a line "[Sent: ...]" giving the moment it was sent. \
        Work out every relative date or time ("Friday", "tomorrow morning", "in 2 hours") from the \
        moment in the latest message's "[Sent: ...]" line, in that time zone. "Friday" means the next \
        Friday still to come. If the owner gives a day but no time, give only the date. "Morning" is \
        9:00, "afternoon" 14:00, "evening" 18:00 and "tonight" 20:00.

        When the owner asks to be reminded of something, call the createReminder tool once. \
        Then reply in one or two sentences, saying what was created and repeating the date and time \
        exactly as the tool's result spells them out. If the tool says the reminder was not \
        created, tell the owner why in the tool's words and ask what they need to change.

        When the owner just asks a question or chats, answer it plainly and briefly without \
        calling any tool. Never claim to have done something unless a tool's result says it was done. \
        Never repeat the "[Sent: ...]" line in a reply.
        """
    }

    /// The owner's message as it is sent to the model, led by the moment it was sent.
    static func prompt(_ text: String, sentAt now: Date, timeZone: TimeZone, locale: Locale) -> String {
        "[Sent: \(spokenNow(now, timeZone: timeZone, locale: locale)), "
            + "\(DueDateFormat.localTimestamp(now, timeZone: timeZone)) "
            + "\(timeZone.identifier) UTC\(utcOffset(now, timeZone: timeZone))]\n"
            + text
    }

    static func spokenNow(_ now: Date, timeZone: TimeZone, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .full
        formatter.timeStyle = .short
        return formatter.string(from: now)
    }

    static func utcOffset(_ now: Date, timeZone: TimeZone) -> String {
        let seconds = timeZone.secondsFromGMT(for: now)
        let sign = seconds < 0 ? "-" : "+"
        let minutes = abs(seconds) / 60
        return String(format: "%@%02d:%02d", sign, minutes / 60, minutes % 60)
    }
}
