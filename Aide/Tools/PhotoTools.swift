import Foundation
import FoundationModels

/// Shows photos, lists albums, makes one, or adds or moves photos into an album, for a photo
/// request worded in a way the code reader did not take. The model only fills in the form; every
/// album name and date it gives is checked against the owner's own words, and an add or move
/// still waits for Yes.
struct SortPhotosTool: Tool {
    let name = "sortPhotos"
    let description = "Shows the owner's photos, lists or makes albums, or adds or moves photos into an album after a Yes. Never deletes."

    @Generable
    struct Arguments {
        @Guide(description: "What to do: show, add, move, albums (list the albums) or newAlbum.")
        var action: String
        @Guide(description: "The kind, if said: screenshots, videos or selfies. Leave empty for all photos.")
        var kind: String?
        @Guide(description: "When they were taken, exactly as the owner said it, such as yesterday or in November. Leave empty if not said.")
        var when: String?
        @Guide(description: "How many of the newest, only if the owner said a number.")
        var count: Int?
        @Guide(description: "The album they are in now, exactly as said. Leave empty if not said.")
        var fromAlbum: String?
        @Guide(description: "The album to put them in or to make, exactly as said.")
        var toAlbum: String?
        @Guide(description: "True when the owner means the photos just talked about, such as those or them.")
        var those: Bool?
    }

    let desk: PhotoDesk
    let board: ToolReplyBoard

    func call(arguments: Arguments) async throws -> String {
        let said = desk.state.message
        let action = arguments.action.lowercased()
        let target = Self.said(arguments.toAlbum, in: said).flatMap(PhotoWords.albumTitle)
        let output: PhotoOutput
        if action.contains("delete") || action.contains("remove") || action.contains("trash") {
            output = await desk.perform(.delete)
        } else if action.contains("albums") || action == "list" {
            output = await desk.perform(.listAlbums)
        } else if action.contains("new") || action.contains("make") || action.contains("create") {
            if let target {
                output = await desk.perform(.createAlbum(target))
            } else {
                output = PhotoOutput(text: "What should the new album be called?")
            }
        } else {
            let wanted = self.request(arguments, said: said)
            if action.contains("show") || action.contains("find") {
                output = await desk.perform(.show(wanted))
            } else if let target {
                output = await desk.perform(action.contains("move") ? .move(wanted, to: target) : .add(wanted, to: target))
            } else {
                output = PhotoOutput(text: "Which album should they go in? Say its name.")
            }
        }
        board.post(output.text)
        desk.state.noteTurn(output)
        return ToolReplyText.shown(output.text)
    }

    /// The form as filled in, keeping only what appears in the owner's own words.
    private func request(_ arguments: Arguments, said: String) -> PhotoRequest {
        var request = PhotoRequest()
        if arguments.those == true, desk.state.selection != nil {
            request.those = true
            return request
        }
        let kind = (arguments.kind ?? "").lowercased()
        if kind.contains("screen") {
            request.kind = .screenshot
        } else if kind.contains("video") {
            request.kind = .video
        } else if kind.contains("selfie") {
            request.kind = .selfie
        }
        if let count = arguments.count, count > 0, PhotoWords.count(in: said.lowercased()) == count {
            request.count = count
        }
        request.album = Self.said(arguments.fromAlbum, in: said)
        if let when = Self.said(arguments.when, in: said) {
            let today = NoteDay(desk.now(), calendar: desk.calendar)
            switch NoteDateReader.read(when.lowercased(), today: today, firstWeekday: desk.calendar.firstWeekday) {
            case .span(let span, let phrase):
                request.span = span
                request.when = PhotoWords.displayed(phrase)
            case .unusable(let phrase):
                request.futureWhen = PhotoWords.displayed(phrase)
            case .none:
                break
            }
        }
        return request
    }

    /// The words, when the owner said them; nil otherwise.
    private static func said(_ words: String?, in message: String) -> String? {
        let trimmed = words?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty, message.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil else {
            return nil
        }
        return trimmed
    }
}
