import Foundation

/// Files are references; only text and images own a file in the shelf's drops directory.
public struct ShelfItem: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case file, text, image, link
    }

    public let id: UUID
    public let kind: Kind
    public let addedAt: Date
    public internal(set) var path: String?
    public internal(set) var bookmark: Data?
    public let storedFileName: String?
    public let linkURL: String?
    public let contentHash: String?
    public internal(set) var isMissing: Bool

    init(id: UUID = UUID(), kind: Kind, addedAt: Date, path: String? = nil, bookmark: Data? = nil,
         storedFileName: String? = nil, linkURL: String? = nil, contentHash: String? = nil,
         isMissing: Bool = false) {
        self.id = id
        self.kind = kind
        self.addedAt = addedAt
        self.path = path
        self.bookmark = bookmark
        self.storedFileName = storedFileName
        self.linkURL = linkURL
        self.contentHash = contentHash
        self.isMissing = isMissing
    }
}
