import NookshawKit
import Foundation

/// What a meeting's prep search found (`Engine.prepSearch`).
nonisolated enum PrepOutcome: Sendable {
    /// No folders chosen (`noFolders`), or the first pass hasn't made any file searchable yet.
    case notReady(noFolders: Bool)
    /// Best first. `meaning`: one embedding of the text went into it (false: keyword matches only, the query encoder
    /// can't run yet). `stillIndexing`: more files may match once indexing is done.
    case found([SearchHit], meaning: Bool, stillIndexing: Bool)
}
