import CoreText
import Foundation

/// GenACGT's own type: Jost (OFL, BundledResources/fonts), a geometric sans in the spirit of Futura, the person's choice
/// (5 December 2026 for the name, 23 December for the whole app). Two sets of files:
/// - Jost Light as its authors made it, for the name and large titles (About, the health report PDF, the README's heading,
///   tools/wordmark.swift);
/// - "Jost GenACGT", two weights for running text, made by tools/make_jost.py: Jost's letters unchanged, its line cut so
///   that the white between two lines is the system font's. Jost's own line (body 20 pt against 16) stretched every window.
public enum BrandFont {
    /// Jost Light's PostScript name.
    public static let lightName = "Jost-Light"
    /// The font's file inside BundledResources.
    public static let fileName = "fonts/Jost-Light.otf"

    /// The running text's two faces, PostScript names; each file is fonts/<name>.ttf. Regular for every text, Medium for the
    /// few that must stand out (`Font.strong`).
    public static let textFaces = ["JostGenACGT-Regular", "JostGenACGT-Medium"]

    /// Both faces of the running text are registered in this process.
    public static var hasTextFaces: Bool { textFaces.allSatisfy(isRegistered) }

    private static func isRegistered(_ name: String) -> Bool {
        CTFontCopyPostScriptName(CTFontCreateWithName(name as CFString, 12, nil)) as String == name
    }

    /// Makes the bundled fonts usable by name in this process (no install, nothing outside the app). Says whether Jost Light is.
    @discardableResult
    public static func register(bundledResources: URL?) -> Bool {
        for (name, file) in [(lightName, fileName)] + textFaces.map({ ($0, "fonts/\($0).ttf") }) where !isRegistered(name) {
            guard let url = bundledResources?.appending(path: file), FileManager.default.fileExists(atPath: url.path) else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return isAvailable
    }

    /// Jost Light is registered in this process.
    public static var isAvailable: Bool { isRegistered(lightName) }

    /// The running text's face for print and AppKit's text, where a view's `.own` font does not reach: Jost a little larger, as in
    /// the windows (`Font.own`, and `Font.strong` for `emphasized`); the system's where its files aren't registered.
    public static func text(size: CGFloat, emphasized: Bool = false) -> CTFont {
        let name = textFaces[emphasized ? 1 : 0]
        let font = CTFontCreateWithName(name as CFString, size * 1.08, nil)
        if CTFontCopyPostScriptName(font) as String == name { return font }
        return CTFontCreateUIFontForLanguage(emphasized ? .emphasizedSystem : .system, size, nil)!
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
