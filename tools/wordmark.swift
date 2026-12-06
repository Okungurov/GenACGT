// Writes GenACGT's name as the README's heading: docs/images/wordmark-light.svg and wordmark-dark.svg, set in Jost
// Light (BundledResources/fonts/Jost-Light.otf, OFL) and turned into outlines, so GitHub shows it as it is with no font
// installed. Every G, A, C, T in its base's colour (macOS's system green, blue, orange, red, as Palette.nucleotide and
// the icon), the first G too; "en" in the text's colour; each look in its own mode's shades. Kit's Wordmark says the same for the app.
//
// Usage: swift tools/wordmark.swift
import CoreText
import Foundation

let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let fontURL = repo.appending(path: "BundledResources/fonts/Jost-Light.otf")
guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(fontURL as CFURL) as? [CTFontDescriptor], let descriptor = descriptors.first else {
    print("wordmark: \(fontURL.path) is not there")
    exit(1)
}
let size: CGFloat = 96
let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
let parts: [(String, Int?)] = [("G", 2), ("en", nil), ("A", 0), ("C", 1), ("G", 2), ("T", 3)]
let looks: [(name: String, text: String, bases: [String])] = [
    ("light", "#1D1D1F", ["#28CD41", "#007AFF", "#FF9500", "#FF3B30"]),
    ("dark", "#F5F5F7", ["#32D74B", "#0A84FF", "#FF9F0A", "#FF453A"]),
]

/// A glyph's outline as SVG path data, y down, moved to `origin` (its baseline's start).
func pathData(_ path: CGPath, origin: CGPoint, baseline: CGFloat) -> String {
    var data = ""
    func p(_ point: CGPoint) -> String {
        String(format: "%.2f %.2f", origin.x + point.x, baseline - (origin.y + point.y))
    }
    path.applyWithBlock { element in
        let points = element.pointee.points
        switch element.pointee.type {
        case .moveToPoint: data += "M" + p(points[0])
        case .addLineToPoint: data += "L" + p(points[0])
        case .addQuadCurveToPoint: data += "Q" + p(points[0]) + " " + p(points[1])
        case .addCurveToPoint: data += "C" + p(points[0]) + " " + p(points[1]) + " " + p(points[2])
        case .closeSubpath: data += "Z"
        @unknown default: break
        }
    }
    return data
}

// Lay the name out once (with the font's kerning), then give each glyph the colour of the part it belongs to.
let string = parts.map(\.0).joined()
let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
    NSAttributedString.Key(kCTFontAttributeName as String): font,
]))
var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
let ink = CTLineGetImageBounds(line, nil)
let pad: CGFloat = 4
let height = ink.height
var glyphs: [(part: Int, data: String)] = []
var boundaries: [Int] = []
var offset = 0
for part in parts {
    offset += part.0.utf16.count
    boundaries.append(offset)
}
for run in CTLineGetGlyphRuns(line) as! [CTRun] {
    let count = CTRunGetGlyphCount(run)
    var runGlyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count), indices = [CFIndex](repeating: 0, count: count)
    CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &runGlyphs)
    CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
    CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
    for i in 0..<count {
        guard let path = CTFontCreatePathForGlyph(font, runGlyphs[i], nil) else { continue }
        let part = boundaries.firstIndex { indices[i] < $0 } ?? parts.count - 1
        glyphs.append((part, pathData(path, origin: CGPoint(x: positions[i].x - ink.minX + pad, y: positions[i].y), baseline: ink.maxY + pad)))
    }
}
let folder = repo.appending(path: "docs/images")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for look in looks {
    var svg = String(format: "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%.0f\" height=\"%.0f\" viewBox=\"0 0 %.2f %.2f\" role=\"img\" aria-label=\"GenACGT\">\n",
                     ink.width + 2 * pad, height + 2 * pad, ink.width + 2 * pad, height + 2 * pad)
    svg += "<title>GenACGT</title>\n"
    for glyph in glyphs {
        let colour = parts[glyph.part].1.map { look.bases[$0] } ?? look.text
        svg += "<path fill=\"\(colour)\" d=\"\(glyph.data)\"/>\n"
    }
    svg += "</svg>\n"
    try svg.write(to: folder.appending(path: "wordmark-\(look.name).svg"), atomically: true, encoding: .utf8)
}
_ = width
print("wrote docs/images/wordmark-light.svg and wordmark-dark.svg")
