import CoreText
import Foundation

/// GenACGT's own type, for its name only: Jost Light (OFL, BundledResources/fonts), a geometric sans in the spirit of
/// Futura, the person's choice (5 December 2026). The interface stays in the system font; the name is set in Jost in the
/// About panel, the health report PDF's title, and the README's heading (tools/wordmark.swift).
public enum BrandFont {
    /// Jost Light's PostScript name.
    public static let lightName = "Jost-Light"
    /// The font's file inside BundledResources.
    public static let fileName = "fonts/Jost-Light.otf"

    /// Makes the bundled font usable by name in this process (no install, nothing outside the app). Says whether it is.
    @discardableResult
    public static func register(bundledResources: URL?) -> Bool {
        if isAvailable { return true }
        guard let url = bundledResources?.appending(path: fileName), FileManager.default.fileExists(atPath: url.path) else { return false }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        return isAvailable
    }

    /// Jost Light is registered in this process.
    public static var isAvailable: Bool {
        CTFontCopyPostScriptName(CTFontCreateWithName(lightName as CFString, 12, nil)) as String == lightName
    }

    /// Jost Light at `size`; the system's light face where it isn't registered (a test, a build without the font).
    public static func light(size: CGFloat) -> CTFont {
        let font = CTFontCreateWithName(lightName as CFString, size, nil)
        if CTFontCopyPostScriptName(font) as String == lightName { return font }
        let system = CTFontCreateUIFontForLanguage(.system, size, nil)!
        let traits = [kCTFontWeightTrait: -0.4] as CFDictionary
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(system),
                                                                  [kCTFontTraitsAttribute: traits] as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }
}

/// The name as GenACGT writes it: every G, A, C, T in its base's colour (0 A green, 1 C blue, 2 G orange, 3 T red, as
/// Palette.nucleotide and the icon), the first G too (the person's wish, 5 December 2026); "en" in the text's colour.
public enum Wordmark {
    public static let parts: [(text: String, base: Int?)] = [("G", 2), ("en", nil), ("A", 0), ("C", 1), ("G", 2), ("T", 3)]

    /// The bases' colours on paper (sRGB): macOS's system green, blue, orange, and red as they are in light mode.
    public static let printColours: [(red: CGFloat, green: CGFloat, blue: CGFloat)] = [
        (0.157, 0.804, 0.255), (0.0, 0.478, 1.0), (1.0, 0.584, 0.0), (1.0, 0.231, 0.188),
    ]
}
