import Testing
@testable import NookshawKit

/// The Design kit's tinted interaction states (the app's `Fields.swift`, `Buttons.swift`, `Notes.swift`, `TextTile.swift`
/// and `Controls.swift`), composited over every background a chip or button sits on. The fills here mirror those files;
/// change both together.
@Suite struct KitContrastTests {
    typealias Role = Palette.Role

    private static let backgrounds: [Role] = [.ground, .surface, .surfaceRaised]

    /// The lowest contrast of `label` on `fill` across the ground, surface and raised surface of one appearance.
    private static func worst(_ label: Palette.Swatch, on fill: Palette.Swatch, dark: Bool) -> Double {
        let ground = Role.ground.pair.value(dark: dark)
        return backgrounds.map { background in
            let back = background.pair.value(dark: dark).composited(over: ground)
            return Palette.contrast(label, on: fill.composited(over: back))
        }.min()!
    }

    /// A selected filter chip's ink label on its resting, hover and pressed terracotta tints (4.5:1: 12-point text).
    @Test(arguments: [false, true]) func selectedChipLabelsAreReadable(dark: Bool) {
        let label = Role.text.pair.value(dark: dark)
        let tint = Palette.terracotta[400]
        let fills: [(String, Palette.Swatch)] = [
            ("resting", Role.selection.pair.value(dark: dark)),
            ("hover", dark ? tint.opacity(0.34) : Palette.terracotta[300]),
            ("pressed", dark ? tint.opacity(0.4) : Palette.terracotta[400]),
        ]
        for (state, fill) in fills {
            let ratio = Self.worst(label, on: fill, dark: dark)
            #expect(ratio >= 4.5, "selected chip \(state) (\(dark ? "dark" : "light")): \(ratio)")
        }
    }

    /// Terracotta labels (example chips, ghost buttons) and ink labels (filter chips, secondary buttons) on their
    /// hover and pressed tints.
    @Test(arguments: [false, true]) func tintedLabelsAreReadable(dark: Bool) {
        let accentText = Role.accentText.pair.value(dark: dark), text = Role.text.pair.value(dark: dark)
        let accent = Role.accent.pair.value(dark: dark)
        let pairs: [(String, Palette.Swatch, Palette.Swatch)] = [
            ("terracotta on hover", accentText, accent.opacity(0.06)),
            ("terracotta on pressed", accentText, accent.opacity(0.12)),
            ("ink on hover", text, text.opacity(0.07)),
            ("ink on pressed", text, text.opacity(0.14)),
        ]
        for (name, label, fill) in pairs {
            let ratio = Self.worst(label, on: fill, dark: dark)
            #expect(ratio >= 4.5, "\(name) (\(dark ? "dark" : "light")): \(ratio)")
        }
    }

    /// The found note's sage title and quote on its sage card (13-point text, so 4.5:1).
    @Test(arguments: [false, true]) func foundNoteIsReadable(dark: Bool) {
        let fill = dark ? Role.sageFill.pair.dark : Palette.sage[100]
        let texts: [(String, Palette.Swatch)] = [
            ("title", Role.found.pair.value(dark: dark)),
            ("quote", dark ? Palette.sage[100] : Palette.sage[900]),
        ]
        for (name, label) in texts {
            let ratio = Self.worst(label, on: fill, dark: dark)
            #expect(ratio >= 4.5, "note \(name) (\(dark ? "dark" : "light")): \(ratio)")
        }
    }

    /// The switch's tracks and the checkbox's square are what show their state, so each keeps 3:1 (WCAG's non-text
    /// contrast) where it sits and its thumb or tick keeps 3:1 on it. Switches sit on the ground and in grouped
    /// surfaces; a checkbox may also sit on a raised surface.
    @Test(arguments: [false, true]) func controlGraphicsStandOut(dark: Bool) {
        let ground = Role.ground.pair.value(dark: dark)
        let thumb = Palette.neutral[100]
        let onTrack = Palette.sage[600], offTrack = Palette.neutral[600]
        let box = Role.accentFill.pair.value(dark: dark), tick = Role.onAccent.pair.value(dark: dark)
        let parts: [(String, Palette.Swatch, [Role])] = [
            ("switch on", onTrack, [.ground, .surface]),
            ("switch off", offTrack, [.ground, .surface]),
            ("checkbox on", box, Self.backgrounds),
        ]
        for (name, part, backgrounds) in parts {
            for background in backgrounds {
                let back = background.pair.value(dark: dark).composited(over: ground)
                let ratio = Palette.contrast(part, on: back)
                #expect(ratio >= 3, "\(name) on \(background) (\(dark ? "dark" : "light")): \(ratio)")
            }
        }
        for (name, mark, fill) in [("thumb on on", thumb, onTrack), ("thumb on off", thumb, offTrack),
                                   ("tick", tick, box)] {
            let ratio = Palette.contrast(mark, on: fill)
            #expect(ratio >= 3, "\(name) (\(dark ? "dark" : "light")): \(ratio)")
        }
    }

    /// `Theme.sageFill` tiles and cards (folder tiles, AI verdicts, the text tile in dark) with the sage text drawn on
    /// them: `found` for titles and icons, sage-900/100 for body text (4.5:1).
    @Test(arguments: [false, true]) func sageFillTextIsReadable(dark: Bool) {
        let fill = Role.sageFill.pair.value(dark: dark)
        let texts: [(String, Palette.Swatch)] = [
            ("found", Role.found.pair.value(dark: dark)),
            ("body", dark ? Palette.sage[100] : Palette.sage[900]),
            ("tile label", dark ? Palette.sage[200] : Palette.sage[800]),
        ]
        for (name, label) in texts {
            let ratio = Self.worst(label, on: fill, dark: dark)
            #expect(ratio >= 4.5, "sage fill \(name) (\(dark ? "dark" : "light")): \(ratio)")
        }
    }

    /// NookProgressBar and NookSlider: the `accentFill` fill against the `track` it grows over and against every
    /// surface the bar sits on, and the slider thumb (an `onAccent` disc ringed in `accentFill`): its ring on the track
    /// and its centre on the fill. All 3:1, WCAG's non-text contrast.
    @Test(arguments: [false, true]) func progressAndSliderStandOut(dark: Bool) {
        let ground = Role.ground.pair.value(dark: dark)
        let fill = Role.accentFill.pair.value(dark: dark), track = Role.track.pair.value(dark: dark)
        let thumb = Role.onAccent.pair.value(dark: dark)
        for background in Self.backgrounds {
            let back = background.pair.value(dark: dark).composited(over: ground)
            let trackHere = track.composited(over: back)
            let checks: [(String, Double)] = [
                ("fill on track", Palette.contrast(fill, on: trackHere)),
                ("fill on surface", Palette.contrast(fill, on: back)),
                ("thumb ring on track", Palette.contrast(fill, on: trackHere)),
                ("thumb centre on fill", Palette.contrast(thumb, on: fill)),
            ]
            for (name, ratio) in checks {
                #expect(ratio >= 3, "\(name) on \(background) (\(dark ? "dark" : "light")): \(ratio)")
            }
        }
    }

    /// NookTextField's resting hairline is all that marks an empty field, so it keeps 3:1 on the ground, the grouped
    /// sand and the raised surface.
    @Test(arguments: [false, true]) func textFieldBoundaryStandsOut(dark: Bool) {
        let ground = Role.ground.pair.value(dark: dark)
        // At rest, then under the pointer (`textSecondary`), which must deepen it, not fade it.
        let rest = dark ? Palette.neutral[500] : Palette.neutral[600]
        let hover = Role.textSecondary.pair.value(dark: dark)
        for (state, boundary) in [("rest", rest), ("hover", hover)] {
            for background in Self.backgrounds {
                let back = background.pair.value(dark: dark).composited(over: ground)
                let ratio = Palette.contrast(boundary, on: back)
                #expect(ratio >= 3, "text field \(state) boundary on \(background) (\(dark ? "dark" : "light")): \(ratio)")
            }
        }
        let raised = Role.surfaceRaised.pair.value(dark: dark).composited(over: ground)
        #expect(Palette.contrast(hover, on: raised) > Palette.contrast(rest, on: raised))
    }
}
