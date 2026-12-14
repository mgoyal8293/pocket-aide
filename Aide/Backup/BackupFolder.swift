import Foundation

/// The folder the backup is written to. The app uses the iCloud Drive folder he picked once in
/// Files; tests use one in memory.
protocol BackupFolder: Sendable {
    /// How he would find it in Files.
    var name: String { get }
    /// The file's contents, or nil when there is no such file.
    func read(_ path: String) throws -> Data?
    func write(_ path: String, _ data: Data) throws
    func remove(_ path: String) throws
    /// The names of the files in a folder inside it ("" for the top), or none when it is missing.
    func list(_ directory: String) throws -> [String]
}

/// A folder he picked in Files, kept as a bookmark. Every read and write goes through a file
/// coordinator, so iCloud Drive downloads a file that is only in the cloud before it is read and
/// uploads what is written.
final class PickedBackupFolder: BackupFolder, @unchecked Sendable {
    let url: URL

    init(url: URL) {
        self.url = url
    }

    var name: String { url.lastPathComponent }

    func read(_ path: String) throws -> Data? {
        try withAccess { () throws -> Data? in
            let target = url.appendingPathComponent(path)
            let placeholder = target.deletingLastPathComponent()
                .appendingPathComponent(".\(target.lastPathComponent).icloud")
            let manager = FileManager.default
            guard manager.fileExists(atPath: target.path) || manager.fileExists(atPath: placeholder.path) else { return nil }
            if !manager.fileExists(atPath: target.path) {
                try? manager.startDownloadingUbiquitousItem(at: target)
            }
            var problem: NSError?
            var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: target, options: [], error: &problem) { readable in
                result = Result { try Data(contentsOf: readable) }
            }
            if let problem { throw problem }
            return try result.get()
        }
    }

    func write(_ path: String, _ data: Data) throws {
        try withAccess { () throws -> Void in
            let target = url.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            var problem: NSError?
            var result: Result<Void, Error> = .success(())
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: target, options: .forReplacing, error: &problem) { writable in
                result = Result { try data.write(to: writable, options: .atomic) }
            }
            if let problem { throw problem }
            try result.get()
        }
    }

    func remove(_ path: String) throws {
        try withAccess { () throws -> Void in
            let target = url.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: target.path) else { return }
            var problem: NSError?
            var result: Result<Void, Error> = .success(())
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: target, options: .forDeleting, error: &problem) { deletable in
                result = Result { try FileManager.default.removeItem(at: deletable) }
            }
            if let problem { throw problem }
            try result.get()
        }
    }

    func list(_ directory: String) throws -> [String] {
        try withAccess { () throws -> [String] in
            let folder = directory.isEmpty ? url : url.appendingPathComponent(directory, isDirectory: true)
            guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
            return try FileManager.default.contentsOfDirectory(atPath: folder.path).compactMap { name in
                // A file only in iCloud shows as ".name.icloud" until it is downloaded.
                if name.hasPrefix("."), name.hasSuffix(".icloud") {
                    return String(name.dropFirst().dropLast(".icloud".count))
                }
                return name.hasPrefix(".") ? nil : name
            }
        }
    }

    private func withAccess<T>(_ work: () throws -> T) throws -> T {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try work()
    }
}

/// A backup folder in memory, for tests and the self-test's scratch restore.
final class MemoryBackupFolder: BackupFolder, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    let name: String

    init(name: String = "Test folder") {
        self.name = name
    }

    var paths: [String] { lock.withLock { files.keys.sorted() } }

    func read(_ path: String) throws -> Data? { lock.withLock { files[path] } }
    func write(_ path: String, _ data: Data) throws { lock.withLock { files[path] = data } }
    func remove(_ path: String) throws { lock.withLock { files[path] = nil } }

    func list(_ directory: String) throws -> [String] {
        let prefix = directory.isEmpty ? "" : (directory.hasSuffix("/") ? directory : directory + "/")
        return lock.withLock {
            files.keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }.filter { !$0.contains("/") }.sorted()
        }
    }

    /// Flips one byte, as a damaged or changed file would be.
    func damage(_ path: String) {
        lock.withLock {
            guard var data = files[path], !data.isEmpty else { return }
            data[data.startIndex] ^= 0xFF
            files[path] = data
        }
    }
}
