import Testing
@testable import NookshawKit

@Suite struct PaletteTests {
    typealias Role = Palette.Role

    /// Every step of the three ramps and the five base colors, exactly as in the mock's styles.css.
    @Test func rampsMatchTheMock() {
        let ramps: [(Palette.Ramp, [UInt32])] = [
            (Palette.neutral, [0xF9F4ED, 0xEEE7DB, 0xDCD3C4, 0xC0B6A5, 0xA19786, 0x82796A, 0x645C50, 0x474238, 0x2E2B25]),
            (Palette.terracotta, [0xFFF2EB, 0xFFE1D0, 0xFFC6A5, 0xF6A06B, 0xD67F48, 0xB2622D, 0x8C491A, 0x643312, 0x402310]),
            (Palette.sage, [0xF0FAE1, 0xE1EECC, 0xCCDBB2, 0xAEBF92, 0x8FA073, 0x728157, 0x56633F, 0x3D472B, 0x272E1B]),
        ]
        for (ramp, hexes) in ramps {
            for (index, hex) in hexes.enumerated() {
                #expect(ramp[(index + 1) * 100].hex == hex)
            }
        }
        #expect(Palette.bg.hex == 0xF5EAD8)
        #expect(Palette.surface.hex == 0xEBDDC5)
        #expect(Palette.text.hex == 0x201E1D)
        #expect(Palette.accent.hex == 0xC67139)
        #expect(Palette.accent2.hex == 0x7A8A5E)
        #expect(Role.ground.pair.light == Palette.bg)
        #expect(Role.accent.pair.light == Palette.accent)
        #expect(Role.surface.pair.dark == Palette.neutral[900])
        #expect(Role.on.pair.dark == Palette.sage[400])
    }

    @Test func contrastHelper() {
        let white = Palette.Swatch(0xFFFFFF), black = Palette.Swatch(0x000000)
        #expect(abs(Palette.contrast(black, on: white) - 21) < 0.001)
        #expect(Palette.contrast(white, on: white) == 1)
        // Order doesn't matter, and a 50% black over white composites to mid-grey (#808080, 3.95:1 on white).
        #expect(Palette.contrast(white, on: black) == Palette.contrast(black, on: white))
        #expect(abs(Palette.contrast(black.opacity(0.5), on: white) - 3.95) < 0.01)
        #expect(black.opacity(0.5).composited(over: white).hex == 0x808080)
    }

    /// Body-size text and the surfaces it sits on, in both appearances (4.5:1).
    @Test(arguments: [false, true]) func bodyTextIsReadable(dark: Bool) {
        let ground = Role.ground.pair.value(dark: dark)
        let backgrounds: [Role] = [.ground, .surface, .surfaceRaised, .selection]
        for foreground: Role in [.text, .textSecondary, .accentText, .found, .danger] {
            for background in backgrounds {
                let ratio = Palette.contrast(foreground.pair.value(dark: dark), on: background.pair.value(dark: dark), ground: ground)
                #expect(ratio >= 4.5, "\(foreground) on \(background) (\(dark ? "dark" : "light")): \(ratio)")
            }
        }
    }

    /// Filled-button labels on the fill, resting and pressed, in both appearances (4.5:1: labels can be body-size).
    @Test(arguments: [false, true]) func filledButtonLabelsAreReadable(dark: Bool) {
        let label = Role.onAccent.pair.value(dark: dark)
        for fill: Role in [.accentFill, .accentFillPressed] {
            let ratio = Palette.contrast(label, on: fill.pair.value(dark: dark))
            #expect(ratio >= 4.5, "onAccent on \(fill) (\(dark ? "dark" : "light")): \(ratio)")
        }
    }

    /// Accent fills, focus rings and "on" marks against the ground, in both appearances (3:1, non-text).
    @Test(arguments: [false, true]) func accentStandsOut(dark: Bool) {
        let ground = Role.ground.pair.value(dark: dark)
        for role: Role in [.accent, .accentFill, .focus] {
            let ratio = Palette.contrast(role.pair.value(dark: dark), on: ground)
            #expect(ratio >= 3, "\(role) on ground (\(dark ? "dark" : "light")): \(ratio)")
        }
    }
}
