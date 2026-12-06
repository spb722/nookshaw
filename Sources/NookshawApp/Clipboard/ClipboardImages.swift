import NookshawKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Copied pictures, made ready for `ClipStore.insert(image:)` off the main thread: PNG as it came, anything else
/// (screenshots copy as TIFF) converted to PNG, a 256-pixel thumbnail, and the size the store's limits check.
nonisolated enum ClipboardImages {
    static let thumbnailSide = 256

    enum Prepared {
        case ready(ClipImage)
        /// Over the byte or pixel limit: never decoded, nothing written.
        case tooLarge
        case unreadable
    }

    static func prepare(_ data: Data, type: String, limits: ClipLimits) -> Prepared {
        guard data.count <= limits.imageBytes else { return .tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return .unreadable }
        guard Int64(width) * Int64(height) <= limits.imagePixels else { return .tooLarge }
        let png: Data
        if type == ClipType.png {
            png = data
        } else {
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let encoded = encode(image) else {
                return .unreadable
            }
            png = encoded
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: thumbnailSide]
        let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).flatMap(encode)
        return .ready(ClipImage(pngData: png, thumbnailData: thumbnail, sourceByteCount: data.count, width: width,
                                height: height))
    }

    static func encode(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
