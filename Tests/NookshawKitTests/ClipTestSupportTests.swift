import Foundation
@testable import NookshawKit

final class FakePasteboard {
    var types: [String]
    var payloads: [String: Data]
    var files: [URL]
    private(set) var reads = 0

    init(_ strings: [String: String] = [:], data: [String: Data] = [:], files: [URL] = [], markers: [String] = []) {
        payloads = strings.mapValues { Data($0.utf8) }.merging(data) { _, new in new }
        types = Array(payloads.keys) + markers
        self.files = files
        if !files.isEmpty { types.append(ClipType.fileURL) }
    }

    var snapshot: ClipboardSnapshot {
        ClipboardSnapshot(types: types, dataReader: { type in
            self.reads += 1
            return self.payloads[type]
        }, fileURLs: {
            self.reads += 1
            return self.files
        })
    }

    func recordableContent(source: String? = nil, excluded: Set<String> = ClipPrivacy.defaultExcludedBundleIDs) -> ClipContent? {
        let snapshot = snapshot
        guard ClipPrivacy.shouldRecord(types: snapshot.types, sourceBundleID: source, excluded: excluded) else { return nil }
        return ClipClassifier.classify(snapshot)
    }
}

final class ClipTestContext {
    let folder: URL
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var logs: [String] = []

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("NookshawClipTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func store(limits: ClipLimits = ClipLimits()) throws -> ClipStore {
        try ClipStore(directory: folder.appendingPathComponent("Clipboard.noindex"), limits: limits,
                      clock: { self.now }, logger: { self.logs.append($0) })
    }

    func advance(days: Double = 0, seconds: Double = 0) {
        now = now.addingTimeInterval(days * 86_400 + seconds)
    }
}

func clipImage(_ value: String = "PNG fixture", thumbnail: String? = "thumb", sourceBytes: Int? = nil,
               width: Int = 2, height: Int = 2) -> ClipImage {
    ClipImage(pngData: Data(value.utf8), thumbnailData: thumbnail.map { Data($0.utf8) },
              sourceByteCount: sourceBytes ?? value.utf8.count, width: width, height: height)
}
