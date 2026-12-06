import Foundation

/// Nookshaw's colors as plain sRGB values: the organic design's 100–900 ramps (copied from the mock's
/// `_ds/organic-*/styles.css`) and the light and dark pick for each semantic role. The app turns the roles into
/// dynamic colors (`Theme`); keeping the numbers here lets the contrast checks run in the Kit's tests.
public enum Palette {
    /// An sRGB color with straight (not premultiplied) alpha.
    public struct Swatch: Hashable, Sendable {
        public let red: UInt8
        public let green: UInt8
        public let blue: UInt8
        public let alpha: Double

        /// From `0xRRGGBB`, as written in CSS.
        public init(_ hex: UInt32, alpha: Double = 1) {
            red = UInt8((hex >> 16) & 0xFF)
            green = UInt8((hex >> 8) & 0xFF)
            blue = UInt8(hex & 0xFF)
            self.alpha = alpha
        }

        public func opacity(_ alpha: Double) -> Swatch { Swatch(hex, alpha: alpha) }

        public var hex: UInt32 { UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue) }

        /// The channels as 0…1, for `NSColor(srgbRed:green:blue:alpha:)`.
        public var components: (red: Double, green: Double, blue: Double, alpha: Double) {
            (Double(red) / 255, Double(green) / 255, Double(blue) / 255, alpha)
        }

        /// This color painted over an opaque `ground` (the alpha is used up).
        public func composited(over ground: Swatch) -> Swatch {
            func mix(_ top: UInt8, _ bottom: UInt8) -> UInt32 {
                UInt32((Double(top) * alpha + Double(bottom) * (1 - alpha)).rounded())
            }
            return Swatch(mix(red, ground.red) << 16 | mix(green, ground.green) << 8 | mix(blue, ground.blue))
        }

        /// WCAG 2 relative luminance, 0 (black) to 1 (white). Alpha is ignored; composite first.
        public var relativeLuminance: Double {
            func linear(_ channel: UInt8) -> Double {
                let c = Double(channel) / 255
                return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
    }

    /// The WCAG 2 contrast ratio (1…21) of `foreground` drawn on `background`. A translucent foreground is composited
    /// over the background first, and a translucent background over `ground`.
    public static func contrast(_ foreground: Swatch, on background: Swatch, ground: Swatch = Swatch(0xFFFFFF)) -> Double {
        let back = background.alpha < 1 ? background.composited(over: ground) : background
        let front = foreground.alpha < 1 ? foreground.composited(over: back) : foreground
        let (a, b) = (front.relativeLuminance, back.relativeLuminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// A 100–900 ramp, light to deep.
    public struct Ramp: Sendable {
        private let steps: [Swatch]

        init(_ hexes: [UInt32]) {
            precondition(hexes.count == 9, "a ramp has the steps 100 through 900")
            steps = hexes.map { Swatch($0) }
        }

        /// `ramp[400]`; the step must be one of 100, 200 … 900.
        public subscript(step: Int) -> Swatch {
            precondition(step % 100 == 0 && (100...900).contains(step), "no ramp step \(step)")
            return steps[step / 100 - 1]
        }
    }

    // MARK: Ramps (styles.css --color-*-100…900)

    /// The warm sand neutrals.
    public static let neutral = Ramp([0xF9F4ED, 0xEEE7DB, 0xDCD3C4, 0xC0B6A5, 0xA19786, 0x82796A, 0x645C50, 0x474238, 0x2E2B25])
    /// Terracotta, the brand accent (`--color-accent-*`).
    public static let terracotta = Ramp([0xFFF2EB, 0xFFE1D0, 0xFFC6A5, 0xF6A06B, 0xD67F48, 0xB2622D, 0x8C491A, 0x643312, 0x402310])
    /// Sage, the second accent (`--color-accent-2-*`).
    public static let sage = Ramp([0xF0FAE1, 0xE1EECC, 0xCCDBB2, 0xAEBF92, 0x8FA073, 0x728157, 0x56633F, 0x3D472B, 0x272E1B])

    // MARK: Base colors (styles.css --color-bg, -surface, -text, -accent, -accent-2)

    /// Cream, the light window ground.
    public static let bg = Swatch(0xF5EAD8)
    /// Sand, the light grouped-row and field surface.
    public static let surface = Swatch(0xEBDDC5)
    /// Ink.
    public static let text = Swatch(0x201E1D)
    /// Terracotta, between the ramp's 500 and 600.
    public static let accent = Swatch(0xC67139)
    /// Sage, between the ramp's 500 and 600.
    public static let accent2 = Swatch(0x7A8A5E)
    /// The dark window ground: a warm umber a step below sand-900 (the mock's dark section).
    public static let umber = Swatch(0x231F1A)
    /// The light filled-button terracotta: accent-600 (#B2622D) nudged one red step deeper, the lightest it can be and
    /// still give a white label 4.5:1 (4.51 against accent-600's 4.49).
    public static let accentFill = Swatch(0xB1622D)

    // MARK: Roles

    /// One role's value in each appearance.
    public struct Pair: Hashable, Sendable {
        public let light: Swatch
        public let dark: Swatch

        public init(light: Swatch, dark: Swatch) {
            self.light = light
            self.dark = dark
        }

        public func value(dark isDark: Bool) -> Swatch { isDark ? dark : light }
    }

    /// The semantic roles windows draw from. `Theme` in the app documents where each one is used.
    public enum Role: String, CaseIterable, Sendable {
        case ground, surface, surfaceRaised, text, textSecondary, divider
        case accent, accentPressed, accentFill, accentFillPressed, accentText, onAccent, selection
        case on, found, danger, focus
        case track, sageFill

        public var pair: Pair {
            switch self {
            case .ground: Pair(light: bg, dark: umber)
            case .surface: Pair(light: Palette.surface, dark: neutral[900])
            case .surfaceRaised: Pair(light: neutral[100], dark: neutral[800])
            case .text: Pair(light: Palette.text, dark: neutral[100])
            case .textSecondary: Pair(light: neutral[700], dark: neutral[400])
            case .divider: Pair(light: Palette.text.opacity(0.16), dark: neutral[100].opacity(0.14))
            case .accent: Pair(light: Palette.accent, dark: terracotta[400])
            case .accentPressed: Pair(light: terracotta[600], dark: terracotta[500])
            case .accentFill: Pair(light: Palette.accentFill, dark: terracotta[400])
            case .accentFillPressed: Pair(light: terracotta[700], dark: terracotta[500])
            case .accentText: Pair(light: terracotta[700], dark: terracotta[300])
            case .onAccent: Pair(light: Swatch(0xFFFFFF), dark: neutral[900])
            case .selection: Pair(light: terracotta[200], dark: terracotta[400].opacity(0.28))
            case .on: Pair(light: accent2, dark: sage[400])
            case .found: Pair(light: sage[800], dark: sage[200])
            case .danger: Pair(light: terracotta[800], dark: terracotta[300])
            case .focus: Pair(light: Palette.accent, dark: terracotta[400])
            // The mock's slider track (neutral-300) in light; in dark the divider's translucent sand, so it reads on
            // every surface. `accentFill` keeps 3:1 on both.
            case .track: Pair(light: neutral[300], dark: neutral[100].opacity(0.14))
            // The sage tiles and cards: sage-200 in light, sage-800 in dark (sage-900 read as a hole in the sand-900
            // card; sage-400 at an opacity, as `on` would give, comes out khaki).
            case .sageFill: Pair(light: sage[200], dark: sage[800])
            }
        }
    }
}
