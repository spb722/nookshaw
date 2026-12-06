import AppKit
import NookshawKit

extension ClipboardController {
    /// An item's Add to Shelf (`extraActions`): its text, link, picture or files, as a drop would bring them.
    func shelfItems(_ clip: ClipRecord) -> [NSMenuItem] {
        let item = ActionMenuItem("Add to Shelf") { [weak self] in self?.addToShelf(clip) }
        item.isEnabled = !Self.isMissing(clip)
        return [item]
    }

    func addToShelf(_ clip: ClipRecord) {
        let drops = Self.shelfDrops(clip)
        guard !drops.isEmpty else {
            let why = switch clip.kind {
            case .image: "The picture is gone"
            case .files: "The file is gone"
            case .text, .link: "Nothing to add"
            }
            return flash(why)
        }
        app.shelf.add(drops, from: "clipboard \(clip.kind.rawValue)") { [weak self] _ in self?.flash("Added to Shelf") }
    }

    /// What the shelf gets for an item. A picture goes through the shelf's own pasteboard reading (`ShelfDrop.read`),
    /// so it lands as PNG whatever it was saved as (the history saves PNG; TIFF is converted on the shelf's queue). Only files
    /// that are still there.
    static func shelfDrops(_ clip: ClipRecord) -> [ShelfDrop] {
        switch clip.kind {
        case .text:
            guard let text = clip.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
            return [.text(text)]
        case .link:
            return clip.url.map { [.link($0)] } ?? []
        case .files:
            return existingFiles(clip).map(ShelfDrop.file)
        case .image:
            guard let path = clip.imagePath, let data = FileManager.default.contents(atPath: path) else { return [] }
            let item = NSPasteboardItem()
            let png = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
            guard let bytes = png ? data : NSImage(data: data)?.tiffRepresentation else { return [] }
            item.setData(bytes, forType: png ? .png : .tiff)
            return ShelfDrop.read(item).map { [$0] } ?? []
        }
    }
}
