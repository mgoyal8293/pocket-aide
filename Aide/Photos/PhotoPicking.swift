import PhotosUI
import SwiftUI
import UIKit

/// Reads what the owner picked with the chat's photo button (the system photo picker, which
/// needs no Photos permission to pick). A picture already in his library keeps its identifier, so
/// saving it to an album adds that photo instead of a copy; its data is read too, for a picture
/// that has no identifier and for its thumbnail.
enum PhotoPicking {
    /// The longest side of a thumbnail, in pixels.
    static let thumbnailSide: CGFloat = 216

    static func pictures(from items: [PhotosPickerItem]) async -> [DroppedPicture] {
        var pictures: [DroppedPicture] = []
        for item in items {
            let data = try? await item.loadTransferable(type: Data.self)
            guard item.itemIdentifier != nil || data != nil else { continue }
            pictures.append(DroppedPicture(assetID: item.itemIdentifier, data: data, thumbnail: thumbnail(data)))
        }
        return pictures
    }

    /// A picture pasted from the clipboard: it has no library identifier, so its data is kept.
    static func picture(from image: UIImage) -> DroppedPicture? {
        guard let data = image.pngData() ?? image.jpegData(compressionQuality: 0.9) else { return nil }
        return DroppedPicture(assetID: nil, data: data, thumbnail: thumbnail(data))
    }

    private static func thumbnail(_ data: Data?) -> Data? {
        guard let data, let image = UIImage(data: data) else { return nil }
        let longest = max(image.size.width, image.size.height, 1)
        let scale = min(1, thumbnailSide / longest)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return (image.preparingThumbnail(of: size) ?? image).jpegData(compressionQuality: 0.7)
    }
}
