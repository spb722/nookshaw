import AppKit
import CoreText
import SwiftUI

/// Caprasimo is for display headings; body text and controls keep the system font.
enum Typography {
    private static let registered: Bool = {
        guard let url = Bundle.main.url(forResource: "Caprasimo-Regular", withExtension: "ttf", subdirectory: "Fonts") else {
            log("warning: display font registration failed (Caprasimo-Regular.ttf missing); using system rounded")
            return false
        }
        var error: Unmanaged<CFError>?
        guard CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) else {
            let reason = error?.takeRetainedValue().localizedDescription ?? "unknown error"
            log("warning: display font registration failed (\(reason)); using system rounded")
            return false
        }
        return true
    }()

    /// Process-scoped and attempted once, including when a heading asks for the font before launch finishes.
    static func register() {
        _ = registered
    }

    static func display(_ size: CGFloat) -> NSFont {
        let system = NSFont.systemFont(ofSize: size)
        let rounded = system.fontDescriptor.withDesign(.rounded) ?? system.fontDescriptor
        let fallback = NSFont(descriptor: rounded, size: size) ?? system
        guard registered else { return fallback }
        let descriptor = NSFontDescriptor(name: "Caprasimo-Regular", size: size)
            .addingAttributes([.cascadeList: [rounded]])
        return NSFont(descriptor: descriptor, size: size) ?? fallback
    }
}

extension Font {
    static func nookDisplay(_ size: CGFloat) -> Font {
        Font(Typography.display(size))
    }

    static var nookBody: Font { .body }
}
