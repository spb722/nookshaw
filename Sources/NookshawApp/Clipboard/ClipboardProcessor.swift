import NookshawKit
import Foundation

/// Image text and meaning data for clipboard items, later and in small batches, never on the copy itself. A batch runs
/// only when the power rules allow heavy work (`PowerPolicy.blocker`), no indexing batch is running, and it's worth
/// it: the text model is already running (a search just started it, so nothing extra loads), or 20 items wait, or
/// the oldest has waited 30 minutes, or the window was just opened (so its search is fresh) (`ClipBatchGate`). OCR
/// goes first, in the one-shot `nook clip-ocr` helper (Vision's memory leaves with it); then the texts are embedded
/// on the query encoder (`Engine.embedDocuments`). Without the model the items wait, and keyword search still finds
/// them. Nothing polls: a copy, the window, a power change (`AppController.powerChanged`) or a one-shot timer for a
/// known moment looks again; a batch that got nowhere waits for the next of those.
final class ClipboardProcessor {
    nonisolated static let batch = 32
    /// A picture whose text reading failed this often (the helper crashed or said nothing) is skipped, so a bad picture
    /// can't relaunch Vision again and again.
    static let ocrAttempts = 2

    private unowned let clipboard: ClipboardController
    private let power: PowerPolicy
    private var running = false
    private var again = false
    private var windowJustOpened = false
    private var timer: Timer?
    private var lastWait: String?
    private var ocrFailures: [Int64: Int] = [:]

    init(clipboard: ClipboardController, power: PowerPolicy) {
        self.clipboard = clipboard
        self.power = power
    }

    func start() {
        nudge()
    }

    /// Something new waits (a copy), or something changed: look whether a batch should run.
    func nudge() {
        guard !running else {
            again = true
            return
        }
        running = true
        Task {
            await runBatches()
            running = false
            if again {
                again = false
                nudge()
            }
        }
    }

    func windowOpened() {
        windowJustOpened = true
        nudge()
    }

    private func runBatches() async {
        let store = clipboard.store
        while true {
            guard let (pending, oldest) = await store.run({ (try $0.pendingWorkCount(), try $0.oldestPendingDate()) })
            else { return }
            setTimer(nil)
            guard pending > 0 else {
                windowJustOpened = false
                lastWait = nil
                return
            }
            let status = clipboard.app.model.status
            let indexing = switch status.activity {
            case .indexing, .finishing: true
            default: false
            }
            let decision = ClipBatchGate.decide(pending: pending, oldest: oldest, now: Date(), powerBlocker: power.blocker,
                                                indexing: indexing, encoderRunning: status.encoder == .ready,
                                                windowJustOpened: windowJustOpened)
            if case .wait(let reason, let recheck) = decision {
                if reason != lastWait { log("clipboard: \(pending) items wait for processing (\(reason))") }
                lastWait = reason
                setTimer(recheck)
                return
            }
            lastWait = nil
            windowJustOpened = false
            guard await processBatch() else { return }
        }
    }

    /// One batch: OCR for the images that need it, then vectors for what's ready. False when nothing moved on (no
    /// model, no helper), so the items wait for a later look.
    private func processBatch() async -> Bool {
        let store = clipboard.store
        var progressed = false
        if let images = await store.run({ try $0.pendingOCR(limit: Self.batch) }), !images.isEmpty {
            if clipboard.settings.ocr {
                progressed = await readText(in: images)
            } else {
                // Turned off since they were copied: they skip it, and their meaning data is the file-less rest.
                await store.run { store in for image in images { try store.skipOCR(id: image.id) } }
                progressed = true
            }
        }
        if let clips = await store.run({ try $0.pendingEmbedding(limit: Self.batch) }), !clips.isEmpty {
            let started = Date()
            if let vectors = await clipboard.embed(clips.map(\.embeddingText), false), vectors.count == clips.count {
                let pairs = zip(clips.map(\.id), vectors).map { ($0, $1) }
                await store.run { store in for (id, vector) in pairs { try store.setVector(id: id, vector: vector) } }
                log("clipboard: meaning data for \(clips.count) items in \(ms(since: started))")
                progressed = true
            } else {
                log("clipboard: meaning data waits (no text model)")
            }
        }
        return progressed
    }

    private func readText(in images: [ClipRecord]) async -> Bool {
        let paths = images.compactMap(\.imagePath)
        guard let helper = Self.helper else {
            log("clipboard: image text waits (no clip-ocr helper)")
            return false
        }
        let started = Date()
        let results: [ClipOCRResult] = await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = helper
            process.arguments = ["clip-ocr"] + paths
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return [] }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return data.split(separator: 0x0A).compactMap { try? JSONDecoder().decode(ClipOCRResult.self, from: Data($0)) }
        }.value
        guard !results.isEmpty || paths.isEmpty else {
            // Crashed or said nothing: try these again on a later look, but skip a picture after its last try.
            let given = images.filter { image in
                ocrFailures[image.id, default: 0] += 1
                return ocrFailures[image.id, default: 0] >= Self.ocrAttempts
            }.map(\.id)
            guard !given.isEmpty else {
                log("clipboard: image text waits (clip-ocr gave nothing back)")
                return false
            }
            await clipboard.store.run { store in for id in given { try store.skipOCR(id: id) } }
            for id in given { ocrFailures[id] = nil }
            log("clipboard: image text skipped for \(given.count) items "
                + "(clip-ocr gave nothing back \(Self.ocrAttempts) times)")
            return true
        }
        for image in images { ocrFailures[image.id] = nil }
        let byPath = Dictionary(results.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let work = images.map { ($0.id, $0.imagePath.flatMap { byPath[$0] }) }
        await clipboard.store.run { store in
            for (id, result) in work {
                if let text = result?.text { try store.setOCRText(id: id, text: text) } else { try store.skipOCR(id: id) }
            }
        }
        let read = results.filter { $0.text?.isEmpty == false }.count
        log("clipboard: image text for \(images.count) items (\(read) with text) in \(ms(since: started))")
        return true
    }

    /// The bundled `nook`, else the one beside the app in dev builds.
    private static var helper: URL? {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/nook")
        let dev = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("nook")
        return [bundled, dev].compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// One look at `date` (nil: none).
    private func setTimer(_ date: Date?) {
        timer?.invalidate()
        timer = nil
        guard let date else { return }
        let timer = Timer(fire: max(date, Date()), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.timer = nil
                self?.nudge()
            }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
