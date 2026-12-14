import Foundation
import Photos
import UIKit

/// The owner's photo library, through PhotoKit. Every command's change is one `performChanges`
/// block, so iOS shows one alert for it, not one per photo. Nothing here deletes a photo.
final class PhotoKitStore: PhotoStore, @unchecked Sendable {
    func access() -> PhotoAccess {
        Self.access(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    static func access(_ status: PHAuthorizationStatus) -> PhotoAccess {
        switch status {
        case .authorized: return .full
        case .limited: return .limited
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        @unknown default: return .denied
        }
    }

    func requestAccess() async -> PhotoAccess {
        guard access() == .notDetermined else { return access() }
        return Self.access(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    func albums() throws -> [PhotoAlbum] {
        guard access() == .full else { throw PhotoStoreError.noAccess }
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        var found: [PhotoAlbum] = []
        result.enumerateObjects { collection, _, _ in
            found.append(PhotoAlbum(id: collection.localIdentifier,
                                    title: collection.localizedTitle ?? "Untitled",
                                    count: PHAsset.fetchAssets(in: collection, options: nil).count))
        }
        return found
    }

    func assets(_ query: PhotoQuery) throws -> [PhotoAsset] {
        guard access() == .full else { throw PhotoStoreError.noAccess }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var predicates: [NSPredicate] = []
        if let from = query.from {
            predicates.append(NSPredicate(format: "creationDate >= %@", from as NSDate))
        }
        if let to = query.to {
            predicates.append(NSPredicate(format: "creationDate < %@", to as NSDate))
        }
        switch query.kind {
        case .screenshot:
            predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue))
            predicates.append(NSPredicate(format: "(mediaSubtypes & %d) != 0", Int(PHAssetMediaSubtype.photoScreenshot.rawValue)))
        case .video:
            predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue))
        case .selfie, nil:
            break
        }
        if !predicates.isEmpty {
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        }

        let album = try query.albumID.map { id -> PHAssetCollection in
            guard let collection = Self.collection(id) else { throw PhotoStoreError.albumGone }
            return collection
        }
        let selfies: PHAssetCollection? = query.kind == .selfie
            ? PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumSelfPortraits, options: nil).firstObject
            : nil
        if query.kind == .selfie && selfies == nil {
            return []
        }

        let result: PHFetchResult<PHAsset>
        var keep: Set<String>?
        switch (album, selfies) {
        case (let album?, let selfies?):
            // Selfies in an album: the album's photos that are also in the Selfies smart album.
            result = PHAsset.fetchAssets(in: album, options: options)
            keep = Self.ids(PHAsset.fetchAssets(in: selfies, options: nil))
        case (let album?, nil):
            options.fetchLimit = query.limit ?? 0
            result = PHAsset.fetchAssets(in: album, options: options)
        case (nil, let selfies?):
            options.fetchLimit = query.limit ?? 0
            result = PHAsset.fetchAssets(in: selfies, options: options)
        case (nil, nil):
            options.fetchLimit = query.limit ?? 0
            result = PHAsset.fetchAssets(with: options)
        }
        var found: [PhotoAsset] = []
        result.enumerateObjects { asset, _, stop in
            if let keep, !keep.contains(asset.localIdentifier) { return }
            found.append(PhotoAsset(id: asset.localIdentifier, created: asset.creationDate))
            if let limit = query.limit, found.count >= limit { stop.pointee = true }
        }
        return found
    }

    func members(of albumID: String, among ids: [String]) throws -> Set<String> {
        guard let collection = Self.collection(albumID), !ids.isEmpty else { return [] }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "localIdentifier IN %@", ids)
        return Self.ids(PHAsset.fetchAssets(in: collection, options: options))
    }

    func apply(_ change: PhotoChange) async throws -> PhotoChangeResult {
        guard access() == .full else { throw PhotoStoreError.noAccess }
        let target = try change.addTo.map { id -> PHAssetCollection in
            guard let collection = Self.collection(id) else { throw PhotoStoreError.albumGone }
            return collection
        }
        let source = try change.removeFrom.map { id -> PHAssetCollection in
            guard let collection = Self.collection(id) else { throw PhotoStoreError.albumGone }
            return collection
        }
        let doomedAlbum = try change.deleteAlbum.map { id -> PHAssetCollection in
            guard let collection = Self.collection(id) else { throw PhotoStoreError.albumGone }
            return collection
        }
        let adding = PHAsset.fetchAssets(withLocalIdentifiers: change.add, options: nil)
        let removing = PHAsset.fetchAssets(withLocalIdentifiers: change.remove, options: nil)
        let images = change.newImages
        let createTitle = change.createAlbum
        let made = MadeInBlock()

        // One block for the whole command.
        try await PHPhotoLibrary.shared().performChanges {
            var placeholders: [PHObjectPlaceholder] = []
            for data in images {
                let creation = PHAssetCreationRequest.forAsset()
                creation.addResource(with: .photo, data: data, options: nil)
                if let placeholder = creation.placeholderForCreatedAsset {
                    placeholders.append(placeholder)
                }
            }
            var albumRequest: PHAssetCollectionChangeRequest?
            if let createTitle {
                let creation = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: createTitle)
                made.albumID = creation.placeholderForCreatedAssetCollection.localIdentifier
                albumRequest = creation
            } else if let target {
                albumRequest = PHAssetCollectionChangeRequest(for: target)
                made.albumID = target.localIdentifier
            }
            if adding.count > 0 {
                albumRequest?.addAssets(adding)
            }
            if !placeholders.isEmpty {
                albumRequest?.addAssets(placeholders as NSArray)
            }
            if let source, removing.count > 0, source.canPerform(.removeContent) {
                PHAssetCollectionChangeRequest(for: source)?.removeAssets(removing)
            }
            if let doomedAlbum {
                // Removes the album itself; its photos stay in the library.
                PHAssetCollectionChangeRequest.deleteAssetCollections([doomedAlbum] as NSArray)
            }
            made.created = placeholders.map(\.localIdentifier)
        }
        return PhotoChangeResult(albumID: made.albumID, created: made.created)
    }

    func thumbnail(id: String, side: Double) async -> Data? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        // One call back, not a blurry one first.
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill, options: options
            ) { image, info in
                // Only the final image resumes, so the continuation is never resumed twice.
                if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                continuation.resume(returning: image?.jpegData(compressionQuality: 0.7))
            }
        }
    }

    private static func collection(_ id: String) -> PHAssetCollection? {
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }

    private static func ids(_ result: PHFetchResult<PHAsset>) -> Set<String> {
        var ids = Set<String>()
        result.enumerateObjects { asset, _, _ in ids.insert(asset.localIdentifier) }
        return ids
    }
}

/// What the change block made, read back once it has run.
private final class MadeInBlock: @unchecked Sendable {
    var albumID: String?
    var created: [String] = []
}
