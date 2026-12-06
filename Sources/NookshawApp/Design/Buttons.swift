import NookshawKit
import SwiftUI

/// The design's buttons (`.btn-*`): pills in the system font. One `.primary` per footer or action group at most;
/// `.destructive` is the terracotta fill kept for deleting, trashing and clearing, `.ink` the neutral fill for other
/// confirmations. Hover tints, pressing steps one ramp deeper, disabled draws at 45% (SwiftUI already ignores clicks and
/// keys), and keyboard focus gets a 2-point terracotta ring.
struct NookButtonStyle: ButtonStyle {
    enum Kind {
        /// Terracotta fill, the window's main action.
        case primary
        /// Outlined: every other action beside a primary.
        case secondary
        /// Terracotta text with no outline: Cancel in dialogs, small inline actions.
        case ghost
        /// The terracotta fill for actions that delete, trash or clear.
        case destructive
        /// Ink fill: the primary of a confirmation that deletes nothing (Send, Continue).
        case ink
    }

    /// The heights are fixed once here, from the mock: `.regular` is its 36-point `.btn` (and 36-point `.btn-icon`), the
    /// size for footers, dialogs, card actions and GroupCard's add buttons; `.small` (22) is for tight inline spots such
    /// as a footer's Clear or a row's Change…; `.large` (44) for a window's one big call to action. Text keeps the system
    /// sizes (11/13/15) rather than the mock's 14, as the rest of the app's macOS-density type does.
    enum Size {
        case small, regular, large

        var font: CGFloat {
            switch self {
            case .small: 11
            case .regular: 13
            case .large: 15
            }
        }

        /// The least height of a text button; a label that wraps can still grow it.
        var height: CGFloat {
            switch self {
            case .small: 22
            case .regular: 36
            case .large: 44
            }
        }

        /// The side of a square icon-only button.
        var iconSide: CGFloat {
            switch self {
            case .small: 28
            case .regular: 36
            case .large: 44
            }
        }

        var padding: EdgeInsets {
            switch self {
            case .small: EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
            case .regular: EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
            case .large: EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20)
            }
        }
    }

    var kind: Kind = .secondary
    var size: Size = .regular
    /// Square, for a lone icon (`.btn-icon`). Give the button an accessibility label.
    var iconOnly = false

    init(_ kind: Kind = .secondary, size: Size = .regular, iconOnly: Bool = false) {
        self.kind = kind
        self.size = size
        self.iconOnly = iconOnly
    }

    func makeBody(configuration: Configuration) -> some View {
        NookButton(configuration: configuration, kind: kind, size: size, iconOnly: iconOnly)
    }
}

extension ButtonStyle where Self == NookButtonStyle {
    /// `.buttonStyle(.nook(.primary))`
    static func nook(_ kind: NookButtonStyle.Kind = .secondary, size: NookButtonStyle.Size = .regular,
                     iconOnly: Bool = false) -> NookButtonStyle {
        NookButtonStyle(kind, size: size, iconOnly: iconOnly)
    }
}

/// An icon-only ghost button with the label VoiceOver needs and the tooltip sighted users get.
struct NookIconButton: View {
    let icon: NookIcon
    let label: String
    var size: NookButtonStyle.Size = .regular
    var kind: NookButtonStyle.Kind = .ghost
    let action: () -> Void

    init(_ icon: NookIcon, label: String, size: NookButtonStyle.Size = .regular, kind: NookButtonStyle.Kind = .ghost,
         action: @escaping () -> Void) {
        self.icon = icon
        self.label = label
        self.size = size
        self.kind = kind
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(nook: icon).nookIcon(size: size.font + 2)
        }
        .buttonStyle(.nook(kind, size: size, iconOnly: true))
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct NookButton: View {
    let configuration: ButtonStyle.Configuration
    let kind: NookButtonStyle.Kind
    let size: NookButtonStyle.Size
    let iconOnly: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label
            .font(.system(size: size.font, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(label)
            .padding(iconOnly ? EdgeInsets() : size.padding)
            .frame(minWidth: iconOnly ? size.iconSide : nil, minHeight: iconOnly ? size.iconSide : size.height)
            .background(Pill().fill(fill(pressed: pressed)))
            .overlay(Pill().strokeBorder(kind == .secondary ? Theme.divider : .clear, lineWidth: 1))
            .contentShape(Pill())
            .overlay(Pill().strokeBorder(Theme.focus, lineWidth: 2).padding(-3).opacity(isFocused ? 1 : 0))
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 && isEnabled }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: pressed)
    }

    private var label: Color {
        switch kind {
        case .primary, .destructive: Theme.onAccent
        case .secondary: Theme.text
        case .ghost: Theme.accentText
        case .ink: Theme.ground
        }
    }

    private func fill(pressed: Bool) -> Color {
        switch kind {
        case .primary, .destructive:
            pressed ? Theme.accentFillPressed : hovering ? Self.accentFillHover : Theme.accentFill
        case .ink:
            pressed ? Self.inkPressed : hovering ? Self.inkHover : Theme.text
        case .secondary:
            Theme.text.opacity(pressed ? 0.14 : hovering ? 0.07 : 0)
        case .ghost:
            Theme.accent.opacity(pressed ? 0.12 : hovering ? 0.06 : 0)
        }
    }

    // Hover sits between the fill and its pressed step; ink presses toward the ramp's next step. Each keeps its label at
    // 4.5:1 (white on terracotta-650, cream on neutral-800; sand-900 on terracotta-450, umber on neutral-300).
    private static let accentFillHover = color(light: Palette.Swatch(0x9E5524), dark: Palette.Swatch(0xE68F59),
                                                name: "accentFillHover")
    private static let inkHover = color(light: Palette.neutral[900], dark: Palette.neutral[200], name: "inkHover")
    private static let inkPressed = color(light: Palette.neutral[800], dark: Palette.neutral[300], name: "inkPressed")

    private static func color(light: Palette.Swatch, dark: Palette.Swatch, name: String) -> Color {
        Color(nsColor: Theme.NS.dynamic(Palette.Pair(light: light, dark: dark), name: name))
    }
}
