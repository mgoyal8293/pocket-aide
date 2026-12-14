import Foundation

/// One phone number on a contact: as stored (digits, with a leading + kept when given) and its
/// label in Contacts ("mobile", "home"), if any.
struct ContactPhone: Equatable, Hashable, Sendable {
    var number: String
    var label: String?

    init(_ number: String, label: String? = nil) {
        self.number = number
        self.label = label
    }
}

/// A contact as Friday reads it from, and writes it to, the owner's Contacts. This is the one type
/// every contact feature shares: saving, finding, and the lookup a later slice uses to send a
/// message ("text Rahul") reads its `phones`.
///
/// The note ("plumber") is kept in the contact's job title. Contacts' own Note field needs an
/// entitlement Apple grants only to paid, reviewed apps, which a free Apple ID cannot have.
struct SavedContact: Identifiable, Equatable, Sendable {
    /// The contact's identifier in Contacts (`CNContact.identifier`).
    let id: String
    var givenName: String
    var familyName: String
    var phones: [ContactPhone]
    var emails: [String]
    var company: String
    /// Kept in the contact's job title in Contacts.
    var note: String

    init(id: String, givenName: String, familyName: String = "", phones: [ContactPhone] = [],
         emails: [String] = [], company: String = "", note: String = "") {
        self.id = id
        self.givenName = givenName
        self.familyName = familyName
        self.phones = phones
        self.emails = emails
        self.company = company
        self.note = note
    }

    /// "Rahul Sharma"; the company when the contact has no name.
    var name: String {
        let full = [givenName, familyName].filter { !$0.isEmpty }.joined(separator: " ")
        if !full.isEmpty { return full }
        return company.isEmpty ? "(no name)" : company
    }
}

/// A new contact read from what the owner said. Every field is copied from his words, and
/// `ContactCheck` proves it in code before anything is written.
struct ContactDraft: Equatable, Sendable {
    var givenName: String
    var familyName: String
    /// Each number exactly as he gave it ("98765 43210"); stored as `ContactNumber.stored`.
    var phones: [String]
    var emails: [String]
    var company: String
    var note: String

    init(name: String, phones: [String] = [], emails: [String] = [], company: String = "", note: String = "") {
        let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        givenName = words.first ?? ""
        familyName = words.dropFirst().joined(separator: " ")
        self.phones = phones
        self.emails = emails
        self.company = company
        self.note = note
    }

    var name: String {
        [givenName, familyName].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// Whether Friday may use Contacts.
enum ContactAccess: Equatable, Sendable {
    case notDetermined
    case full
    /// iOS 18 and later: only the contacts he picked (and the ones Friday saves).
    case limited
    case denied
    case restricted

    var canRead: Bool {
        self == .full || self == .limited
    }
}

/// What a lookup by name found.
struct ContactSearch: Equatable, Sendable {
    var access: ContactAccess
    /// Best first: name matches before company or note matches.
    var matches: [SavedContact]
    /// With limited access, how many contacts Friday can see at all.
    var visibleCount: Int
}

/// Finds contacts by name, partial name, company or note, returning their numbers. The lookup the
/// messaging slice reuses: `ContactLookup(store:).contacts(named: "Rahul")`.
struct ContactLookup: Sendable {
    let store: any ContactStore

    /// Asks for Contacts access the first time; afterwards reads only.
    func contacts(named query: String) async -> ContactSearch {
        var access = store.access()
        if access == .notDetermined {
            access = await store.requestAccess()
        }
        guard access.canRead else {
            return ContactSearch(access: access, matches: [], visibleCount: 0)
        }
        let all = (try? store.all()) ?? []
        return ContactSearch(access: access, matches: ContactMatcher.matches(query, in: all), visibleCount: all.count)
    }

    /// The contacts a name means that have at least one phone number.
    func numbers(for name: String) async -> [SavedContact] {
        await contacts(named: name).matches.filter { !$0.phones.isEmpty }
    }
}
