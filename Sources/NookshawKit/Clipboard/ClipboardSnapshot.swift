import Foundation

public enum ClipKind: String, Codable, Sendable {
    case text, image, files, link
}

/// Type names shared with the app adapter, without importing AppKit.
public enum ClipType {
    public static let text = "public.utf8-plain-text"
    public static let url = "public.url"
    public static let fileURL = "public.file-url"
    public static let png = "public.png"
    public static let tiff = "public.tiff"
}

/// Read the type list first, apply ClipPrivacy, and only then classify. Readers are lazy so an excluded copy's
/// contents never need to cross the pasteboard boundary. The app adapter must read all file pasteboard items.
public struct ClipboardSnapshot {
    public let types: [String]
    private let reader: (String) -> Data?
    private let filesReader: (() -> [URL])?

    public init(types: [String], dataReader: @escaping (String) -> Data?,
                fileURLs: (() -> [URL])? = nil) {
        self.types = types
        reader = dataReader
        filesReader = fileURLs
    }

    public func data(forType type: String) -> Data? {
        types.contains(type) ? reader(type) : nil
    }

    public func string(forType type: String) -> String? {
        data(forType: type).flatMap { String(data: $0, encoding: .utf8) }
    }

    public func fileURLs() -> [URL] {
        guard types.contains(ClipType.fileURL) else { return [] }
        if let filesReader { return filesReader().filter(\.isFileURL) }
        guard let string = string(forType: ClipType.fileURL),
              let url = URL(string: string), url.isFileURL else { return [] }
        return [url]
    }
}

/// An image here is still source data. The app prepares its PNG, thumbnail and dimensions off the main thread
/// before calling ClipStore.insert(image:). The core never decodes an image or reads a referenced user file.
public enum ClipContent: Equatable, Sendable {
    case text(String)
    case link(URL)
    case files([URL])
    case image(data: Data, type: String)

    public var kind: ClipKind {
        switch self {
        case .text: .text
        case .link: .link
        case .files: .files
        case .image: .image
        }
    }
}

public enum ClipClassifier {
    public static func classify(_ snapshot: ClipboardSnapshot) -> ClipContent? {
        let files = snapshot.fileURLs()
        if !files.isEmpty { return .files(files) }
        for type in [ClipType.png, ClipType.tiff] {
            if let data = snapshot.data(forType: type), !data.isEmpty { return .image(data: data, type: type) }
        }
        if let string = snapshot.string(forType: ClipType.url), let url = singleURL(string, webOnly: false) {
            return .link(url)
        }
        guard let text = snapshot.string(forType: ClipType.text), !text.isEmpty else { return nil }
        if let url = singleURL(text, webOnly: true) { return .link(url) }
        return .text(text)
    }

    private static func singleURL(_ string: String, webOnly: Bool) -> URL? {
        let value = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains),
              let url = URL(string: value), let scheme = url.scheme?.lowercased() else { return nil }
        if webOnly && !["http", "https", "mailto"].contains(scheme) { return nil }
        if ["http", "https"].contains(scheme), url.host?.isEmpty != false { return nil }
        if scheme == "mailto", value.dropFirst("mailto:".count).isEmpty { return nil }
        return url
    }
}
