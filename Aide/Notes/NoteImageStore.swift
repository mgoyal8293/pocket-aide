import Foundation
import UIKit

/// Pictures kept with notes, as files in the app's own storage on the phone (Application Support,
/// which Files does not show), written with the same file protection as the notes themselves. A
/// note holds only the file names; the weekly copy to Files copies the files beside the text.
final class NoteImageStore: @unchecked Sendable {
    let folder: URL
    private let lock = NSLock()

    init(folder: URL) {
        self.folder = folder
    }

    /// `Note pictures` in Application Support.
    static func live() -> NoteImageStore {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return NoteImageStore(folder: base.appendingPathComponent("Note pictures", isDirectory: true))
    }

    /// A store in a new temporary folder, for tests and the self-test.
    static func temporary() -> NoteImageStore {
        NoteImageStore(folder: FileManager.default.temporaryDirectory
            .appendingPathComponent("note-pictures-\(UUID().uuidString)", isDirectory: true))
    }

    /// The longest side a kept picture is held to: a screenshot stays sharp, a camera photo shrinks.
    static let largestSide: CGFloat = 2400

    /// Keeps a picture and returns its file name. A picture iOS can read is kept as a JPEG no larger
    /// than `largestSide`; anything else is kept as it came.
    func save(_ data: Data) throws -> String {
        lock.lock(); defer { lock.unlock() }
        let (bytes, ext) = Self.prepared(data)
        let name = "\(UUID().uuidString).\(ext)"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try bytes.write(to: folder.appendingPathComponent(name),
                        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return name
    }

    func data(_ name: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return try? Data(contentsOf: url(name))
    }

    func url(_ name: String) -> URL {
        folder.appendingPathComponent((name as NSString).lastPathComponent)
    }

    func delete(_ names: [String]) {
        lock.lock(); defer { lock.unlock() }
        for name in names {
            try? FileManager.default.removeItem(at: url(name))
        }
    }

    /// Copies the pictures into `destination`, keeping their names; returns how many were copied.
    @discardableResult
    func copy(_ names: [String], to destination: URL) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        guard !names.isEmpty else { return 0 }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        var copied = 0
        for name in names {
            let source = url(name)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            let target = destination.appendingPathComponent(source.lastPathComponent)
            if FileManager.default.fileExists(atPath: target.path) {
                copied += 1
                continue
            }
            try FileManager.default.copyItem(at: source, to: target)
            copied += 1
        }
        return copied
    }

    private static func prepared(_ data: Data) -> (Data, String) {
        guard let image = UIImage(data: data) else { return (data, "img") }
        let longest = max(image.size.width, image.size.height, 1)
        let scale = min(1, largestSide / longest)
        let resized: UIImage
        if scale < 1 {
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            resized = image.preparingThumbnail(of: size) ?? image
        } else {
            resized = image
        }
        guard let jpeg = resized.jpegData(compressionQuality: 0.85) else { return (data, "img") }
        return (jpeg, "jpg")
    }
}
