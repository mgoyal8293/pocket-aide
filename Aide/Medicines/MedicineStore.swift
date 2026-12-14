import Foundation

/// Where the owner's medicines are kept. Only on the phone.
protocol MedicineStore: Sendable {
    func all() throws -> [Medicine]
    /// Adds the medicine, or replaces the one with the same id.
    func save(_ medicine: Medicine) throws
    func remove(id: UUID) throws
}

/// The medicines as one JSON file in the app's Application Support folder, on this iPhone only.
final class FileMedicineStore: MedicineStore, @unchecked Sendable {
    private let lock = NSLock()
    private let url: URL
    private var cache: [Medicine]?

    init(url: URL? = nil) {
        if let url {
            self.url = url
        } else {
            let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.url = folder.appendingPathComponent("medicines.json")
        }
    }

    func all() throws -> [Medicine] {
        lock.lock(); defer { lock.unlock() }
        return try load()
    }

    func save(_ medicine: Medicine) throws {
        lock.lock(); defer { lock.unlock() }
        var medicines = try load()
        if let index = medicines.firstIndex(where: { $0.id == medicine.id }) {
            medicines[index] = medicine
        } else {
            medicines.append(medicine)
        }
        try write(medicines)
    }

    func remove(id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        var medicines = try load()
        medicines.removeAll { $0.id == id }
        try write(medicines)
    }

    private func load() throws -> [Medicine] {
        if let cache { return cache }
        guard FileManager.default.fileExists(atPath: url.path) else {
            cache = []
            return []
        }
        let data = try Data(contentsOf: url)
        let medicines = try JSONDecoder().decode([Medicine].self, from: data)
        cache = medicines
        return medicines
    }

    private func write(_ medicines: [Medicine]) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(medicines).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        cache = medicines
    }
}

/// Medicines held in memory only: the default where no store is given, and for tests.
final class InMemoryMedicineStore: MedicineStore, @unchecked Sendable {
    private let lock = NSLock()
    private var medicines: [Medicine]

    init(_ medicines: [Medicine] = []) {
        self.medicines = medicines
    }

    func all() throws -> [Medicine] {
        lock.lock(); defer { lock.unlock() }
        return medicines
    }

    func save(_ medicine: Medicine) throws {
        lock.lock(); defer { lock.unlock() }
        if let index = medicines.firstIndex(where: { $0.id == medicine.id }) {
            medicines[index] = medicine
        } else {
            medicines.append(medicine)
        }
    }

    func remove(id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        medicines.removeAll { $0.id == id }
    }
}
