import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Reads a picture of his sheet into rows of cells, top to bottom and left to right, on the
/// phone. Nothing it reads leaves the phone or reaches a model.
protocol SheetPictureReading: Sendable {
    func rows(in image: Data) async throws -> [[String]]
}

/// Vision on the phone. The table reader added in iOS 26 (`RecognizeDocumentsRequest`) is asked
/// first; when it finds no table, the text Vision reads is laid out into rows and columns by its
/// position on the picture (`SheetLayout`). Language correction is off, so a digit is never
/// changed to make a word.
struct VisionSheetReader: SheetPictureReading {
    func rows(in image: Data) async throws -> [[String]] {
        if let table = try? await Self.documentTable(image), table.count >= 2,
           table.contains(where: { $0.filter { !$0.isEmpty }.count >= 2 }) {
            return table
        }
        return try await Task.detached(priority: .userInitiated) {
            try Self.laidOut(image)
        }.value
    }

    /// The largest table Vision's document reader finds, as text cells.
    static func documentTable(_ image: Data) async throws -> [[String]]? {
        let request = RecognizeDocumentsRequest()
        let observations = try await request.perform(on: image)
        guard let document = observations.first?.document,
              let table = document.tables.max(by: { $0.rows.count < $1.rows.count })
        else { return nil }
        var width = 0
        for row in table.rows {
            for cell in row {
                width = max(width, cell.columnRange.upperBound + 1)
            }
        }
        guard width > 0 else { return nil }
        var grid: [[String]] = []
        for row in table.rows {
            var cells = Array(repeating: "", count: width)
            for cell in row {
                let text = cell.content.text.transcript
                    .components(separatedBy: .newlines).joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let column = cell.columnRange.lowerBound
                if column >= 0, column < width, cells[column].isEmpty {
                    cells[column] = text
                }
            }
            if cells.contains(where: { !$0.isEmpty }) {
                grid.append(cells)
            }
        }
        return grid
    }

    /// Vision's text, word by word with where each word is, laid out into rows and columns.
    static func laidOut(_ image: Data) throws -> [[String]] {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
              let picture = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw PictureReadingError.unreadableImage }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: picture, options: [:])
        try handler.perform([request])
        let width = CGFloat(picture.width)
        let height = CGFloat(picture.height)
        func frame(_ box: CGRect) -> CGRect {
            // Vision's boxes are 0 to 1 from the bottom left; the layout works in pixels from the top.
            CGRect(x: box.minX * width, y: (1 - box.maxY) * height, width: box.width * width, height: box.height * height)
        }
        var pieces: [SheetLayout.Piece] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let string = candidate.string
            let whole = observation.boundingBox
            let words = SheetLayout.wordRanges(string)
            var boxes: [CGRect] = []
            for range in words {
                let found: VNRectangleObservation? = (try? candidate.boundingBox(for: range)) ?? nil
                boxes.append(found?.boundingBox ?? whole)
            }
            // Some Vision versions give every word the whole line's box: then each word's place is
            // worked out from where its letters sit in the line.
            let allWhole = words.count > 1 && boxes.allSatisfy { $0.width >= whole.width * 0.95 }
            let count = max(string.count, 1)
            for (index, range) in words.enumerated() {
                var box = boxes[index]
                if allWhole {
                    let start = string.distance(from: string.startIndex, to: range.lowerBound)
                    let length = string.distance(from: range.lowerBound, to: range.upperBound)
                    box = CGRect(x: whole.minX + whole.width * CGFloat(start) / CGFloat(count), y: whole.minY,
                                 width: whole.width * CGFloat(length) / CGFloat(count), height: whole.height)
                }
                pieces.append(SheetLayout.Piece(text: String(string[range]), frame: frame(box)))
            }
        }
        return SheetLayout.rows(pieces)
    }
}

/// Reads the text the picture reader gives, one row a line and cells split at "|", a tab or two
/// or more spaces: the scenarios and tests that give text instead of a picture.
struct TextSheetReader: SheetPictureReading {
    let reader: any PictureTextReading

    func rows(in image: Data) async throws -> [[String]] {
        Self.rows(fromText: try await reader.text(in: image))
    }

    static func rows(fromText text: String) -> [[String]] {
        text.components(separatedBy: .newlines).compactMap { line -> [String]? in
            var trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let cells: [String]
            if trimmed.contains("|") {
                if trimmed.hasPrefix("|") { trimmed.removeFirst() }
                if trimmed.hasSuffix("|") { trimmed.removeLast() }
                cells = trimmed.components(separatedBy: "|")
            } else if trimmed.contains("\t") {
                cells = trimmed.components(separatedBy: "\t")
            } else {
                cells = trimmed.replacingOccurrences(of: " {2,}", with: "\u{1F}", options: .regularExpression)
                    .components(separatedBy: "\u{1F}")
            }
            return cells.map { $0.trimmingCharacters(in: .whitespaces) }
        }
    }
}

/// Words read from a picture, with where they are, laid out into the rows and columns of a table:
/// words on one level make a row; the columns come from the rows that have the most common number
/// of cells, and every word goes to the column it sits under.
enum SheetLayout {
    struct Piece: Equatable, Sendable {
        var text: String
        /// In pixels, from the top left.
        var frame: CGRect
    }

    /// The ranges of the words in a line of text.
    static func wordRanges(_ text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            if text[index].isWhitespace {
                if let begun = start {
                    ranges.append(begun..<index)
                    start = nil
                }
            } else if start == nil {
                start = index
            }
            index = text.index(after: index)
        }
        if let begun = start {
            ranges.append(begun..<text.endIndex)
        }
        return ranges
    }

    static func rows(_ pieces: [Piece]) -> [[String]] {
        let words = pieces.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty && $0.frame.height > 0 }
        guard !words.isEmpty else { return [] }
        let heights = words.map(\.frame.height).sorted()
        let typical = max(heights[heights.count / 2], 1)

        // Rows: words whose middles are within half a line of each other.
        var lines: [[Piece]] = []
        var middles: [CGFloat] = []
        for word in words.sorted(by: { $0.frame.midY < $1.frame.midY }) {
            if let last = middles.last, abs(word.frame.midY - last) < typical * 0.5 {
                lines[lines.count - 1].append(word)
                let line = lines[lines.count - 1]
                middles[middles.count - 1] = line.map(\.frame.midY).reduce(0, +) / CGFloat(line.count)
            } else {
                lines.append([word])
                middles.append(word.frame.midY)
            }
        }
        lines = lines.map { $0.sorted { $0.frame.minX < $1.frame.minX } }

        // Cells: words in a row closer than a short gap.
        let cellLines: [[Piece]] = lines.map { line in
            var cells: [Piece] = []
            for word in line {
                if var last = cells.last, word.frame.minX - last.frame.maxX < typical * 0.75 {
                    last.text += " " + word.text
                    last.frame = last.frame.union(word.frame)
                    cells[cells.count - 1] = last
                } else {
                    cells.append(word)
                }
            }
            return cells
        }

        // Columns: from the rows with the most common number of cells, two or more.
        var counts: [Int: Int] = [:]
        for line in cellLines where line.count >= 2 {
            counts[line.count, default: 0] += 1
        }
        guard let common = counts.max(by: { ($0.value, $0.key) < ($1.value, $1.key) })?.key else {
            return cellLines.map { $0.map(\.text) }
        }
        let far = CGFloat.greatestFiniteMagnitude
        var columns: [(low: CGFloat, high: CGFloat)] = Array(repeating: (low: far, high: -far), count: common)
        for line in cellLines where line.count == common {
            for (index, cell) in line.enumerated() {
                columns[index].low = min(columns[index].low, cell.frame.minX)
                columns[index].high = max(columns[index].high, cell.frame.maxX)
            }
        }

        func column(of word: Piece) -> Int {
            var best = 0
            var bestOverlap: CGFloat = 0
            var nearest = 0
            var nearestDistance = CGFloat.greatestFiniteMagnitude
            for (index, span) in columns.enumerated() {
                let overlap = min(span.high, word.frame.maxX) - max(span.low, word.frame.minX)
                if overlap > bestOverlap {
                    bestOverlap = overlap
                    best = index
                }
                let distance = abs((span.low + span.high) / 2 - word.frame.midX)
                if distance < nearestDistance {
                    nearestDistance = distance
                    nearest = index
                }
            }
            return bestOverlap > 0 ? best : nearest
        }

        return lines.map { line in
            var cells = Array(repeating: "", count: common)
            for word in line {
                let index = column(of: word)
                cells[index] = cells[index].isEmpty ? word.text : cells[index] + " " + word.text
            }
            return cells
        }
    }
}
