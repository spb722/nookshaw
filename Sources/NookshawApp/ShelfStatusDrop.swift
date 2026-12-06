import AppKit

/// Dropping on the menubar icon adds to the shelf and shows it. A clear view over the icon takes the drop: drag
/// destinations are found by their registered types, not by `hitTest`, so it answers nil there and every click,
/// the tooltip and the icon's redraws still go to the button underneath.
final class ShelfStatusDropView: ShelfDropView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Lays the view over `button`, highlighting it while a drop hovers.
    static func attach(to button: NSStatusBarButton, shelf: ShelfController) {
        let view = ShelfStatusDropView(onDrop: { [weak shelf] drops in
            shelf?.add(drops, from: "menubar drop", showing: true)
        })
        view.onHover = { [weak button] on in button?.highlight(on) }
        view.frame = button.bounds
        view.autoresizingMask = [.width, .height]
        button.addSubview(view)
    }
}
