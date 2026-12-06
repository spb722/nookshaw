import NookshawKit
import SwiftUI

/// The sage note that says why something was found or what went well: an icon and a short title ("Matches what's on
/// screen"), then an optional quote of the matching words. Pass the quote as `Text` to bold the matched words.
struct NookNote: View {
    let title: String
    var icon: NookIcon?
    var quote: Text?

    init(_ title: String, icon: NookIcon? = .scanEye, quote: Text? = nil) {
        self.title = title
        self.icon = icon
        self.quote = quote
    }

    /// `NookNote("Matches its text", icon: .textSearch, quote: "\"Design review moved…\"")`
    init(_ title: String, icon: NookIcon? = .scanEye, quote: String?) {
        self.init(title, icon: icon, quote: quote.map { Text($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let icon { Image(nook: icon).nookIcon(size: 13).accessibilityHidden(true) }
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(Theme.found)
            if let quote {
                quote
                    .font(.system(size: 13))
                    .foregroundStyle(Self.quoteText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).fill(Self.fill))
        .accessibilityElement(children: .combine)
    }

    // The mock's sage-100 card with a sage-800 title and sage-900 quote; in dark, `Theme.sageFill`'s sage-900 (as the
    // text tile has it) with 200 and 100 text. Both texts keep 4.5:1 on the fill over every surface (KitContrastTests).
    private static let fill = pair(Palette.sage[100], Palette.Role.sageFill.pair.dark, "noteFill")
    private static let quoteText = pair(Palette.sage[900], Palette.sage[100], "noteQuote")

    private static func pair(_ light: Palette.Swatch, _ dark: Palette.Swatch, _ name: String) -> Color {
        Color(nsColor: Theme.NS.dynamic(Palette.Pair(light: light, dark: dark), name: name))
    }
}
