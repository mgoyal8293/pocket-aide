import Foundation

/// What of a reply is read out. Short replies - a done confirmation, a plain answer, a question
/// back - are read in full. A list is shown, not read: only its count line is spoken, as
/// "You have 3 reminders today". An empty reply, or a long one, is not spoken.
enum SpokenReply {
    /// Replies longer than this are shown only.
    static let maximumLength = 400

    static func line(for reply: String) -> String? {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lines = text.components(separatedBy: "\n")

        if let count = countLine(in: lines) {
            return count
        }

        guard text.count <= maximumLength else { return nil }
        let spoken = lines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.hasPrefix("•") ? String($0.dropFirst()).trimmingCharacters(in: .whitespaces) : $0 }
            .map(endedAsSentence)
            .joined(separator: " ")
        return spoken.isEmpty ? nil : spoken
    }

    /// A list is a line like "3 reminders today:" followed by bullet lines. Returns the spoken
    /// count, or nil when the reply is not a list.
    static func countLine(in lines: [String]) -> String? {
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let first = line.first, first.isNumber, line.hasSuffix(":"),
                  index + 1 < lines.count,
                  lines[index + 1].trimmingCharacters(in: .whitespaces).hasPrefix("•")
            else { continue }
            var count = String(line.dropLast())
            if let open = count.range(of: " (") {
                count = String(count[..<open.lowerBound])
            }
            return "You have \(count)."
        }
        return nil
    }

    private static func endedAsSentence(_ line: String) -> String {
        guard let last = line.last else { return line }
        return ".?!:".contains(last) ? line : line + "."
    }
}
