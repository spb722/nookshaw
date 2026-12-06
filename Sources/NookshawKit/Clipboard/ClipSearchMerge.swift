import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

extension ClipStore {
    /// The length of the vectors `setVector` and `cosineSearch` take: the text model's.
    public static var vectorDimension: Int { Vectors.dimension }

    /// Items with meaning data: until there are some, a search needn't start the text model.
    public func vectorCount() throws -> Int {
        var count = 0
        try db.query("SELECT count(*) FROM clip_vectors") { count = Int($0.int(0)) }
        return count
    }
}

/// The clipboard window's results: keyword matches first, in their order, then the items only meaning found. A
/// meaning match must be close to the best one and above a floor, so a query with no real match adds nothing.
public enum ClipSearchMerge {
    public static let minScore: Float = 0.3
    public static let withinBest: Float = 0.12

    public static func merge(keyword: [ClipRecord], meaning: [ClipSearchResult], limit: Int = 100,
                             minScore: Float = minScore, withinBest: Float = withinBest) -> [ClipRecord] {
        var seen = Set(keyword.map(\.id))
        var merged = Array(keyword.prefix(limit))
        guard let best = meaning.map(\.score).max() else { return merged }
        for result in meaning where merged.count < limit {
            guard result.score >= minScore, result.score >= best - withinBest,
                  seen.insert(result.clip.id).inserted else { continue }
            merged.append(result.clip)
        }
        return merged
    }
}

/// What `nook clip-ocr` reads from one copied image, and why it may not have (one JSON line each).
public struct ClipOCRResult: Codable, Equatable, Sendable {
    public let path: String
    public let text: String?
    /// "size" (over the pixel limit), "unreadable", or "unavailable" (no text recognition on this system).
    public let skipped: String?

    public init(path: String, text: String? = nil, skipped: String? = nil) {
        self.path = path
        self.text = text
        self.skipped = skipped
    }
}

/// Text recognition for copied images, run by the one-shot `nook clip-ocr` helper so Vision's cache leaves with it.
public enum ClipOCR {
    public static func read(_ url: URL, maxPixels: Int64 = ClipLimits().ocrPixels) -> ClipOCRResult {
        guard OCR.isAvailable else { return ClipOCRResult(path: url.path, skipped: "unavailable") }
        guard let pixels = pixelCount(url) else { return ClipOCRResult(path: url.path, skipped: "unreadable") }
        guard pixels <= maxPixels else { return ClipOCRResult(path: url.path, skipped: "size") }
        return ClipOCRResult(path: url.path, text: OCR.text(ofImageAt: url))
    }

    /// Width × height from the file's header, without decoding it.
    private static func pixelCount(_ url: URL) -> Int64? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return Int64(width) * Int64(height)
        #else
        return nil
        #endif
    }
}
