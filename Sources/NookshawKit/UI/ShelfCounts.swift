/// Missing files remain on the shelf but cannot be dragged out.
public struct ShelfCounts: Equatable, Sendable {
    public let headerCount: Int
    public let dragOutCount: Int
    public var header: String { "Shelf · \(headerCount)" }
    public var dragOutTitle: String { "Drag All \(dragOutCount) Out" }

    public init(total: Int, missing: Int) {
        headerCount = max(0, total)
        dragOutCount = headerCount - min(headerCount, max(0, missing))
    }
}
