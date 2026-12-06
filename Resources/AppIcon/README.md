# Nookshaw's icon: the nook

A nook is the little corner where you keep things safe. The mark is an arched alcove with something waiting inside:
a cream alcove on terracotta, a sage figure in it and a peach glow. Organic palette (`Sources/NookshawKit/UI/Palette.swift`).

- `appicon.svg`: the app icon (1024 × 1024, macOS icon grid: an 824-point body at 100, 100). Its proportions are the
  redesign mock's 128-point header mark. `../AppIcon.icns` holds it at 64 px and up.
- `appicon-small.svg`: simplified for 16 and 32 px: no glow dot and no rim, a wider alcove and figure, so it
  still reads as a nook. `../AppIcon.icns` holds it at 16 and 32 px.
- `AppIcon.icon`: the same design as layers for macOS 26 and later (an Icon Composer document: a terracotta fill, then
  the alcove, the figure and the glow, each in `Assets/` on the full 1024 canvas). `build.sh` compiles it into
  `Assets.car` with `actool`; `Info.plist`'s `CFBundleIconName` points at it. Without it macOS 26 draws the `.icns`
  shrunk inside a gray square. Older macOS uses the `.icns` (`CFBundleIconFile`).
- `nook-mark.svg`: the menu-bar mark, a 14 × 17 alcove outline (top fully round, 3-point bottom corners, a 2-point
  stroke). The Mac draws it in code (`StatusIcon` in `Sources/NookshawApp/StatusMenu.swift`, through `NookMarkShape`
  in `Sources/NookshawApp/Design/NookMark.swift`), as a template, so it follows the menu bar's appearance: it fills from
  the bottom while indexing, shows two bars when paused, and gets a terracotta dot when an update waits.
- `tray.svg`: the Windows and Linux tray icon: `appicon.svg` cropped to its rounded square, without the drop shadow.
  `tray-dim.svg` (the same in sand: indexing, its color coming back in a sweep as it goes) and `tray-paused.svg` (two
  terracotta bars in the alcove in place of the figure). Each is rendered to its `.png` at 64 px; the shell's
  `tray_icon.rs` draws from those. The Mac app no longer reads them, but `build.sh` still copies them.
- `menubar.svg`: an earlier menubar mark, a boxed D, in one color (until 2026-10-13).

The sources are flat shapes, apart from the app icon's soft drop shadow (a blur filter). Render them with WebKit, which
draws the blur; `qlmanage` uses it:

    mkdir -p /tmp/nook && for f in appicon appicon-small tray tray-dim tray-paused; do
      qlmanage -t -s 1024 -o /tmp/nook $f.svg; done

Then build the iconset with `sips -z <px> <px> /tmp/nook/<source>.svg.png --out AppIcon.iconset/<name>.png`:
`icon_16x16.png` (16), `icon_16x16@2x.png` and `icon_32x32.png` (32) from `appicon-small`; `icon_32x32@2x.png` (64),
`icon_128x128.png` (128), `icon_128x128@2x.png` and `icon_256x256.png` (256), `icon_256x256@2x.png` and
`icon_512x512.png` (512) and `icon_512x512@2x.png` (1024) from `appicon`. Then
`iconutil -c icns AppIcon.iconset -o ../AppIcon.icns`, and check that `iconutil -c iconset ../AppIcon.icns` gives
back all 10 sizes. The tray PNGs are `sips -z 64 64` of each `tray*.svg.png`. `AppIcon.icon`'s layer SVGs need no
rendering: `actool` reads them.

Colors: terracotta #C67139 (`--color-accent`), cream #F5EAD8 (`--color-bg`), sage #7A8A5E (`--color-accent-2`), peach
#FFC6A5 (`--color-accent-300`). Dimmed tray: sand #A19786, #EEE7DB, #C0B6A5 and #DCD3C4 (neutral 500, 200, 400, 300).
