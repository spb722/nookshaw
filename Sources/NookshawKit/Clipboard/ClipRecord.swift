import Foundation

public enum ClipWorkState: String, Codable, Sendable {
    case pending, done, skipped
}

public enum ClipRetention: Int, CaseIterable, Codable, Sendable {
    case forever = 0, oneDay = 1, sevenDays = 7, thirtyDays = 30, ninetyDays = 90
    public static let `default`: ClipRetention = .sevenDays
}

public struct ClipLimits: Sendable {
    public var textBytes: Int
    public var imageBytes: Int
    public var imagePixels: Int64
    public var ocrPixels: Int64
    public var storageBytes: Int64

    public init(textBytes: Int = 1 << 20, imageBytes: Int = 25 << 20, imagePixels: Int64 = 50_000_000,
                ocrPixels: Int64 = 20_000_000, storageBytes: Int64 = 1 << 30) {
        self.textBytes = max(0, textBytes)
        self.imageBytes = max(0, imageBytes)
        self.imagePixels = max(0, imagePixels)
        self.ocrPixels = max(0, ocrPixels)
        self.storageBytes = max(0, storageBytes)
    }
}

/// Prepared by the app's image converter. Source byte count is checked separately because a large TIFF can
/// compress to a small PNG. Dimensions are required so the pixel limit cannot be bypassed by omitting metadata.
public struct ClipImage: Sendable {
    public let pngData: Data
    public let thumbnailData: Data?
    public let sourceByteCount: Int
    public let width: Int
    public let height: Int

    public init(pngData: Data, thumbnailData: Data? = nil, sourceByteCount: Int, width: Int, height: Int) {
        self.pngData = pngData
        self.thumbnailData = thumbnailData
        self.sourceByteCount = sourceByteCount
        self.width = width
        self.height = height
    }
}

public struct ClipRecord: Identifiable, Sendable {
    public let id: Int64
    public let kind: ClipKind
    public let hash: String
    public let text: String?
    public let url: URL?
    public let files: [URL]
    public let imagePath: String?
    public let thumbnailPath: String?
    public let bytes: Int64
    public let sourceBundleID: String?
    public let sourceName: String?
    public let firstCopied: Date
    public let lastCopied: Date
    public let copyCount: Int
    public let pinned: Bool
    public let ocrState: ClipWorkState
    public let embedState: ClipWorkState
    public let ocrText: String?

    public var embeddingText: String {
        [text, url?.absoluteString, files.isEmpty ? nil : files.map(\.lastPathComponent).joined(separator: "\n"),
         ocrText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

public struct ClipSearchResult: Sendable {
    public let clip: ClipRecord
    public let score: Float
}
