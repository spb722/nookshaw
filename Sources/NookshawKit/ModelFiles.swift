#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation

/// The EmbeddingGemma 2 files the app runs: ggml-org's Q8_0 GGUF conversion at one pinned revision of the repo (made
/// from google/embeddinggemma-2 at 914f7f8, the weights the mlx-vlm reference runs). Never the F16 files: the model's
/// activations overflow float16.
///
/// The app downloads them on first launch (`ModelDownload`) and the helper loads them (`LlamaModels`); this is what
/// both agree on.
public enum ModelFiles {
    public static let repository = "ggml-org/embeddinggemma-2-GGUF"
    public static let revision = "bfcd298762cc34d0357ece5ebdd31791a3a374d8"

    public struct File: Sendable, Equatable {
        public let name: String
        public let bytes: Int64
        public let sha256: String
        /// The Hugging Face repo and revision it comes from (the embedding model's unless said otherwise).
        public let repository: String
        public let revision: String

        public init(name: String, bytes: Int64, sha256: String, repository: String = ModelFiles.repository,
                    revision: String = ModelFiles.revision) {
            self.name = name
            self.bytes = bytes
            self.sha256 = sha256
            self.repository = repository
            self.revision = revision
        }

        /// Hugging Face's address for this file at the pinned revision (it redirects to a CDN that takes HTTP ranges).
        public var url: URL {
            URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(name)")!
        }
    }

    /// One model the app can download: its files at one pinned revision, and what Settings calls it. The embedding
    /// model downloads on first launch; the AI model (`ai`) only when its Download button is pressed.
    public struct Pinned: Sendable, Equatable {
        /// "embedding" or "ai": log lines and debug hooks name it by this.
        public let id: String
        /// What Settings shows, e.g. "EmbeddingGemma 2".
        public let name: String
        /// In download order.
        public let files: [File]
        /// Its entry holds made-up values (as the AI model's did before evaluation chose it): nothing downloads it.
        public let isPlaceholder: Bool

        public init(id: String, name: String, files: [File], isPlaceholder: Bool = false) {
            self.id = id
            self.name = name
            self.files = files
            self.isPlaceholder = isPlaceholder
        }

        public var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

        /// The files that aren't in `folder` yet (only verified files get their final name).
        public func missing(in folder: URL) -> [File] {
            files.filter { !FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.name).path) }
        }

        public func isInstalled(in folder: URL) -> Bool { missing(in: folder).isEmpty }

        /// Deletes this model's files from `folder`, finished or half downloaded, and nothing else there.
        public func remove(from folder: URL) throws {
            for file in files {
                for name in [file.name, file.name + ".partial"] {
                    let url = folder.appendingPathComponent(name)
                    if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                }
            }
        }
    }

    /// The text model (310 MB): all that queries need.
    public static let text = File(name: "embeddinggemma-2-Q8_0.gguf", bytes: 309_855_456,
                                  sha256: "2188ac1deca4b77dffefd603c2776a9d76d9d74ec01841392982ebb840b09135")
    /// The image and audio encoders (555 MB).
    public static let media = File(name: "mmproj-embeddinggemma-2-Q8_0.gguf", bytes: 554_821_024,
                                   sha256: "c4a8a52691ecef40618438928bdf9e68379b854e24166f292592353db0aab64f")
    /// In download order.
    public static let all = [text, media]
    public static let totalBytes = all.reduce(0) { $0 + $1.bytes }

    /// The search model, as a `Pinned` entry.
    public static let embedding = Pinned(id: "embedding", name: "EmbeddingGemma 2", files: all)

    // The AI model (add-on-demand-ai): Qwen3-4B-Instruct-2507 in Q4_K_M, chosen by the evaluation in task 2.2 (scores
    // in that change's design.md). Qwen publishes no GGUF of the 2507 release itself, so this is unsloth's conversion
    // (Apache-2.0, like the weights) at one pinned commit; it loads on llama.cpp b11461.
    public static let aiRepository = "unsloth/Qwen3-4B-Instruct-2507-GGUF"
    public static let aiRevision = "a06e946bb6b655725eafa393f4a9745d460374c9"
    public static let aiFile = File(name: "Qwen3-4B-Instruct-2507-Q4_K_M.gguf", bytes: 2_497_281_120,
                                    sha256: "3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597",
                                    repository: aiRepository, revision: aiRevision)
    /// The local model of the AI actions (2.5 GB), downloaded only when the user asks.
    public static let ai = Pinned(id: "ai", name: "Qwen3 4B Instruct", files: [aiFile])

    /// Where the app keeps them (`AppPaths`).
    public static let installed = AppPaths.applicationSupport.appendingPathComponent("Models")

    /// The pinned revision's folder in the Hugging Face cache (`hf download` puts the files there): `$HF_HUB_CACHE`,
    /// `$HF_HOME/hub`, or `~/.cache/huggingface/hub`.
    public static var huggingFaceSnapshot: URL {
        huggingFaceSnapshot(repository: repository, revision: revision)
    }

    /// The same for any pinned repo and revision.
    public static func huggingFaceSnapshot(repository: String, revision: String) -> URL {
        let environment = ProcessInfo.processInfo.environment
        let hub = environment["HF_HUB_CACHE"].map { URL(fileURLWithPath: $0) }
            ?? environment["HF_HOME"].map { URL(fileURLWithPath: $0).appendingPathComponent("hub") }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub")
        return hub.appendingPathComponent("models--\(repository.replacingOccurrences(of: "/", with: "--"))/snapshots/\(revision)")
    }

    /// `file` in the Hugging Face cache, when it's there at the right size (its checksum is for the caller to check).
    public static func cachedCopy(of file: File) -> URL? {
        let url = huggingFaceSnapshot(repository: file.repository, revision: file.revision)
            .appendingPathComponent(file.name).resolvingSymlinksInPath()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        return size == file.bytes ? url : nil
    }

    /// The files that aren't in `folder` yet. Only verified files get their final name, so being there is enough.
    public static func missing(in folder: URL) -> [File] {
        all.filter { !FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.name).path) }
    }

    /// Gives a downloaded (or copied) `partial` its real name in `folder` when it has `file`'s exact size and SHA-256,
    /// so a file under its real name is always whole; otherwise deletes it. True when it was installed.
    @discardableResult
    public static func install(_ partial: URL, as file: File, in folder: URL) -> Bool {
        let size = FileFetcher.size(of: partial)
        let good = size == file.bytes && (try? sha256(of: partial)) == file.sha256
        if good {
            let destination = folder.appendingPathComponent(file.name)
            try? FileManager.default.removeItem(at: destination)
            return (try? FileManager.default.moveItem(at: partial, to: destination)) != nil
        }
        try? FileManager.default.removeItem(at: partial)
        return false
    }

    /// The SHA-256 of a file as lowercase hex, read in 8 MB pieces (a 555 MB file takes about half a second).
    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let done = try autoreleasepool { () -> Bool in
                guard let data = try handle.read(upToCount: 8 << 20), !data.isEmpty else { return true }
                hasher.update(data: data)
                return false
            }
            if done { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
