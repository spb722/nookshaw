import AppKit
import QuickLookThumbnailing

/// Result thumbnails from Quick Look (the system caches them across apps). Rows ask only when SwiftUI creates them,
/// so only visible rows cost anything, and the cache is dropped when the panel closes to keep the idle app small.
///
/// A document with no picture gets a text tile instead (`TextTile`), from text the index already has: the passage that
/// matched, else the excerpt search returned. Nothing is extracted from the file to draw it.
final class Thumbnails {
    static let shared = Thumbnails()
    private let cache = NSCache<NSString, NSImage>()
    /// By segment: the same file matches by a different passage in another query.
    private var excerpts: [Int64: String] = [:]
    private var inFlight = 0
    private var waiters: [() -> Void] = []

    /// Keyed by size too: the panel's 44 pt rows and the main window's grid ask for different ones.
    func cached(_ url: URL, side: CGFloat) -> NSImage? {
        cache.object(forKey: "\(Int(side)) \(url.path)" as NSString)
    }

    func load(_ url: URL, side: CGFloat, scale: CGFloat) async -> NSImage? {
        if let image = cached(url, side: side) { return image }
        inFlight += 1
        defer {
            inFlight -= 1
            if inFlight == 0 { notifyIdle() }
        }
        guard let cgImage = await Self.generate(url, side: side, scale: scale) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: CGFloat(cgImage.width) / scale,
                                                           height: CGFloat(cgImage.height) / scale))
        cache.setObject(image, forKey: "\(Int(side)) \(url.path)" as NSString)
        return image
    }

    /// Nonisolated: Quick Look calls back on its own queue, and a closure made on the main actor would assert there.
    private nonisolated static func generate(_ url: URL, side: CGFloat, scale: CGFloat) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: scale,
                                                   representationTypes: .thumbnail)
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.cgImage)
            }
        }
    }

    /// A text tile's text, if it's been looked up ("" when the index has none).
    func cachedExcerpt(_ row: ResultRow) -> String? {
        excerpts[row.segmentID]
    }

    func excerpt(_ row: ResultRow) async -> String {
        if let text = cachedExcerpt(row) { return text }
        inFlight += 1
        defer {
            inFlight -= 1
            if inFlight == 0 { notifyIdle() }
        }
        let passage = await Previews.shared.passage(row.segmentID, row.kind == .code)
        let found = row.excerpt?.replacingOccurrences(of: "«", with: "").replacingOccurrences(of: "»", with: "")
        let text = [passage, found].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        excerpts[row.segmentID] = text
        return text
    }

    func clear() {
        cache.removeAllObjects()
        excerpts.removeAll()
    }

    /// Runs `body` once no thumbnail is loading (or after `timeout`), for debug snapshots.
    func whenIdle(timeout: TimeInterval, _ body: @escaping () -> Void) {
        var done = false
        let once = {
            guard !done else { return }
            done = true
            body()
        }
        if inFlight == 0 {
            // Give rows that just appeared a moment to ask for theirs.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return once() }
                if self.inFlight == 0 { once() } else { self.waiters.append(once) }
            }
        } else {
            waiters.append(once)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { once() }
    }

    private func notifyIdle() {
        let pending = waiters
        waiters = []
        pending.forEach { $0() }
    }
}
