import AppKit
import NookshawKit
import SwiftUI

/// The redesign's tokens: color roles, corner radii, spacing and shadows. Colors come from `Palette` (NookshawKit) as
/// dynamic `NSColor`s, so a window redraws in the other appearance's values when macOS switches between light and dark.
/// Screens use the roles, never raw ramp steps, except where a component needs a tint the roles don't name.
enum Theme {
    // MARK: Colors

    /// Window and panel backgrounds: cream in light, a warm umber in dark.
    static let ground = Color(nsColor: NS.ground)
    /// Grouped rows, cards, fields and chips that sit on the ground: sand, and sand-900 in dark.
    static let surface = Color(nsColor: NS.surface)
    /// Things that float above a surface: popovers, a selected segment, the thumb of a toggle, keycaps.
    static let surfaceRaised = Color(nsColor: NS.surfaceRaised)
    /// Body text, titles and icons: ink, and the lightest sand in dark.
    static let text = Color(nsColor: NS.text)
    /// Descriptions, captions, metadata and placeholders. Still meets 4.5:1 on every surface.
    static let textSecondary = Color(nsColor: NS.textSecondary)
    /// Hairlines between rows and the outline of secondary buttons and fields (translucent ink).
    static let divider = Color(nsColor: NS.divider)
    /// Terracotta: brand moments, icons, toggles and checkboxes, the found mark. Not for body text, and not behind a
    /// label: filled buttons use `accentFill`.
    static let accent = Color(nsColor: NS.accent)
    /// Toggles, checkboxes and other label-free accent fills while pressed (the next deeper ramp step).
    static let accentPressed = Color(nsColor: NS.accentPressed)
    /// The fill of primary and destructive buttons: a deeper terracotta that keeps their `onAccent` label at 4.5:1.
    static let accentFill = Color(nsColor: NS.accentFill)
    /// `accentFill` while pressed (accent-700 in light, accent-500 in dark), its label still at 4.5:1.
    static let accentFillPressed = Color(nsColor: NS.accentFillPressed)
    /// Body-size text in terracotta (links, notes, ghost buttons): a deep step that keeps 4.5:1.
    static let accentText = Color(nsColor: NS.accentText)
    /// Labels and icons on `accentFill` and `accentFillPressed`: white in light, sand-900 in dark.
    static let onAccent = Color(nsColor: NS.onAccent)
    /// The fill behind a selected row, list item or tile: a terracotta tint in place of the system accent.
    static let selection = Color(nsColor: NS.selection)
    /// Sage for "on": a switched-on state, "local and private", a running status.
    static let on = Color(nsColor: NS.on)
    /// Sage text and icons for what was found or went well ("Matches what's on screen", "Saved").
    static let found = Color(nsColor: NS.found)
    /// Destructive actions and errors: deep terracotta rather than system red, readable as text.
    static let danger = Color(nsColor: NS.danger)
    /// The 2-point keyboard focus ring.
    static let focus = Color(nsColor: NS.focus)
    /// The empty part of a progress bar or slider, under its `accentFill` fill.
    static let track = Color(nsColor: NS.track)
    /// Sage tiles and cards (a folder's icon tile, an AI verdict, the found note in dark): sage-200 in light, sage-900
    /// in dark. Use it rather than `on` at an opacity, which comes out khaki. Text on it: `found`, or sage-900/100.
    static let sageFill = Color(nsColor: NS.sageFill)

    /// A raw ramp step that doesn't change with the appearance, for the few tints the roles don't cover.
    static func swatch(_ swatch: Palette.Swatch) -> Color { Color(nsColor: NS.color(swatch)) }
    /// The slate the design gallery stands in for a photo with, behind its on-image samples.
    static let photoStandIn = swatch(.init(0x6B7F8E))

    /// The roles as `NSColor`, for AppKit (window backgrounds, layers, attributed strings).
    enum NS {
        static let ground = dynamic(.ground)
        static let surface = dynamic(.surface)
        static let surfaceRaised = dynamic(.surfaceRaised)
        static let text = dynamic(.text)
        static let textSecondary = dynamic(.textSecondary)
        static let divider = dynamic(.divider)
        static let accent = dynamic(.accent)
        static let accentPressed = dynamic(.accentPressed)
        static let accentFill = dynamic(.accentFill)
        static let accentFillPressed = dynamic(.accentFillPressed)
        static let accentText = dynamic(.accentText)
        static let onAccent = dynamic(.onAccent)
        static let selection = dynamic(.selection)
        static let on = dynamic(.on)
        static let found = dynamic(.found)
        static let danger = dynamic(.danger)
        static let focus = dynamic(.focus)
        static let track = dynamic(.track)
        static let sageFill = dynamic(.sageFill)
        /// Shadows are ink-tinted on cream and plain black on umber.
        static let shadow = dynamic(Palette.Pair(light: Palette.neutral[900], dark: Palette.Swatch(0x000000)), name: "shadow")
        /// The yellow a PDF preview marks matched words with (multiplied over the page), as Preview marks a search.
        /// Pages render off the main thread, so it is nonisolated, and the same in both appearances: the page is white.
        nonisolated static let searchMark = CGColor(red: 1, green: 0.85, blue: 0.1, alpha: 0.85)

        nonisolated static func dynamic(_ role: Palette.Role) -> NSColor { dynamic(role.pair, name: role.rawValue) }

        /// AppKit can resolve a dynamic color while drawing off the main thread, so the provider stays nonisolated.
        nonisolated static func dynamic(_ pair: Palette.Pair, name: String) -> NSColor {
            NSColor(name: "nook.\(name)") { appearance in
                color(pair.value(dark: isDark(appearance)))
            }
        }

        nonisolated static func isDark(_ appearance: NSAppearance) -> Bool {
            appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark, .accessibilityHighContrastAqua,
                                        .accessibilityHighContrastDarkAqua]).map {
                [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua].contains($0)
            } ?? false
        }

        nonisolated static func color(_ swatch: Palette.Swatch) -> NSColor {
            let c = swatch.components
            return NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
        }
    }

    // MARK: Shape and space

    /// Corner radii (`--radius-*`). Containers use `md` or `lg`; buttons, fields and chips are pills.
    enum Radius {
        /// Small tiles, thumbnails, keycaps.
        static let sm: CGFloat = 8
        /// Cards, grouped rows, fields with more than one line.
        static let md: CGFloat = 16
        /// Windows, panels and sheets.
        static let lg: CGFloat = 28
        /// Big enough to round any control's ends fully (the mock's 999px); prefer `Pill()` where a shape fits.
        static let pill: CGFloat = 999
    }

    /// The spacing scale (`--space-n` is 4.4 × n points): `Theme.space(4)` is 17.6.
    static func space(_ n: CGFloat) -> CGFloat { 4.4 * n }

    // MARK: Elevation

    /// A soft drop shadow (`--shadow-*`). CSS blur is roughly twice SwiftUI's radius.
    struct Shadow {
        let opacity: Double
        let radius: CGFloat
        let y: CGFloat

        /// Chips and keycaps resting on a surface.
        static let sm = Shadow(opacity: 0.14, radius: 1, y: 1)
        /// Popovers, the shelf's items, a toggle's thumb.
        static let md = Shadow(opacity: 0.16, radius: 5, y: 3)
        /// Floating panels and sheets.
        static let lg = Shadow(opacity: 0.22, radius: 16, y: 12)
    }
}

/// The kit's capsule: buttons, fields, chips and tags. Use it rather than `Capsule()`, whose stroke SwiftUI hands to
/// Core Animation as a rounded border that draws a stray tick at each end (where the arcs meet the sides) whenever the
/// layer is rendered into a bitmap; a plain path strokes cleanly everywhere.
nonisolated struct Pill: InsettableShape {
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: inset, dy: inset)
        guard rect.width > 0, rect.height > 0 else { return Path() }
        let radius = min(rect.width, rect.height) / 2
        var path = Path()
        path.addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius), style: .circular)
        return path
    }

    func inset(by amount: CGFloat) -> Pill {
        var pill = self
        pill.inset += amount
        return pill
    }
}

extension View {
    /// Applies one of `Theme.Shadow`'s elevations.
    func nookShadow(_ shadow: Theme.Shadow) -> some View {
        self.shadow(color: Color(nsColor: Theme.NS.shadow).opacity(shadow.opacity), radius: shadow.radius, y: shadow.y)
    }
}
