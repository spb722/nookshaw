import NookshawKit
import SwiftUI

/// The Nookshaw mark's alcove: a rect whose top is fully round, with small rounded corners at the bottom. At the
/// menu bar's 14 × 17 that is the mock's `border-radius: 999px 999px 3px 3px`. `StatusIcon` strokes and fills the same
/// path, so the menu-bar mark and the one in windows never drift apart.
nonisolated struct NookMarkShape: Shape {
    /// The bottom corners' radius; by default 3/14 of the width, as at the menu bar's size.
    var bottomRadius: CGFloat?

    func path(in rect: CGRect) -> Path {
        let top = rect.width / 2
        let bottom = min(bottomRadius ?? rect.width * 3 / 14, top)
        var path = Path()
        // Tangent arcs, so the path is the same whether it is drawn y-down (SwiftUI) or y-up.
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY - bottom))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.midX, y: rect.minY),
                    radius: top)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY),
                    radius: top)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY),
                    radius: bottom)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY),
                    radius: bottom)
        path.closeSubpath()
        return path
    }
}

/// The menu-bar mark at any size, in the current foreground style: the alcove's outline (a stroke 2/14 of its width)
/// and, if given, a fill from the bottom. 14 × 17 by its proportions, so give it a width and let the height follow.
struct NookMark: View {
    /// 0…1 filled from the bottom, or nil for the empty outline.
    var progress: Double?

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let line = rect.width / 7, corner = rect.width * 3 / 14
            if let progress {
                // As at the menu bar: a sliver at 0%, so indexing that has just begun isn't the idle outline.
                let inside = rect.insetBy(dx: line, dy: line)
                let height = max(line / 2, inside.height * min(1, max(0, progress)))
                var clipped = context
                clipped.clip(to: NookMarkShape(bottomRadius: max(0, corner - line)).path(in: inside))
                clipped.fill(Path(CGRect(x: inside.minX, y: inside.maxY - height, width: inside.width, height: height)),
                             with: .foreground)
            }
            context.stroke(NookMarkShape(bottomRadius: max(0, corner - line / 2))
                .path(in: rect.insetBy(dx: line / 2, dy: line / 2)), with: .foreground, lineWidth: line)
        }
        .aspectRatio(14 / 17, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// The app icon's art at any size, for onboarding and empty states: a terracotta tile, the cream alcove, and inside it
/// the sage "something waiting" with a peach glow. The same proportions as `Resources/AppIcon/appicon.svg`'s tile
/// (the mock's 128-point header mark). Fixed brand colors, the same in light and dark, as the Dock's icon is.
struct NookAppMark: View {
    var size: CGFloat = 72

    var body: some View {
        let unit = size / 128
        ZStack(alignment: .topLeading) {
            Theme.swatch(Palette.accent)
            NookMarkShape(bottomRadius: 0)
                .fill(Theme.swatch(Palette.bg))
                .frame(width: 68 * unit, height: 102 * unit)
                .offset(x: 30 * unit, y: 26 * unit)
            NookMarkShape(bottomRadius: 0)
                .fill(Theme.swatch(Palette.accent2))
                .frame(width: 36 * unit, height: 78 * unit)
                .offset(x: 46 * unit, y: 50 * unit)
            Circle()
                .fill(Theme.swatch(Palette.terracotta[300]))
                .frame(width: 22 * unit, height: 22 * unit)
                .offset(x: 53 * unit, y: 72 * unit)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 32 * unit, style: .continuous))
        .nookShadow(.md)
        .accessibilityLabel("Nookshaw")
    }
}
