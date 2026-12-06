import NookshawKit
import SwiftUI

/// ⇧ ⌘ Space as keycaps: raised sand caps with a hairline lip, read by VoiceOver as words ("Shift Command Space").
/// `Keycaps(caps:)` is the mock's settings-scale cap, 30 points tall with 13-point text (a shortcut in Settings, the
/// keyboard lock's esc). Given a `size`, a cap stays compact at 1.8 × the text (inline in a sentence or a footer's
/// hint) unless `height` sets it; the corners and side padding follow the height.
struct Keycaps: View {
    let caps: [String]
    var size: CGFloat = 13
    var height: CGFloat?

    init(caps: [String]) {
        self.caps = caps
        height = 30
    }

    init(caps: [String], size: CGFloat, height: CGFloat? = nil) {
        self.caps = caps
        self.size = size
        self.height = height
    }

    var body: some View {
        let height = height ?? size * 1.8
        let shape = RoundedRectangle(cornerRadius: height * 0.3, style: .continuous)
        HStack(spacing: size * 0.33) {
            ForEach(Array(caps.enumerated()), id: \.offset) { _, cap in
                Text(cap)
                    .font(.system(size: size, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .padding(.horizontal, height / 3)
                    .frame(minWidth: height, minHeight: height)
                    // The whole cap keeps its size: fixing only the text let a squeezed row narrow the frame, and the
                    // cap's background with it, below the word ("Space") or glyph it holds.
                    .fixedSize()
                    .background(shape.fill(Theme.surfaceRaised))
                    // The mock's `box-shadow: 0 1px 0 neutral-400`: a lip under the cap, not a blur.
                    .background(shape.fill(Keycaps.lip).offset(y: 1))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Keycaps.spoken(caps))
    }

    /// neutral-400 under a cream cap, plain black under an umber one.
    private static let lip = Color(nsColor: Theme.NS.dynamic(Palette.Pair(light: Palette.neutral[400],
                                                                          dark: Palette.Swatch(0x000000, alpha: 0.6)),
                                                             name: "keycapLip"))

    /// `KeyHintFooter`'s band: the mock's neutral-200 in light (sand reads too yellow beside the cream ground), and
    /// sand-900 in dark.
    fileprivate static let footerBand = Color(nsColor: Theme.NS.dynamic(Palette.Pair(light: Palette.neutral[200],
                                                                                     dark: Palette.neutral[900]),
                                                                        name: "keyHintBand"))

    /// The caps as words, for VoiceOver: ["⌘", "↩"] and ["⌘↩"] both read "Command Return" (`KeyNames`).
    static func spoken(_ caps: [String]) -> String {
        KeyNames.spoken(caps)
    }
}

/// One footer hint: the keys and what they do.
struct KeyHint: Hashable {
    let keys: [String]
    let label: String

    init(_ keys: [String], _ label: String) {
        self.keys = keys
        self.label = label
    }
}

/// A window's keyboard footer: an optional status on the left, then "↩ Open  ⌘↩ Reveal …" as keycaps and labels on a
/// sand band, then optional trailing controls (a count, a small button). List only shortcuts that work in that window.
/// VoiceOver reads each hint as "Return, Open".
struct KeyHintFooter<Leading: View, Trailing: View>: View {
    let hints: [KeyHint]
    let leading: Leading
    let trailing: Trailing

    /// `KeyHintFooter(hints) { status } trailing: { Button(…) }`
    init(_ hints: [KeyHint], @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.hints = hints
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: Theme.space(3)) {
            leading
                .lineLimit(1)
            Spacer(minLength: Theme.space(2))
            HStack(spacing: Theme.space(3)) {
                ForEach(hints, id: \.self) { hint in
                    HStack(spacing: 6) {
                        // The mock's footer caps: 20 points tall with 11-point text.
                        Keycaps(caps: hint.keys, size: 11, height: 20)
                        Text(hint.label).lineLimit(1).fixedSize()
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(Keycaps.spoken(hint.keys)), \(hint.label)")
                }
            }
            trailing
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, Theme.space(4))
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(Keycaps.footerBand)
    }
}

extension KeyHintFooter where Trailing == EmptyView {
    init(_ hints: [KeyHint], @ViewBuilder leading: () -> Leading) {
        self.init(hints, leading: leading) { EmptyView() }
    }
}

extension KeyHintFooter where Leading == EmptyView, Trailing == EmptyView {
    init(_ hints: [KeyHint]) {
        self.init(hints) { EmptyView() }
    }

    /// `KeyHintFooter([(["↩"], "Open"), (["⌘", "↩"], "Reveal")])`
    init(_ hints: [([String], String)]) {
        self.init(hints.map { KeyHint($0.0, $0.1) })
    }
}

extension KeyHintFooter where Leading == Text, Trailing == EmptyView {
    /// With a status on the left, such as "1 result".
    init(_ hints: [KeyHint], status: String) {
        self.init(hints) { Text(status) }
    }
}

extension KeyHintFooter where Leading == Text {
    /// A status on the left and trailing controls: `KeyHintFooter(hints, status: "1 result") { … }`.
    init(_ hints: [KeyHint], status: String, @ViewBuilder trailing: () -> Trailing) {
        self.init(hints, leading: { Text(status) }, trailing: trailing)
    }
}
