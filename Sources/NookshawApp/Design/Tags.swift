import NookshawKit
import SwiftUI

/// A small pill label (`.tag-*`): a status, a kind, a page or moment, a filter. `.accent2` is the sage of "on" and
/// "local"; `.onImage` reads over a thumbnail. Pass `remove` for a chip the user can take away (shown as ×).
struct NookTag: View {
    enum Style {
        case accent, accent2, neutral, outline, onImage
    }

    let text: String
    var style: Style = .neutral
    var icon: NookIcon?
    /// What VoiceOver reads; the text when nil.
    var label: String?
    var remove: (() -> Void)?
    var removeHelp = "Remove"
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(_ text: String, style: Style = .neutral, icon: NookIcon? = nil, label: String? = nil,
         remove: (() -> Void)? = nil, removeHelp: String = "Remove") {
        self.text = text
        self.style = style
        self.icon = icon
        self.label = label
        self.remove = remove
        self.removeHelp = removeHelp
    }

    var body: some View {
        let colors = colors
        HStack(spacing: 4) {
            if let icon { Image(nook: icon).nookIcon(size: 10).accessibilityHidden(true) }
            Text(text)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .tracking(0.2)
                .lineLimit(1)
            if let remove {
                Button(action: remove) {
                    Image(nook: .circleX).nookIcon(size: 10)
                }
                .buttonStyle(RemoveStyle(tint: colors.text))
                .help(removeHelp)
                .accessibilityLabel(removeHelp)
            }
        }
        .foregroundStyle(colors.text)
        .padding(.horizontal, style == .onImage ? 6 : 9)
        .padding(.vertical, style == .onImage ? 2 : 3)
        .background(Pill().fill(colors.fill))
        .overlay(Pill().strokeBorder(style == .outline ? Theme.accent : .clear, lineWidth: 1))
        .accessibilityElement(children: remove == nil ? .ignore : .contain)
        .accessibilityLabel(label ?? text)
    }

    private var colors: (fill: Color, text: Color) {
        switch style {
        case .accent: (Self.accentFill, Self.accentText)
        case .accent2: (Self.sageFill, Self.sageText)
        case .neutral: (Self.neutralFill, Self.neutralText)
        case .outline: (.clear, Theme.accentText)
        case .onImage: (reduceTransparency ? Color(nsColor: Theme.NS.color(Palette.neutral[900]))
                                          : Color.black.opacity(0.6), .white)
        }
    }

    // The mock's tag pairs (100 fill, 800 text) in light; in dark, a 400 tint over the ground with 200 text.
    private static let accentFill = pair(Palette.terracotta[100], Palette.terracotta[400].opacity(0.2), "tagAccentFill")
    private static let accentText = pair(Palette.terracotta[800], Palette.terracotta[200], "tagAccentText")
    private static let sageFill = pair(Palette.sage[100], Palette.sage[400].opacity(0.2), "tagSageFill")
    private static let sageText = pair(Palette.sage[800], Palette.sage[200], "tagSageText")
    private static let neutralFill = pair(Palette.neutral[100], Palette.neutral[800], "tagNeutralFill")
    private static let neutralText = pair(Palette.neutral[800], Palette.neutral[200], "tagNeutralText")

    private static func pair(_ light: Palette.Swatch, _ dark: Palette.Swatch, _ name: String) -> Color {
        Color(nsColor: Theme.NS.dynamic(Palette.Pair(light: light, dark: dark), name: name))
    }
}

/// The × on a removable tag: a small circle in the tag's own text color that tints on hover, deepens while pressed and
/// takes the 2-point terracotta ring under keyboard focus, so the tag keeps its size.
private struct RemoveStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        RemoveBody(configuration: configuration, tint: tint)
    }
}

private struct RemoveBody: View {
    let configuration: ButtonStyle.Configuration
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @State private var hovering = false

    var body: some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label
            .padding(2)
            .background(Circle().fill(tint.opacity(pressed ? 0.24 : hovering ? 0.12 : 0)))
            .overlay(Circle().strokeBorder(Theme.focus, lineWidth: 2).padding(-2).opacity(isFocused ? 1 : 0))
            .contentShape(Circle())
            .padding(-2)
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 && isEnabled }
    }
}
