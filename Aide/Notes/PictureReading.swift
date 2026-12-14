import Foundation
import FoundationModels
import ImageIO
import Vision

/// Reads the text in a picture. The app uses Vision on the phone; tests give their own.
protocol PictureTextReading: Sendable {
    /// The text in the picture, line by line, top to bottom.
    func text(in image: Data) async throws -> String
}

enum PictureReadingError: Error, LocalizedError {
    case unreadableImage

    var errorDescription: String? {
        "the picture could not be opened"
    }
}

/// Vision's text recognition, on the phone. Nothing leaves it.
struct VisionTextReader: PictureTextReading {
    func text(in image: Data) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try Self.recognise(image)
        }.value
    }

    private static func recognise(_ image: Data) throws -> String {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
              let picture = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw PictureReadingError.unreadableImage }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: picture, orientation: orientation(source), options: [:])
        try handler.perform([request])
        let observations = request.results ?? []
        return observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// The picture's own orientation, so a photo taken sideways is read the right way up.
    private static func orientation(_ source: CGImageSource) -> CGImagePropertyOrientation {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let raw = properties[kCGImagePropertyOrientation] as? UInt32,
              let orientation = CGImagePropertyOrientation(rawValue: raw)
        else { return .up }
        return orientation
    }
}

/// Reads nothing: the default, so tests never run Vision unless they give a reader.
struct NoPictureText: PictureTextReading {
    func text(in image: Data) async throws -> String { "" }
}

/// Labels what kind of item a picture is when code cannot tell. The answer is only ever one word
/// from `PictureKind.all`; it never supplies a code, an amount or a date.
protocol ItemLabeling: Sendable {
    func label(_ text: String) async -> String?
}

/// No label: the default, so tests never call the model.
struct NoItemLabel: ItemLabeling {
    func label(_ text: String) async -> String? { nil }
}

/// The on-device model picks one kind from the list, when it is available.
struct OnDeviceItemLabel: ItemLabeling {
    func label(_ text: String) async -> String? {
        guard case .available = SystemLanguageModel.default.availability, !text.isEmpty else { return nil }
        let instructions = "You sort saved pictures. Answer with exactly one word or phrase from this list and nothing else: \(PictureKind.all.joined(separator: ", ")), other."
        let session = LanguageModelSession(instructions: instructions)
        let excerpt = String(text.prefix(600))
        let answer = try? await session.respond(to: "What kind of item is this text from?\n\(excerpt)").content
        return PictureKind.accepted(answer)
    }
}
