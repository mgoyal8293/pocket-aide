import Foundation

/// When this copy of Friday was signed and when its signature runs out.
struct SigningWindow: Equatable, Sendable {
    let signedAt: Date
    let expiresAt: Date
    /// Where the dates came from, for the self-test screen.
    let source: String
}

/// The 7-day limit on a free Apple ID: AltStore signs the app for 7 days, and after that it does
/// not open until it is refreshed. From day 5 a thin banner says how many days are left.
///
/// The dates come from the provisioning profile AltStore puts inside the app when it signs it
/// (`embedded.mobileprovision`, which carries `CreationDate` and `ExpirationDate`). A build with
/// no profile - the simulator, or the unsigned CI build - falls back to when the app was
/// installed on the phone, plus 7 days.
enum RefreshExpiry {
    static let validity: TimeInterval = 7 * 24 * 60 * 60
    /// The banner shows from this many whole days after signing.
    static let bannerFromDay = 5
    private static let day: TimeInterval = 24 * 60 * 60

    /// The window for the running app.
    static func current(bundle: Bundle = .main) -> SigningWindow? {
        if let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
           let data = try? Data(contentsOf: url),
           let window = profileWindow(data) {
            return window
        }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: bundle.bundlePath),
           let installed = (attributes[.creationDate] ?? attributes[.modificationDate]) as? Date {
            return SigningWindow(signedAt: installed, expiresAt: installed.addingTimeInterval(validity), source: "the day the app was installed")
        }
        return nil
    }

    /// Reads `CreationDate` and `ExpirationDate` from a provisioning profile. The profile is a
    /// signed envelope around a property list, so the list is cut out of it and read.
    static func profileWindow(_ data: Data) -> SigningWindow? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }
        let plist = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let object = try? PropertyListSerialization.propertyList(from: plist, format: nil),
              let dictionary = object as? [String: Any],
              let created = dictionary["CreationDate"] as? Date,
              let expires = dictionary["ExpirationDate"] as? Date
        else { return nil }
        return SigningWindow(signedAt: created, expiresAt: expires, source: "the signing profile")
    }

    /// Whole days left before the signature runs out, counting part of a day as a day; 0 once it
    /// has run out.
    static func daysLeft(_ window: SigningWindow, now: Date) -> Int {
        let remaining = window.expiresAt.timeIntervalSince(now)
        guard remaining > 0 else { return 0 }
        return Int((remaining / day).rounded(.up))
    }

    /// The banner's line, or nil before day 5.
    static func banner(_ window: SigningWindow?, now: Date) -> String? {
        guard let window else { return nil }
        let elapsedDays = Int((now.timeIntervalSince(window.signedAt) / day).rounded(.down))
        guard elapsedDays >= bannerFromDay || now >= window.expiresAt else { return nil }
        let remaining = window.expiresAt.timeIntervalSince(now)
        if remaining <= 0 {
            return "Friday's 7 days are up. Refresh it in AltStore (My Apps > Refresh All) so it keeps opening."
        }
        if remaining < day {
            return "Less than a day left - refresh Friday in AltStore today (My Apps > Refresh All)."
        }
        let left = daysLeft(window, now: now)
        return "\(left == 1 ? "1 day" : "\(left) days") left before Friday needs a refresh in AltStore (My Apps > Refresh All)."
    }
}
