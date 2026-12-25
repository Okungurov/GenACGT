import AppKit
import CoreText

let root = CommandLine.arguments[1], out = CommandLine.arguments[2]
for f in ["JostGenACGT-Regular", "JostGenACGT-Medium"] {
    CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: "\(root)/BundledResources/fonts/\(f).ttf") as CFURL, .process, nil)
}
func faces(_ f: String) -> String {
    let d = CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: "\(root)/BundledResources/fonts/\(f).ttf") as CFURL) as! [CTFontDescriptor]
    return CTFontDescriptorCopyAttribute(d[0], kCTFontNameAttribute) as! String
}
let regular = faces("JostGenACGT-Regular"), medium = faces("JostGenACGT-Medium")
func font(_ size: CGFloat, _ strong: Bool = false) -> NSFont { NSFont(name: strong ? medium : regular, size: size)! }

enum Kind: CaseIterable { case wgs, lp, chip, y, capture
    var word: String { ["WGS", "lpWGS", "Chip", "Big Y-700", "Capture"][Kind.allCases.firstIndex(of: self)!] } }
typealias B = FileSign.Base

struct Pen {
    let c: CGContext, ink: FileSign.Ink, build: NSColor
    func col(_ b: B) -> NSColor { ink.bases[b]! }
    func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: NSColor, r: CGFloat = 1.25) {
        let r = min(r, w / 2, h / 2)
        c.setFillColor(color.cgColor)
        c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)); c.fillPath()
    }
    func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: NSColor) {
        c.setFillColor(color.cgColor); c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }
    func line(_ pts: [CGPoint], _ color: NSColor, _ w: CGFloat) {
        c.setStrokeColor(color.cgColor); c.setLineWidth(w); c.setLineCap(.round); c.setLineJoin(.round)
        c.addLines(between: pts); c.strokePath()
    }
    func arc(_ from: CGFloat, _ to: CGFloat, _ r: CGFloat, _ w: CGFloat, _ color: NSColor, cap: CGLineCap = .butt) {
        c.setStrokeColor(color.cgColor); c.setLineWidth(w); c.setLineCap(cap)
        c.addArc(center: CGPoint(x: 8, y: 8), radius: r, startAngle: (from - 90) * .pi / 180, endAngle: (to - 90) * .pi / 180, clockwise: false)
        c.strokePath()
    }
}

/// A. How deep the genome was read: columns on the reference; Y is the last chromosome.
func depth(_ k: Kind, _ p: Pen) {
    let xs: [CGFloat] = [0, 3.35, 6.7, 10.05, 13.4]; let w: CGFloat = 2.6
    let bases: [B] = [.a, .c, .g, .t, .a]
    switch k {
    case .wgs: for (x, b) in zip(xs, bases) { p.bar(x, 1.5, w, 10, p.col(b), r: 0.9) }
    case .lp: for (i, x) in xs.enumerated() { p.bar(x, 8.5, w, 3, i == 1 ? p.col(.c) : i == 3 ? p.col(.t) : p.ink.faint, r: 0.9) }
    case .chip: for (i, x) in xs.enumerated() { p.dot(x + w / 2, 9.9, 1.5, i == 1 ? p.col(.a) : i == 3 ? p.col(.g) : p.ink.faint) }
    case .y: for x in xs.dropLast() { p.bar(x, 10, w, 1.5, p.ink.faint, r: 0.7) }; p.bar(13.4, 1.5, w, 10, p.build, r: 0.9)
    case .capture:
        for (x, h, b) in [(CGFloat(1.2), CGFloat(7), B.a), (6.7, 10, .c), (12.2, 5.5, .g)] { p.bar(x, 11.5 - h, w, h, p.col(b), r: 0.9) }
    }
    p.bar(0, 12.5, 16, 2, p.ink.line, r: 1)
}

/// B. Chromosomes: four of them, the Y short and last.
func chromosomes(_ k: Kind, _ p: Pen) {
    let xs: [CGFloat] = [0.4, 4.5, 8.6, 12.7], w: CGFloat = 2.9
    let tops: [CGFloat] = [0.5, 1.5, 3, 7], cen: [CGFloat] = [6, 6.5, 7.5, 9.4]
    let bases: [B] = [.a, .c, .g, .t]
    func one(_ i: Int, _ color: NSColor) {
        p.bar(xs[i], tops[i], w, cen[i] - tops[i], color, r: 1.4); p.bar(xs[i], cen[i] + 0.3, w, 15.5 - cen[i] - 0.3, color, r: 1.4)
    }
    func band(_ i: Int, _ y: CGFloat, _ h: CGFloat, _ color: NSColor) { p.bar(xs[i], y, w, h, color, r: 0.2) }
    switch k {
    case .wgs: for i in 0..<4 { one(i, p.col(bases[i])) }
    case .lp:
        for i in 0..<4 { one(i, p.ink.faint) }
        band(0, 9, 1.6, p.col(.a)); band(1, 3.2, 1.6, p.col(.c)); band(2, 11, 1.6, p.col(.g)); band(3, 11.6, 1.6, p.col(.t))
    case .chip:
        for i in 0..<4 { one(i, p.ink.faint) }
        for (i, y) in [(0, CGFloat(3)), (0, 12), (1, 9), (2, 5.2), (2, 12.6), (3, 12)] { p.dot(xs[i] + w / 2, y, 0.95, p.ink.line) }
    case .y: for i in 0..<3 { one(i, p.ink.faint) }; one(3, p.build)
    case .capture:
        for i in 0..<4 { one(i, p.ink.faint) }
        band(0, 9, 4, p.col(.a)); band(2, 10, 3.4, p.col(.g))
    }
}

/// C. What the test is: a helix, a thin helix, a chip, the Y itself, a magnet.
func things(_ k: Kind, _ p: Pen) {
    func helix(_ rungs: [(CGFloat, NSColor)], _ strand: CGFloat) {
        // Two strands crossing twice, drawn upright: x = 8 ± 5·cos
        func x(_ y: CGFloat) -> CGFloat { 5.2 * cos((y - 0.8) / 14.4 * 2 * .pi) }
        for (y, color) in rungs { let d = abs(x(y)); p.line([CGPoint(x: 8 - d, y: y), CGPoint(x: 8 + d, y: y)], color, strand * 0.95) }
        for s in [CGFloat(1), -1] {
            p.line(stride(from: CGFloat(0.8), through: 15.2, by: 0.3).map { CGPoint(x: 8 + s * x($0), y: $0) }, p.ink.line, strand)
        }
    }
    switch k {
    case .wgs: helix([(1.7, p.col(.a)), (7, p.col(.c)), (9, p.col(.g)), (14.3, p.col(.t))], 1.7)
    case .lp: helix([(8, p.col(.c))], 0.95)
    case .chip:
        for v in [CGFloat(4.4), 8, 11.6] {
            p.bar(v - 0.6, 0.3, 1.2, 15.4, p.ink.line, r: 0.6); p.bar(0.3, v - 0.6, 15.4, 1.2, p.ink.line, r: 0.6)
        }
        p.bar(2.2, 2.2, 11.6, 11.6, p.ink.line, r: 2.2)
        for (x, y, b) in [(CGFloat(5.8), CGFloat(5.8), B.a), (10.2, 5.8, .c), (5.8, 10.2, .g), (10.2, 10.2, .t)] { p.dot(x, y, 1.6, p.col(b)) }
    case .y:
        p.line([CGPoint(x: 3.4, y: 2.2), CGPoint(x: 8, y: 7.4)], p.build, 3.4)
        p.line([CGPoint(x: 12.6, y: 2.2), CGPoint(x: 8, y: 7.4), CGPoint(x: 8, y: 13.8)], p.build, 3.4)
    case .capture:
        // A magnet: capture pulls the reads out with magnetic beads.
        p.c.setStrokeColor(p.ink.line.cgColor); p.c.setLineWidth(3.2); p.c.setLineCap(.butt)
        p.c.move(to: CGPoint(x: 3.2, y: 5.6)); p.c.addLine(to: CGPoint(x: 3.2, y: 9.4))
        p.c.addArc(center: CGPoint(x: 8, y: 9.4), radius: 4.8, startAngle: .pi, endAngle: 0, clockwise: true)
        p.c.addLine(to: CGPoint(x: 12.8, y: 5.6)); p.c.strokePath()
        p.bar(1.6, 2.6, 3.2, 3, p.col(.t), r: 0.4); p.bar(11.2, 2.6, 3.2, 3, p.col(.c), r: 0.4)
        p.bar(5.9, 2.6, 4.2, 1.9, p.col(.a), r: 0.95)
    }
}

/// D. The genome as a ring: how much of it was read.
func ring(_ k: Kind, _ p: Pen) {
    let r: CGFloat = 6, w: CGFloat = 3
    switch k {
    case .wgs: for (i, b) in B.allCases.enumerated() { p.arc(CGFloat(i) * 90 + 5, CGFloat(i) * 90 + 85, r, w, p.col(b)) }
    case .lp: for (i, b) in B.allCases.enumerated() { p.arc(CGFloat(i) * 90 + 8, CGFloat(i) * 90 + 82, r, 1.1, p.col(b)) }
    case .chip: for i in 0..<8 { let a = CGFloat(i) * .pi / 4; p.dot(8 + r * sin(a), 8 - r * cos(a), 1.35, i % 2 == 0 ? p.col(B.allCases[i / 2]) : p.ink.faint) }
    case .y: p.arc(0, 360, r, w, p.ink.faint); p.arc(312, 360, r, w, p.build)
    case .capture: p.arc(0, 360, r, 1.1, p.ink.faint); for (a, b) in [(CGFloat(20), B.a), (140, .c), (255, .g)] { p.arc(a, a + 42, r, w, p.col(b)) }
    }
}

let W: CGFloat = 1180, rowH: CGFloat = 132, top: CGFloat = 60, H = top + rowH * 5 + 16
func sheet(dark: Bool) -> CGImage {
    let s: CGFloat = 2
    let c = CGContext(data: nil, width: Int(W * s), height: Int(H * s), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: s, y: s); c.translateBy(x: 0, y: H); c.scaleBy(x: 1, y: -1)
    let ns = NSGraphicsContext(cgContext: c, flipped: true); NSGraphicsContext.current = ns
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    appearance.performAsCurrentDrawingAppearance {
        let bg = NSColor(white: dark ? 0.12 : 1, alpha: 1), panel = NSColor(white: dark ? 0.17 : 0.965, alpha: 1)
        let text = NSColor(white: dark ? 0.92 : 0.12, alpha: 1), dim = NSColor(white: dark ? 0.62 : 0.45, alpha: 1)
        c.setFillColor(bg.cgColor); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        let ink = FileSign.Ink.system(dark: dark)
        let build = ink.bases[.g]!
        func write(_ s: String, _ x: CGFloat, _ y: CGFloat, _ f: NSFont, _ color: NSColor) {
            NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: color]).draw(at: NSPoint(x: x, y: y))
        }
        func size(_ s: String, _ f: NSFont) -> CGFloat { NSAttributedString(string: s, attributes: [.font: f]).size().width }
        let pen = Pen(c: c, ink: ink, build: build)
        func sign(_ draw: (Kind, Pen) -> Void, _ k: Kind, _ x: CGFloat, _ y: CGFloat, _ side: CGFloat) {
            c.saveGState(); c.translateBy(x: x, y: y); c.scaleBy(x: side / 16, y: side / 16); draw(k, pen); c.restoreGState()
        }
        write("The drawing", 210, 22, font(13), dim); write("In a row of Previous Kits, real size", 800, 22, font(13), dim)
        let now: [NSColor] = [.systemPurple, NSColor.systemPurple.blended(withFraction: 0.45, of: .gray)!, .systemBrown, .systemOrange, .systemIndigo]
        let ideas: [(String, String, ((Kind, Pen) -> Void)?)] = [
            ("Now", "coloured words", nil),
            ("A  Depth", "how deep, and where,\nthe genome was read", depth),
            ("B  Chromosomes", "which of them,\nand how much", chromosomes),
            ("C  Things", "helix, thin helix, chip,\nthe Y, a magnet", things),
            ("D  Ring", "the genome as a ring", ring)]
        for (n, idea) in ideas.enumerated() {
            let y = top + CGFloat(n) * rowH
            c.setFillColor(panel.cgColor)
            c.addPath(CGPath(roundedRect: CGRect(x: 16, y: y, width: W - 32, height: rowH - 12), cornerWidth: 12, cornerHeight: 12, transform: nil)); c.fillPath()
            write(idea.0, 32, y + 14, font(17, true), text)
            for (i, l) in idea.1.split(separator: "\n").enumerated() { write(String(l), 32, y + 42 + CGFloat(i) * 18, font(13), dim) }
            for (i, k) in Kind.allCases.enumerated() {
                let x = 210 + CGFloat(i) * 112
                if let draw = idea.2 {
                    sign(draw, k, x + 8, y + 16, 56); write(k.word, x + 36 - size(k.word, font(14, true)) / 2, y + 84, font(14, true), text)
                } else {
                    write(k.word, x + 36 - size(k.word, font(18, true)) / 2, y + 44, font(18, true), now[i])
                }
                // Real size: a row as Previous Kits has it, a file's sign and the build beside.
                let ry = y + 10 + CGFloat(i) * 20, rx: CGFloat = 800
                write(["Kit one", "Kit two", "Kit three", "Kit four", "Kit five"][i], rx, ry, font(13), text)
                if let draw = idea.2 { sign(draw, k, rx + 70, ry + 3, 13); write(k.word, rx + 88, ry + 1, font(12, true), text) }
                else { write(k.word, rx + 70, ry + 1, font(12, true), now[i]) }
                let f: FileSign = [.fastq, .cram, .genotypes, .bam, .bam][i], fs: CGFloat = f == .fastq ? 11 : 13
                f.draw(in: c, rect: CGRect(x: rx + 172 + (13 - fs) / 2, y: ry + 3 + (13 - fs) / 2, width: fs, height: fs), ink: ink)
                write(["FASTQ", "CRAM", "TXT", "BAM", "BAM"][i], rx + 190, ry + 1, font(12), dim)
                let (b, bc): (String, NSColor) = [("T2T", ink.bases[.t]!), ("38", build), ("37", ink.bases[.c]!), ("38", build), ("37", ink.bases[.c]!)][i]
                write(b, rx + 244, ry + 1, font(12, true), bc)
                write(["31.2x", "1.1x", "", "52x", "4.0x"][i], rx + 276, ry + 1, font(12), dim)
            }
        }
    }
    return c.makeImage()!
}
for (name, dark) in [("light", false), ("dark", true)] {
    let rep = NSBitmapImageRep(cgImage: sheet(dark: dark))
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/kinds-\(name).png"))
}
