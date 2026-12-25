import CoreText
import Foundation
import Testing
@testable import GenACGTKit

/// The app is set in Jost (23 December 2026): its lines must be as wide as the system font's, and the white between two of
/// them the same: less looks dirty, more stretches every window. tools/make_jost.py makes GenACGT's files.
struct BrandFontTests {
    private static let resources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "BundledResources", directoryHint: .isDirectory)

    @Test func everyFaceIsInTheApp() {
        #expect(BrandFont.register(bundledResources: Self.resources))
        #expect(BrandFont.hasTextFaces)
    }

    /// macOS's text sizes (caption, subheadline, callout, body, title 3, title 2); Jost is asked one point larger (`Font.own`).
    @Test(arguments: [10, 11, 12, 13, 15, 17] as [CGFloat])
    func linesStandAsFarApartAndAreAsWideAsTheSystems(size: CGFloat) throws {
        #expect(BrandFont.register(bundledResources: Self.resources))
        let system = try #require(CTFontCreateUIFontForLanguage(.system, size, nil))
        let own = CTFontCreateWithName(BrandFont.textFaces[0] as CFString, size + 1, nil)
        /// Points between the lowest letter of a line and the highest of the next. SwiftUI rounds a font's ascent and descent,
        /// the system font's up.
        func white(_ font: CTFont, _ rule: FloatingPointRoundingRule) -> CGFloat {
            func reach(_ letters: String) -> CGRect {
                var characters = Array(letters.utf16), glyphs = [CGGlyph](repeating: 0, count: letters.utf16.count)
                CTFontGetGlyphsForCharacters(font, &characters, &glyphs, glyphs.count)
                return CTFontGetBoundingRectsForGlyphs(font, .default, glyphs, nil, glyphs.count)
            }
            let letters = reach("bdfhkltgjpqy")
            return CTFontGetAscent(font).rounded(rule) + CTFontGetDescent(font).rounded(rule) - letters.maxY + letters.minY
        }
        for face in BrandFont.textFaces {
            #expect(abs(white(CTFontCreateWithName(face as CFString, size + 1, nil), .toNearestOrAwayFromZero) - white(system, .up)) <= 1)
        }
        func width(_ font: CTFont) -> Double {
            let text = NSAttributedString(string: "Built on GRCh38, coverage 38.6x, mapped 99.8% of 812 million reads",
                                          attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil)
        }
        #expect(abs(width(own) / width(system) - 1) < 0.06)
    }
}
