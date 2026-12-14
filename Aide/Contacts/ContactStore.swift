import Contacts
import Foundation

/// Where contacts are read and written. The app uses `SystemContactStore` (the owner's Contacts);
/// tests use `MemoryContactStore`.
protocol ContactStore: Sendable {
    /// The current access, without asking.
    func access() -> ContactAccess
    /// Asks iOS the first time (its alert shows the usage description); afterwards returns the
    /// answer already given.
    func requestAccess() async -> ContactAccess
    /// Every contact Friday can see.
    func all() throws -> [SavedContact]
    func contact(id: String) throws -> SavedContact?
    /// Writes a new contact and returns it with its identifier.
    func add(_ draft: ContactDraft) throws -> SavedContact
    /// Replaces the contact's numbers, emails, company and note with these.
    func update(_ contact: SavedContact) throws -> SavedContact
    func delete(id: String) throws
}

enum ContactStoreError: LocalizedError, Equatable {
    case notFound
    case noAccess

    var errorDescription: String? {
        switch self {
        case .notFound: return "that contact is no longer in Contacts"
        case .noAccess: return "Friday is not allowed to use Contacts"
        }
    }
}

/// Phone numbers as stored: what he said, with spaces, dashes, dots and brackets taken out. A
/// leading + is kept; nothing is ever added (no country code is guessed).
enum ContactNumber {
    static func stored(_ spoken: String) -> String {
        let trimmed = spoken.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.filter(\.isASCIIDigit)
        return trimmed.hasPrefix("+") ? "+" + digits : digits
    }

    /// The digits alone, for comparing two numbers.
    static func digits(_ number: String) -> String {
        number.filter(\.isASCIIDigit)
    }

    /// "9 8 7 6 5, 4 3 2 1 0": digits read one by one, in groups, so the voice never says
    /// "nine billion".
    static func spoken(_ number: String) -> String {
        let digits = Array(number.filter { $0.isASCIIDigit })
        let plus = number.trimmingCharacters(in: .whitespaces).hasPrefix("+") ? "plus " : ""
        let size = digits.count % 5 == 0 ? 5 : 4
        var groups: [String] = []
        var index = 0
        while index < digits.count {
            let end = min(index + size, digits.count)
            groups.append(digits[index..<end].map(String.init).joined(separator: " "))
            index = end
        }
        return plus + groups.joined(separator: ", ")
    }
}

extension Character {
    var isASCIIDigit: Bool {
        isASCII && isNumber
    }
}

/// Contacts kept in memory: the default when nothing else is given, and the fake store tests use.
final class MemoryContactStore: ContactStore, @unchecked Sendable {
    private let lock = NSLock()
    private var contacts: [SavedContact]
    private var _access: ContactAccess
    private let grantsAs: ContactAccess
    private var nextID = 1
    private var _accessRequests = 0
    private var _deleted: [String] = []
    /// With limited access, the ids the owner shared; contacts Friday adds join them.
    private var shared: Set<String>?

    /// `access` is the state before asking; `grants` is what asking gives. `shared`, with limited
    /// access, is which contacts Friday may see.
    init(_ contacts: [SavedContact] = [], access: ContactAccess = .full, grants: ContactAccess = .full,
         shared: Set<String>? = nil) {
        self.contacts = contacts
        _access = access
        grantsAs = grants
        self.shared = shared
    }

    var everything: [SavedContact] {
        lock.lock(); defer { lock.unlock() }
        return contacts
    }

    var accessRequests: Int {
        lock.lock(); defer { lock.unlock() }
        return _accessRequests
    }

    var deleted: [String] {
        lock.lock(); defer { lock.unlock() }
        return _deleted
    }

    func access() -> ContactAccess {
        lock.lock(); defer { lock.unlock() }
        return _access
    }

    func requestAccess() async -> ContactAccess {
        answerAccessRequest()
    }

    private func answerAccessRequest() -> ContactAccess {
        lock.lock(); defer { lock.unlock() }
        if _access == .notDetermined {
            _accessRequests += 1
            _access = grantsAs
        }
        return _access
    }

    private func visible() -> [SavedContact] {
        guard _access.canRead else { return [] }
        guard _access == .limited, let shared else { return contacts }
        return contacts.filter { shared.contains($0.id) }
    }

    func all() throws -> [SavedContact] {
        lock.lock(); defer { lock.unlock() }
        guard _access.canRead else { throw ContactStoreError.noAccess }
        return visible()
    }

    func contact(id: String) throws -> SavedContact? {
        lock.lock(); defer { lock.unlock() }
        return visible().first { $0.id == id }
    }

    func add(_ draft: ContactDraft) throws -> SavedContact {
        lock.lock(); defer { lock.unlock() }
        guard _access.canRead else { throw ContactStoreError.noAccess }
        let contact = SavedContact(
            id: "contact-\(nextID)", givenName: draft.givenName, familyName: draft.familyName,
            phones: draft.phones.map { ContactPhone(ContactNumber.stored($0), label: "mobile") },
            emails: draft.emails, company: draft.company, note: draft.note)
        nextID += 1
        contacts.append(contact)
        shared?.insert(contact.id)
        return contact
    }

    func update(_ contact: SavedContact) throws -> SavedContact {
        lock.lock(); defer { lock.unlock() }
        guard let index = contacts.firstIndex(where: { $0.id == contact.id }) else { throw ContactStoreError.notFound }
        contacts[index] = contact
        return contact
    }

    func delete(id: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard let index = contacts.firstIndex(where: { $0.id == id }) else { throw ContactStoreError.notFound }
        contacts.remove(at: index)
        _deleted.append(id)
    }
}

/// The owner's Contacts, through the Contacts framework. The Note field is never read or written
/// (it needs an entitlement a free Apple ID cannot have); the note is kept in the job title.
final class SystemContactStore: ContactStore, @unchecked Sendable {
    private let store = CNContactStore()

    private static let keys: [CNKeyDescriptor] = [
        CNContactIdentifierKey, CNContactGivenNameKey, CNContactFamilyNameKey, CNContactPhoneNumbersKey,
        CNContactEmailAddressesKey, CNContactOrganizationNameKey, CNContactJobTitleKey,
    ] as [CNKeyDescriptor]

    func access() -> ContactAccess {
        Self.access(CNContactStore.authorizationStatus(for: .contacts))
    }

    private static func access(_ status: CNAuthorizationStatus) -> ContactAccess {
        switch status {
        case .authorized: return .full
        case .limited: return .limited
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        @unknown default: return .denied
        }
    }

    func requestAccess() async -> ContactAccess {
        guard access() == .notDetermined else { return access() }
        _ = try? await store.requestAccess(for: .contacts)
        return access()
    }

    func all() throws -> [SavedContact] {
        guard access().canRead else { throw ContactStoreError.noAccess }
        let request = CNContactFetchRequest(keysToFetch: Self.keys)
        request.sortOrder = .userDefault
        var found: [SavedContact] = []
        try store.enumerateContacts(with: request) { contact, _ in
            found.append(Self.saved(contact))
        }
        return found
    }

    func contact(id: String) throws -> SavedContact? {
        try fetch(id).map(Self.saved)
    }

    private func fetch(_ id: String) throws -> CNContact? {
        do {
            return try store.unifiedContact(withIdentifier: id, keysToFetch: Self.keys)
        } catch let error as CNError where error.code == .recordDoesNotExist {
            return nil
        }
    }

    func add(_ draft: ContactDraft) throws -> SavedContact {
        let contact = CNMutableContact()
        contact.givenName = draft.givenName
        contact.familyName = draft.familyName
        contact.phoneNumbers = draft.phones.map {
            CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: ContactNumber.stored($0)))
        }
        contact.emailAddresses = draft.emails.map { CNLabeledValue(label: CNLabelHome, value: $0 as NSString) }
        contact.organizationName = draft.company
        contact.jobTitle = draft.note
        let request = CNSaveRequest()
        request.add(contact, toContainerWithIdentifier: nil)
        try store.execute(request)
        return Self.saved(contact)
    }

    func update(_ changed: SavedContact) throws -> SavedContact {
        guard let current = try fetch(changed.id), let contact = current.mutableCopy() as? CNMutableContact else {
            throw ContactStoreError.notFound
        }
        // Numbers and emails already there keep their labels; new ones are added as mobile/home.
        contact.phoneNumbers = changed.phones.map { phone in
            if let existing = current.phoneNumbers.first(where: { ContactNumber.digits($0.value.stringValue) == ContactNumber.digits(phone.number) }) {
                return existing
            }
            return CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: phone.number))
        }
        contact.emailAddresses = changed.emails.map { email in
            if let existing = current.emailAddresses.first(where: { ($0.value as String).caseInsensitiveCompare(email) == .orderedSame }) {
                return existing
            }
            return CNLabeledValue(label: CNLabelHome, value: email as NSString)
        }
        contact.organizationName = changed.company
        contact.jobTitle = changed.note
        let request = CNSaveRequest()
        request.update(contact)
        try store.execute(request)
        return Self.saved(contact)
    }

    func delete(id: String) throws {
        guard let current = try fetch(id), let contact = current.mutableCopy() as? CNMutableContact else {
            throw ContactStoreError.notFound
        }
        let request = CNSaveRequest()
        request.delete(contact)
        try store.execute(request)
    }

    private static func saved(_ contact: CNContact) -> SavedContact {
        SavedContact(
            id: contact.identifier,
            givenName: contact.givenName,
            familyName: contact.familyName,
            phones: contact.phoneNumbers.map {
                ContactPhone($0.value.stringValue, label: $0.label.map(CNLabeledValue<NSString>.localizedString(forLabel:)))
            },
            emails: contact.emailAddresses.map { $0.value as String },
            company: contact.organizationName,
            note: contact.jobTitle)
    }
}
