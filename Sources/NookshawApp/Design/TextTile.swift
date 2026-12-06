import NookshawKit
import SwiftUI

/// A document with no picture, drawn as its type and first lines on a sage tile, never an empty white box: "RTF" over
/// "Design review moved to Thursday…".
struct TextTile: View {
    /// The kind, shown uppercased: the file's extension ("rtf") or a name ("Note").
    let typeLabel: String
    /// Any amount of text; the tile shows the first `maxChars` characters with the whitespace collapsed.
    let text: String
    var icon: NookIcon = .fileText
    var maxChars = 160
    var fontSize: CGFloat = 12

    init(typeLabel: String, text: String, icon: NookIcon = .fileText, maxChars: Int = 160, fontSize: CGFloat = 12) {
        self.typeLabel = typeLabel
        self.text = text
        self.icon = icon
        self.maxChars = maxChars
        self.fontSize = fontSize
    }

    var body: some View {
        let excerpt = TextExcerpt.firstLines(text, maxChars: maxChars)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(nook: icon).nookIcon(size: fontSize)
                Text(typeLabel.uppercased())
                    .font(.system(size: fontSize - 1, weight: .bold))
                    .tracking(0.6)
                    .lineLimit(1)
            }
            .foregroundStyle(Self.labelColor)
            Text(excerpt)
                .font(.system(size: fontSize))
                .lineSpacing(2)
                .foregroundStyle(Self.excerptColor)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).fill(Self.tileColor))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(typeLabel.uppercased()) document")
        .accessibilityValue(excerpt)
    }

    // sage-100 with sage-800 and -900 text in light; `Theme.sageFill`'s sage-900 with -200 and -100 in dark.
    private static let tileColor = pair(Palette.sage[100], Palette.Role.sageFill.pair.dark, "tileFill")
    private static let labelColor = pair(Palette.sage[800], Palette.sage[200], "tileLabel")
    private static let excerptColor = pair(Palette.sage[900], Palette.sage[100], "tileBody")

    private static func pair(_ light: Palette.Swatch, _ dark: Palette.Swatch, _ name: String) -> Color {
        Color(nsColor: Theme.NS.dynamic(Palette.Pair(light: light, dark: dark), name: name))
    }
}
