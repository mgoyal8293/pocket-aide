import Foundation

/// Everything Friday does with photos, in code: pick photos by date, kind, album or "the last N",
/// list and make albums, add or move photos into an album after a Yes, save pictures given in the
/// chat to an album, and Undo. Every reply is built from what Photos returned.
///
/// No photo is ever deleted from the library: `PhotoStore` has no way to, and a request to delete
/// is answered with `refusal`. A move takes photos out of the album they were picked from - only a
/// user album - and they stay in the library.
struct PhotoDesk {
    let store: any PhotoStore
    let state: PhotoConversationState
    let calendar: Calendar
    let now: @Sendable () -> Date
    /// The change block's limit is `limits.other`.
    var limits: WaitLimits = .standard
    /// Where a change block that answers after its limit says what it did.
    var lateNotices = LateNotices()

    /// Makes `change` in one change block, waiting at most `limits.other` for Photos to answer.
    ///
    /// A block cannot be stopped once begun, so Cancel does not cut this short: it runs apart
    /// from the request (an unstructured task does not inherit its cancellation) up to its own
    /// limit. Past the limit the block is left to finish, and `late` turns what it came back with
    /// into the line the chat shows then - so the owner always learns whether it happened.
    private func applyWithin(_ change: PhotoChange,
                             late: @escaping @Sendable (Result<PhotoChangeResult, Error>) -> String) async throws -> PhotoChangeResult {
        let store = self.store
        let limit = limits.other
        let notices = lateNotices
        return try await Task {
            try await Wait.run(within: limit, late: { outcome in notices.post(late(outcome)) }) {
                try await store.apply(change)
            }
        }.value
    }

    /// What a block that answered late did, for the line the chat shows then.
    private static func lateLine(_ outcome: Result<PhotoChangeResult, Error>, done: String, failed: String) -> String {
        switch outcome {
        case .success:
            return "Photos answered at last: \(done)"
        case .failure(let error):
            return "Photos answered at last: \(failed) (\(error.localizedDescription))."
        }
    }

    static let settingsPath = "Settings > Privacy & Security > Photos > Friday"
    static let refusal = "Deleting photos is not something I do, so nothing was changed. You can delete them yourself in the Photos app."
    static let whichPhotos = "Which photos? Say, for example, \"the last 5 screenshots\", \"photos from yesterday\" or \"the videos in Goa\"."
    /// The most albums one reply lists.
    static let largestList = 20

    // MARK: Handled without the model

    /// A photo request read in code, or the answer to "which album?". Nil sends the message on.
    func direct(_ text: String) async -> PhotoOutput? {
        if case .album(let pictures) = state.prompt {
            if PhotoWords.isCancel(text) {
                state.setPrompt(nil)
                return PhotoOutput(text: "Cancelled. Nothing was saved to Photos.")
            }
            // "Save this with the info" is a note, which the session saves before asking here.
            // Said with an album ("save it to Receipts with the info"), the picture is saved
            // there and the reply says how to keep its text as a note too; said without one, the
            // question stays open. The whole sentence is never taken for an album name.
            if PhotoWords.asksToRead(text) && !PhotoWords.looksLikeAName(text) {
                if let title = PhotoWords.albumAnswer(text) {
                    var output = await planSave(pictures, to: title)
                    output.text += " " + Self.alsoAsNote
                    return output
                }
                let question = Self.whichAlbum(pictures)
                return PhotoOutput(text: question, spoken: question, strip: PhotoStrip(pictures: pictures))
            }
            // "Save it", "yes": a save with no album named asks again rather than guessing one.
            if PhotoWords.isSaveWithoutAlbum(text) {
                let question = Self.whichAlbum(pictures)
                return PhotoOutput(text: question, spoken: question, strip: PhotoStrip(pictures: pictures))
            }
            // A request for another area ("remind me to call mom") is not an album name.
            let domains = ToolRouter.domains(for: text)
            let otherArea = domains.count == 1 && !domains.contains(.photos)
            if !otherArea, let title = PhotoWords.albumAnswer(text) {
                return await planSave(pictures, to: title)
            }
            // Not an answer: the question is dropped and the message read as a new request.
            state.setPrompt(nil)
        }
        guard let command = command(text) else {
            // "Read the text in this screenshot" with no picture attached: answered at once, not
            // sent to a model that cannot see pictures.
            if Self.asksToReadAPicture(text) {
                return PhotoOutput(text: Self.attachToRead, spoken: Self.attachToReadSpoken)
            }
            return nil
        }
        return await perform(command)
    }


    /// A message that names a picture and asks for what is in it.
    static func asksToReadAPicture(_ text: String) -> Bool {
        PhotoWords.asksToRead(text) && PhotoWords.mightBePhotos(text, hasSelection: false)
            && !text.lowercased().contains("album") && !ToolRouter.namesOtherArea(text)
            && ToolRouter.domains(for: text) == [.photos]
    }

    /// Whether `direct` answers this in code, so it works while the model is unavailable.
    func answersInCode(_ text: String) -> Bool {
        state.prompt != nil || command(text) != nil || Self.asksToReadAPicture(text)
    }

    private func command(_ text: String) -> PhotoCommand? {
        let hasSelection = state.selection != nil
        guard PhotoWords.mightBePhotos(text, hasSelection: hasSelection) else { return nil }
        // Album titles only when access was already given; never asked for here.
        let titles = store.access() == .full ? ((try? store.albums()) ?? []).map(\.title) : []
        return PhotoWords.command(text, today: NoteDay(now(), calendar: calendar), firstWeekday: calendar.firstWeekday,
                                  albums: titles, hasSelection: hasSelection)
    }

    /// Carries out a command read in code or filled in by the model's tool.
    func perform(_ command: PhotoCommand) async -> PhotoOutput {
        switch command {
        case .delete:
            return PhotoOutput(text: Self.refusal, spoken: "Deleting photos is not something I do.")
        case .listAlbums:
            return await listAlbums()
        case .createAlbum(let title):
            return await makeAlbum(title)
        case .show(let request):
            return await show(request)
        case .add(let request, let target):
            return await plan(request, to: target, move: false)
        case .move(let request, let target):
            return await plan(request, to: target, move: true)
        }
    }

    // MARK: Albums

    private func listAlbums() async -> PhotoOutput {
        if let problem = await accessProblem() { return problem }
        let albums: [PhotoAlbum]
        do {
            albums = try store.albums()
        } catch {
            return PhotoOutput(text: Self.unreadable(error))
        }
        guard !albums.isEmpty else {
            let text = "You have no albums of your own yet. Say \"make an album called Goa\" to start one."
            return PhotoOutput(text: text, spoken: "You have no albums of your own yet.")
        }
        let sorted = albums.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let count = "You have \(albums.count) album\(albums.count == 1 ? "" : "s")"
        var lines = [count + ":"]
        for album in sorted.prefix(Self.largestList) {
            lines.append("• \(album.title) - \(album.count) item\(album.count == 1 ? "" : "s")")
        }
        if albums.count > Self.largestList {
            lines.append("...and \(albums.count - Self.largestList) more.")
        }
        return PhotoOutput(text: lines.joined(separator: "\n"), spoken: count + ".")
    }

    /// An empty album is made at once, with Undo.
    private func makeAlbum(_ title: String) async -> PhotoOutput {
        if let problem = await accessProblem() { return problem }
        do {
            if let existing = Self.album(named: title, in: try store.albums()) {
                let text = "You already have an album called \(existing.title), so nothing was made."
                return PhotoOutput(text: text, spoken: text)
            }
            let result = try await applyWithin(PhotoChange(createAlbum: title)) { outcome in
                Self.lateLine(outcome, done: "the album \(title) was made.", failed: "the album \(title) was not made")
            }
            guard let id = result.albumID else {
                return PhotoOutput(text: "Photos didn't say whether \(title) was made. Check the Photos app.")
            }
            let token = state.offerUndo(PhotoUndo(kind: .madeAlbum(albumID: id, title: title)))
            let text = "Made a new album, \(title). It's empty; say \"put the photos from yesterday in \(title)\" to fill it."
            return PhotoOutput(text: text, spoken: "Made a new album, \(title).", undo: token)
        } catch let error where WaitError.isStop(error) {
            // Read back: the album is there or it is not.
            if let made = Self.album(named: title, in: (try? store.albums()) ?? []) {
                let text = "Making the album took a long time, but Photos shows it finished: \(made.title) is there."
                return PhotoOutput(text: text, spoken: text)
            }
            let text = "Making the album \(title) is taking too long: Photos hasn't answered and the album isn't there yet. I'll say here whether it was made when Photos answers."
            return PhotoOutput(text: text, spoken: "Making the album is taking too long.")
        } catch {
            return PhotoOutput(text: "I couldn't make the album \(title) (\(error.localizedDescription)). Nothing was changed.")
        }
    }

    // MARK: Picking photos

    private func show(_ request: PhotoRequest) async -> PhotoOutput {
        if let problem = await accessProblem() { return problem }
        switch pick(request) {
        case .failure(let reply):
            return reply.output
        case .success(let pick):
            state.setSelection(pick)
            let text = "Found " + pick.description + "."
            return PhotoOutput(text: text, spoken: text, strip: PhotoStrip(assetIDs: pick.ids))
        }
    }

    private struct Reply: Error {
        let output: PhotoOutput
        init(_ text: String) { output = PhotoOutput(text: text, spoken: text) }
    }

    /// The photos the request means, newest first.
    private func pick(_ request: PhotoRequest) -> Result<PhotoPick, Reply> {
        if let future = request.futureWhen {
            return .failure(Reply("\"\(future)\" is still to come, so there are no photos from then."))
        }
        if request.those {
            guard let selection = state.selection else { return .failure(Reply(Self.whichPhotos)) }
            return .success(selection)
        }
        guard request.isNarrowed else { return .failure(Reply(Self.whichPhotos)) }
        var source: PhotoAlbum?
        var query = PhotoQuery(kind: request.kind, limit: request.count)
        do {
            if let name = request.album {
                let albums = try store.albums()
                guard let album = Self.album(named: name, in: albums) else {
                    return .failure(Reply(Self.noAlbum(name, albums: albums)))
                }
                source = album
                query.albumID = album.id
            }
            if let span = request.span {
                query.from = span.first.startDate(in: calendar)
                query.to = span.last.adding(days: 1).startDate(in: calendar)
            }
            let found = try store.assets(query)
            guard !found.isEmpty else {
                var text = "No " + (request.kind?.noun(2) ?? "photos")
                if let when = request.when { text += " taken \(when)" }
                if let source { text += " in \(source.title)" }
                return .failure(Reply(text + "."))
            }
            let description = Self.describe(request, found: found.count, source: source?.title)
            return .success(PhotoPick(ids: found.map(\.id), description: description,
                                      sourceAlbumID: source?.id, sourceTitle: source?.title))
        } catch {
            return .failure(Reply(Self.unreadable(error)))
        }
    }

    /// "the last 5 screenshots taken yesterday in Goa", "12 photos taken in november".
    static func describe(_ request: PhotoRequest, found: Int, source: String?) -> String {
        let noun = request.kind?.noun(found) ?? (found == 1 ? "photo" : "photos")
        var text: String
        if let count = request.count, count == found {
            text = count == 1 ? "the last \(noun)" : "the last \(count) \(noun)"
        } else {
            text = "\(found) \(noun)"
        }
        if let when = request.when { text += " taken \(when)" }
        if let source { text += " in \(source)" }
        return text
    }

    // MARK: Adding and moving

    /// Shows the photos, their count and what will happen, with Yes and Cancel. Nothing changes
    /// until Yes.
    func plan(_ request: PhotoRequest, to title: String, move: Bool) async -> PhotoOutput {
        if let problem = await accessProblem() { return problem }
        let pick: PhotoPick
        switch self.pick(request) {
        case .failure(let reply): return reply.output
        case .success(let found): pick = found
        }
        state.setSelection(pick)
        let albums: [PhotoAlbum]
        let already: Set<String>
        let target: PhotoAlbum?
        do {
            albums = try store.albums()
            target = Self.album(named: title, in: albums)
            already = try target.map { try store.members(of: $0.id, among: pick.ids) } ?? []
        } catch {
            return PhotoOutput(text: Self.unreadable(error))
        }
        let targetTitle = target?.title ?? title
        if let target, target.id == pick.sourceAlbumID {
            let text = "Those are already in \(target.title), so nothing was changed."
            return PhotoOutput(text: text, spoken: text, strip: PhotoStrip(assetIDs: pick.ids))
        }
        // A move takes them out of the album they were picked from; picked any other way, they
        // are only added.
        let isMove = move && pick.sourceAlbumID != nil
        let newly = pick.ids.filter { !already.contains($0) }
        if newly.isEmpty && !isMove {
            let text = pick.ids.count == 1 ? "That one is already in \(targetTitle)." : "All \(pick.ids.count) are already in \(targetTitle)."
            return PhotoOutput(text: text, spoken: text, strip: PhotoStrip(assetIDs: pick.ids))
        }
        let change = PhotoChange(
            createAlbum: target == nil ? title : nil,
            addTo: target?.id,
            add: newly,
            removeFrom: isMove ? pick.sourceAlbumID : nil,
            remove: isMove ? pick.ids : [])
        let pending = PendingPhotoChange(id: UUID(), change: change, pick: pick, targetTitle: targetTitle,
                                         createsAlbum: target == nil, isMove: isMove, newlyAdded: newly, pictures: [],
                                         targetCountBefore: target?.count)
        state.offer(pending)

        let what = Self.describe(pickWithoutSource: pick)
        var question: String
        if isMove, let source = pick.sourceTitle {
            question = "Move \(what) out of \(source) and into \(targetTitle)?"
        } else {
            question = "Add \(what) to \(targetTitle)?"
        }
        var notes: [String] = []
        if target == nil {
            notes.append("There is no album called \(title) yet; Yes creates it.")
        }
        if !isMove && newly.count < pick.ids.count {
            notes.append("\(pick.ids.count - newly.count) of them \(pick.ids.count - newly.count == 1 ? "is" : "are") already there.")
        }
        notes.append(isMove ? "They stay in your library; nothing is deleted." : "They stay where they are too; nothing is deleted.")
        let text = ([question] + notes).joined(separator: " ")
        return PhotoOutput(text: text, spoken: question, strip: PhotoStrip(assetIDs: pick.ids), confirmation: pending.id)
    }

    /// The pick's description without "in <album>", for "out of <album>" to say instead.
    private static func describe(pickWithoutSource pick: PhotoPick) -> String {
        guard let source = pick.sourceTitle, pick.description.hasSuffix(" in \(source)") else { return pick.description }
        return String(pick.description.dropLast(" in \(source)".count))
    }

    // MARK: Pictures given in the chat

    /// Pictures given through the photo picker: asks which album they go to.
    func received(_ pictures: [DroppedPicture]) -> PhotoOutput {
        let pictures = pictures.filter { $0.assetID != nil || $0.data != nil }
        guard !pictures.isEmpty else {
            return PhotoOutput(text: "I couldn't read those pictures. Try picking them again.")
        }
        state.setPrompt(.album(pictures))
        let question = Self.whichAlbum(pictures)
        return PhotoOutput(text: question, spoken: question, strip: PhotoStrip(pictures: pictures))
    }

    static func whichAlbum(_ pictures: [DroppedPicture]) -> String {
        let these = pictures.count == 1 ? "this picture" : "these \(pictures.count) pictures"
        return "Which album should I save \(these) to? Say its name, or a new one."
    }

    /// Asked to read a picture with none attached: how to give it one.
    static let attachToRead = "Attach the picture first - tap the photo button, or paste it into the message box - then say what to keep, and I'll read it on the phone and save it as a note."
    static let attachToReadSpoken = "Attach the picture first, then say what to keep."
    /// After a picture is saved to an album with "with the info": how to keep its text as a note.
    static let alsoAsNote = "To keep what it says as a note too, attach it again and say \"save it\"."

    private func planSave(_ pictures: [DroppedPicture], to title: String) async -> PhotoOutput {
        state.setPrompt(nil)
        if let problem = await accessProblem() { return problem }
        let target: PhotoAlbum?
        let already: Set<String>
        let inLibrary = pictures.compactMap(\.assetID)
        do {
            target = Self.album(named: title, in: try store.albums())
            already = try target.map { try store.members(of: $0.id, among: inLibrary) } ?? []
        } catch {
            return PhotoOutput(text: Self.unreadable(error))
        }
        let targetTitle = target?.title ?? title
        let newly = inLibrary.filter { !already.contains($0) }
        let newImages = pictures.filter { $0.assetID == nil }.compactMap(\.data)
        let these = pictures.count == 1 ? "this picture" : "these \(pictures.count) pictures"
        guard !newly.isEmpty || !newImages.isEmpty else {
            let text = pictures.count == 1 ? "That picture is already in \(targetTitle)." : "Those pictures are already in \(targetTitle)."
            return PhotoOutput(text: text, spoken: text, strip: PhotoStrip(pictures: pictures))
        }
        let change = PhotoChange(createAlbum: target == nil ? title : nil, addTo: target?.id, add: newly, newImages: newImages)
        let pick = PhotoPick(ids: inLibrary, description: these, sourceAlbumID: nil, sourceTitle: nil)
        let pending = PendingPhotoChange(id: UUID(), change: change, pick: pick, targetTitle: targetTitle,
                                         createsAlbum: target == nil, isMove: false, newlyAdded: newly, pictures: pictures,
                                         targetCountBefore: target?.count)
        state.offer(pending)
        let question = "Save \(these) to \(targetTitle)?"
        var notes: [String] = []
        if target == nil {
            notes.append("There is no album called \(title) yet; Yes creates it.")
        }
        if !newImages.isEmpty {
            let count = newImages.count
            notes.append(count == pictures.count && count == 1
                         ? "It will be added to your library too."
                         : "\(count) of them will be added to your library too.")
        }
        let text = ([question] + notes).joined(separator: " ")
        return PhotoOutput(text: text, spoken: question, strip: PhotoStrip(pictures: pictures), confirmation: pending.id)
    }

    // MARK: Yes, Cancel and Undo

    /// The owner tapped Yes: the whole change is made in one change block. Nil when the id is
    /// not a photo change.
    func confirm(_ id: UUID) async -> PhotoOutput? {
        guard let pending = state.takePending(id) else { return nil }
        if let problem = await accessProblem() { return problem }
        let result: PhotoChangeResult
        let doing = Self.doing(pending)
        let target = pending.targetTitle
        do {
            result = try await applyWithin(pending.change) { outcome in
                Self.lateLine(outcome, done: "\(doing.lowercased()) finished - they're in \(target). Undo isn't offered for this one; you can change it in the Photos app.",
                              failed: "\(doing.lowercased()) did not happen, so nothing was changed")
            }
        } catch let error where WaitError.isStop(error) {
            return unanswered(pending)
        } catch {
            let text = "I couldn't change Photos (\(error.localizedDescription)). Nothing was changed."
            return PhotoOutput(text: text, spoken: "I couldn't change Photos. Nothing was changed.")
        }
        let albumID = result.albumID ?? pending.change.addTo ?? ""
        let added = pending.newlyAdded + result.created
        let token = state.offerUndo(PhotoUndo(kind: .sorted(
            albumID: albumID, title: pending.targetTitle, added: added,
            restoreTo: pending.isMove ? pending.pick.sourceAlbumID : nil,
            restoreTitle: pending.isMove ? pending.pick.sourceTitle : nil,
            restore: pending.isMove ? pending.change.remove : [],
            madeAlbum: pending.createsAlbum, newPhotos: result.created.count)))

        let text: String
        let strip: PhotoStrip
        if !pending.pictures.isEmpty {
            let count = pending.pictures.count
            text = "Saved \(count == 1 ? "the picture" : "the \(count) pictures") to \(pending.targetTitle)."
            strip = PhotoStrip(pictures: pending.pictures)
            state.setSelection(PhotoPick(ids: pending.pick.ids + result.created, description: count == 1 ? "the picture" : "the \(count) pictures",
                                         sourceAlbumID: nil, sourceTitle: nil))
        } else if pending.isMove, let source = pending.pick.sourceTitle {
            text = "Moved \(Self.describe(pickWithoutSource: pending.pick)) to \(pending.targetTitle). They're out of \(source) but still in your library."
            strip = PhotoStrip(assetIDs: pending.pick.ids)
            // "Those" are in the new album now.
            state.setSelection(PhotoPick(ids: pending.pick.ids, description: Self.describe(pickWithoutSource: pending.pick),
                                         sourceAlbumID: albumID.isEmpty ? nil : albumID, sourceTitle: pending.targetTitle))
        } else {
            text = "Added \(pending.pick.description) to \(pending.targetTitle)."
            strip = PhotoStrip(assetIDs: pending.pick.ids)
            state.setSelection(pending.pick)
        }
        return PhotoOutput(text: text, spoken: text, strip: strip, undo: token)
    }

    /// "Saving the picture", "Moving the photos".
    private static func doing(_ pending: PendingPhotoChange) -> String {
        if !pending.pictures.isEmpty {
            return pending.pictures.count == 1 ? "Saving the picture" : "Saving the pictures"
        }
        return pending.isMove ? "Moving the photos" : "Adding the photos"
    }

    /// Photos did not answer the change block within its limit. The library is read back: a change
    /// already there is reported as done. One not there yet may still be in flight - a block cannot
    /// be stopped - so the reply says so, and the line Photos' late answer posts says which it was.
    /// It never claims "nothing was saved" before Photos has answered, so a retry cannot make a
    /// second copy of a picture that was saved after all.
    private func unanswered(_ pending: PendingPhotoChange) -> PhotoOutput {
        let doing = Self.doing(pending)
        let strip = pending.pictures.isEmpty ? PhotoStrip(assetIDs: pending.pick.ids) : PhotoStrip(pictures: pending.pictures)
        if landed(pending) {
            let text = "\(doing) took a long time, but Photos shows it finished: they're in \(pending.targetTitle). Undo isn't offered for this one; you can change it in the Photos app."
            return PhotoOutput(text: text, spoken: "\(doing) took a long time, but it finished.", strip: strip)
        }
        let text = "\(doing) is taking too long: Photos hasn't answered and nothing is in \(pending.targetTitle) yet. I'll say here whether it was done when Photos answers - please don't try again until then."
        return PhotoOutput(text: text, spoken: "\(doing) is taking too long. I'll say here when Photos answers.", strip: strip)
    }

    /// Whether the change is in the library now, read back after a change block that did not
    /// answer: the album it makes exists, the photos it adds are there, or the album grew.
    private func landed(_ pending: PendingPhotoChange) -> Bool {
        guard let albums = try? store.albums() else { return false }
        let target = pending.createsAlbum
            ? Self.album(named: pending.targetTitle, in: albums)
            : albums.first(where: { $0.id == pending.change.addTo })
        guard let target else { return false }
        if pending.createsAlbum { return true }
        if !pending.newlyAdded.isEmpty {
            let present = (try? store.members(of: target.id, among: pending.newlyAdded)) ?? []
            return present.count == pending.newlyAdded.count
        }
        if !pending.change.newImages.isEmpty, let before = pending.targetCountBefore {
            return target.count > before
        }
        if pending.isMove, let source = pending.change.removeFrom {
            return ((try? store.members(of: source, among: pending.change.remove)) ?? [""]).isEmpty
        }
        return false
    }

    /// The owner tapped Cancel. Nil when the id is not a photo change.
    func cancel(_ id: UUID) -> String? {
        guard state.takePending(id) != nil else { return nil }
        return "Cancelled. Nothing was changed in Photos."
    }

    /// Undo reverses an add or move Friday made, by its album and photo identifiers, in one change
    /// block. Photos Friday saved from the chat stay in the library.
    func undo(_ token: UUID) async -> String {
        guard let undo = state.takeUndo(token) else { return "That was already undone." }
        switch undo.kind {
        case .madeAlbum(let albumID, let title):
            do {
                let album = try store.albums().first { $0.id == albumID }
                guard let album else { return "\(title) is no longer in Photos, so nothing was changed." }
                guard album.count == 0 else {
                    return "\(title) has photos in it now, so I left it. Removing an album never deletes its photos; you can remove it in the Photos app."
                }
                _ = try await applyWithin(PhotoChange(deleteAlbum: albumID)) { outcome in
                    Self.lateLine(outcome, done: "the Undo finished - the album \(title) is gone again.",
                                  failed: "the Undo did not happen, so \(title) is still there")
                }
            } catch let error where WaitError.isStop(error) {
                let gone = !((try? store.albums()) ?? []).contains(where: { $0.id == albumID })
                return gone
                    ? "Undo took a long time, but Photos shows it finished: the album \(title) is gone again."
                    : "Undo is taking too long: Photos hasn't answered and \(title) is still there for now. I'll say here whether it was undone when Photos answers."
            } catch {
                return "I couldn't undo that (\(error.localizedDescription)). \(title) is still there."
            }
            return "Undone: the album \(title) is gone again."

        case .sorted(let albumID, let title, let added, let restoreTo, let restoreTitle, let restore, let madeAlbum, let newPhotos):
            var change = PhotoChange()
            var albumGone = false
            do {
                // An album Friday made for these photos alone goes again; otherwise the photos it
                // added are taken out of it.
                let count = try store.albums().first { $0.id == albumID }?.count
                if madeAlbum, let count, count <= added.count {
                    change.deleteAlbum = albumID
                    albumGone = true
                } else if count != nil {
                    change.removeFrom = albumID
                    change.remove = added
                }
                if let restoreTo {
                    change.addTo = restoreTo
                    change.add = restore
                }
                guard change != PhotoChange() else {
                    return "\(title) is no longer in Photos, so nothing was changed."
                }
                _ = try await applyWithin(change) { outcome in
                    Self.lateLine(outcome, done: "the Undo finished - the photos are out of \(title).",
                                  failed: "the Undo did not happen, so the photos are still in \(title)")
                }
            } catch let error where WaitError.isStop(error) {
                // Read back: the photos Friday added are out of the album (or the album is gone).
                let albums = (try? store.albums()) ?? []
                let stillThere = albums.contains(where: { $0.id == albumID })
                    && !((try? store.members(of: albumID, among: added)) ?? []).isEmpty
                return stillThere
                    ? "Undo is taking too long: Photos hasn't answered and the photos are still in \(title) for now. I'll say here whether it was undone when Photos answers."
                    : "Undo took a long time, but Photos shows it finished: the photos are out of \(title)."
            } catch {
                return "I couldn't undo that (\(error.localizedDescription)). Nothing was changed."
            }
            let photosWere = added.count == 1 ? "the photo was" : "the \(added.count) photos were"
            let photosAre = restore.count == 1 ? "the photo is" : "the \(restore.count) photos are"
            var text: String
            switch (albumGone, restoreTitle) {
            case (true, let restoreTitle?):
                text = "Undone: \(photosAre) back in \(restoreTitle), and the album \(title) that Friday made is gone again."
            case (true, nil):
                text = "Undone: the album \(title) that Friday made is gone again; its photos are still in your library."
            case (false, let restoreTitle?):
                text = "Undone: \(photosWere) taken out of \(title) and put back in \(restoreTitle)."
            case (false, nil):
                text = "Undone: \(photosWere) taken out of \(title)."
            }
            if newPhotos > 0 {
                text += newPhotos == 1
                    ? " The picture Friday added to your library stays there - deleting photos is not something I do."
                    : " The \(newPhotos) pictures Friday added to your library stay there - deleting photos is not something I do."
            }
            return text
        }
    }

    // MARK: Access

    /// Nil with full access. iOS asks the first time, with the usage description as its one
    /// sentence why; limited or no access says what Friday can and cannot do, and how to change it.
    func accessProblem() async -> PhotoOutput? {
        var access = store.access()
        if access == .notDetermined {
            access = await store.requestAccess()
            if access == .notDetermined {
                // iOS's question was not answered in time.
                let text = "The Photos permission question took too long to answer, so nothing was changed. Please try again."
                return PhotoOutput(text: text, spoken: text)
            }
        }
        switch access {
        case .full:
            return nil
        case .limited:
            let text = "Friday has limited access to Photos: it sees only the photos you chose to share and none of your albums, so it can't find photos by date or kind or sort them into albums. Pictures you give it with the photo button still show in the chat. To let it sort, go to \(Self.settingsPath) and choose Full Access."
            return PhotoOutput(text: text, spoken: "Friday has only limited access to Photos, so it can't sort them into albums.")
        case .restricted:
            let text = "Photos access is restricted on this iPhone (by Screen Time or a profile), so Friday can't sort your photos."
            return PhotoOutput(text: text, spoken: text)
        case .denied, .notDetermined:
            let text = "Friday isn't allowed to use Photos. Sorting photos into albums needs full access: go to \(Self.settingsPath) and choose Full Access."
            return PhotoOutput(text: text, spoken: "Friday isn't allowed to use Photos.")
        }
    }

    // MARK: Text

    /// The album with this title, ignoring case.
    static func album(named name: String, in albums: [PhotoAlbum]) -> PhotoAlbum? {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        return albums.first { $0.title.compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    private static func noAlbum(_ name: String, albums: [PhotoAlbum]) -> String {
        var text = "You have no album called \(name)."
        if !albums.isEmpty, albums.count <= 8 {
            text += " Your albums: " + albums.map(\.title).joined(separator: ", ") + "."
        }
        return text
    }

    private static func unreadable(_ error: Error) -> String {
        "I couldn't read your photos (\(error.localizedDescription))."
    }
}
