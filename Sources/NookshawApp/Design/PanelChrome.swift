import AppKit
import SwiftUI

/// How a window's root view meets its window: edge to edge in a titled window, or as a rounded container inside a
/// borderless panel whose own background is clear.
enum NookChrome {
    case window
    case panel
}

extension View {
    /// The root modifier on every hosting view: the cream (or umber) ground, ink text, and the terracotta tint for
    /// controls and selection. System focus rings already follow the `AccentColor` asset (terracotta); the kit's own
    /// controls draw their 2-point ring. A solid ground, so Reduce Transparency changes nothing.
    func nookWindow(_ chrome: NookChrome = .window) -> some View {
        modifier(NookWindow(chrome: chrome))
    }
}

private struct NookWindow: ViewModifier {
    let chrome: NookChrome

    func body(content: Content) -> some View {
        let themed = content
            .foregroundStyle(Theme.text)
            .tint(Theme.accent)
        switch chrome {
        case .window:
            themed.background(Theme.ground.ignoresSafeArea())
        case .panel:
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
            themed
                .background(shape.fill(Theme.ground))
                .clipShape(shape)
                .overlay(shape.strokeBorder(Theme.divider.opacity(0.5), lineWidth: 0.5))
        }
    }
}

/// A window or panel's heading: a display-font title, an optional line under it, and trailing controls.
struct NookPanelHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var icon: NookIcon?
    var titleSize: CGFloat = 26
    let trailing: Trailing

    init(_ title: String, subtitle: String? = nil, icon: NookIcon? = nil, titleSize: CGFloat = 26,
         @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        // Caprasimo is for display sizes only.
        self.titleSize = max(22, titleSize)
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.space(3)) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if let icon {
                        Image(nook: icon)
                            .nookIcon(size: titleSize * 0.7)
                            .foregroundStyle(Theme.accent)
                            .accessibilityHidden(true)
                    }
                    Text(title)
                        .font(.nookDisplay(titleSize))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer(minLength: 0)
            trailing
        }
    }
}

extension NookPanelHeader where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil, icon: NookIcon? = nil, titleSize: CGFloat = 26) {
        self.init(title, subtitle: subtitle, icon: icon, titleSize: titleSize) { EmptyView() }
    }
}

extension NSWindow {
    /// A titled window (or titled panel) with the content running under a transparent titlebar on the ground color.
    /// The traffic lights stay; the title text is hidden unless `showsTitle`, since the content draws its own heading.
    /// Level, behavior and frame memory are left alone.
    func applyNookTitledChrome(showsTitle: Bool = false) {
        styleMask.insert(.fullSizeContentView)
        titlebarAppearsTransparent = true
        titleVisibility = showsTitle ? .visible : .hidden
        backgroundColor = Theme.NS.ground
        isOpaque = true
    }

    /// A borderless panel whose root view uses `.nookWindow(.panel)`: a clear window so the rounded corners show, with
    /// the system shadow following them.
    func applyNookBorderlessChrome() {
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
    }
}
