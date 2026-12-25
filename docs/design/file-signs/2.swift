import AppKit
import SwiftUI

/// GenACGT's own signs of the files it reads and makes (23 December 2026, the person's wish: signs in our own theme).
/// One small language: a read is a short bar, the reference a long line, an index a ruler's ticks, and colour is a base's
/// (A green, C blue, G orange, T red, as in the app's icon). So a sign says what the file holds: FASTQ, reads loose; BAM, reads
/// piled on the reference; CRAM, only where they differ from it; VCF, the line with a variant on it.
///
/// Drawn on a grid of 16 by 16, so that one point is one unit in a list and every edge falls on a pixel. The same drawing makes
/// Finder's document icons (`tools/file_signs.swift`): this file needs nothing else of the app.
enum FileSign: String, CaseIterable, Sendable {
    case fastq, sam, bam, cram, index, vcf, gvcf, genotypes, bed, fasta, report, record

    /// By the file's name, as people read it: ".vcf.gz" is a VCF, ".g.vcf.gz" a gVCF, ".bam.bai" an index. nil: a folder, an
    /// archive, or a kind GenACGT has nothing to say about (Finder's own icon then).
    init?(name: String) {
        var parts = name.lowercased().split(separator: ".").map(String.init)
        guard parts.count > 1 else { return nil }
        if ["gz", "bgz"].contains(parts.last), parts.count > 2 { parts.removeLast() }
        switch parts.last {
        case "fastq", "fq": self = .fastq
        case "sam": self = .sam
        case "bam": self = .bam
        case "cram": self = .cram
        case "bai", "crai", "csi", "tbi", "fai", "gzi": self = .index
        case "gvcf": self = .gvcf
        case "vcf": self = parts.dropLast().last == "g" ? .gvcf : .vcf
        case "txt", "csv", "tsv": self = Self.isRecord(parts) ? .record : .genotypes
        case "bed": self = .bed
        case "fasta", "fa", "fna": self = .fasta
        case "pdf": self = .report
        case "md5", "sha256", "log", "json", "html", "flagstat", "idxstats", "stats": self = .record
        default: return nil
        }
    }

    /// A text beside another file or about a run, not a chip's genotypes: "x.bam.flagstat.txt", "x.log.txt", "readme.txt".
    private static func isRecord(_ parts: [String]) -> Bool {
        parts.dropLast().contains { word in
            ["bam", "cram", "fastq", "fq", "vcf", "md5", "log", "flagstat", "idxstats", "stats", "readme"].contains(word)
        }
    }

    /// What Finder writes on the document's page.
    var label: String {
        switch self {
        case .genotypes: "TXT"
        case .index: "INDEX"
        case .report: "REPORT"
        case .record: "LOG"
        case .gvcf: "gVCF"
        default: rawValue.uppercased()
        }
    }

    // MARK: The drawing

    enum Base: CaseIterable { case a, c, g, t }

    struct Ink {
        var line: NSColor        // the reference
        var faint: NSColor       // what a file leaves out, or says in plain text
        var bases: [Base: NSColor]

        static func system(dark: Bool) -> Ink {
            let line: CGFloat = dark ? 0.78 : 0.36, faint: CGFloat = dark ? 0.42 : 0.76
            return Ink(line: NSColor(white: line, alpha: 1), faint: NSColor(white: faint, alpha: 1),
                       // macOS's system colours, light and dark, as `tools/icon_layers.py` has the light ones.
                       bases: dark ? [.a: rgb(0x32D74B), .c: rgb(0x0A84FF), .g: rgb(0xFF9F0A), .t: rgb(0xFF453A)]
                                   : [.a: rgb(0x28CD41), .c: rgb(0x007AFF), .g: rgb(0xFF9500), .t: rgb(0xFF3B30)])
        }

        private static func rgb(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }

    /// Reads piled on the reference: SAM, BAM, and CRAM share it, so the three read as one family.
    private static let pile: [(x: CGFloat, y: CGFloat, width: CGFloat, base: Base)] = [
        (4.5, 1, 7, .t),
        (1.5, 4.5, 6, .g), (8.5, 4.5, 6, .a),
        (0, 8, 7.5, .c), (8.5, 8, 7.5, .t),
    ]

    /// Draws the sign in `rect` of a context whose y goes down.
    func draw(in context: CGContext, rect: CGRect, ink: Ink) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / 16, y: rect.height / 16)

        func fill(_ color: NSColor) { context.setFillColor(color.cgColor) }
        func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ color: NSColor, height: CGFloat = 2.5, radius: CGFloat = 1.25) {
            fill(color)
            let radius = min(radius, width / 2, height / 2)
            context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: NSColor) {
            fill(color)
            context.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }
        func base(_ base: Base) -> NSColor { ink.bases[base]! }
        /// One bar in several bases' colours, its ends round.
        func strand(_ y: CGFloat, _ parts: [(CGFloat, Base)], height: CGFloat = 2.5) {
            context.saveGState()
            let whole = CGRect(x: 0, y: y, width: parts.map(\.0).reduce(0, +), height: height)
            context.addPath(CGPath(roundedRect: whole, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil))
            context.clip()
            var x: CGFloat = 0
            for (width, kind) in parts {
                fill(base(kind))
                context.fill(CGRect(x: x, y: y, width: width, height: height))
                x += width
            }
            context.restoreGState()
        }
        /// Variants stand on the line where they lie, each a base of its own.
        func variants() {
            for (x, y, kind) in [(CGFloat(2.5), CGFloat(6), Base.a), (8, 2.5, .t), (13.5, 7, .c)] {
                bar(x - 0.5, y, 1, ink.line, height: 12.5 - y, radius: 0)
                dot(x, y, 2.5, base(kind))
            }
        }

        switch self {
        case .fastq:
            bar(2, 1, 6, base(.a)); bar(10, 1, 5, base(.g))
            bar(0, 4.75, 5, base(.t)); bar(7, 4.75, 7, base(.c))
            bar(3, 8.5, 7, base(.g)); bar(12, 8.5, 4, base(.a))
            bar(0.5, 12.25, 5.5, base(.c)); bar(8, 12.25, 6, base(.t))
        case .sam:
            // Text: every base a letter of its own.
            for read in Self.pile {
                var x = read.x
                while x + 1.5 <= read.x + read.width + 0.01 {
                    bar(x, read.y + 0.5, 1.5, base(read.base), height: 1.5, radius: 0.3)
                    x += 2
                }
            }
            bar(0, 12, 16, ink.line, height: 2, radius: 1)
        case .bam:
            for read in Self.pile { bar(read.x, read.y, read.width, base(read.base)) }
            bar(0, 12, 16, ink.line, height: 2, radius: 1)
        case .cram:
            for read in Self.pile { bar(read.x, read.y, read.width, ink.faint) }
            bar(9, 1, 2.5, base(.t), radius: 0.5)
            bar(3.5, 4.5, 2.5, base(.a), radius: 0.5)
            bar(11.5, 8, 2.5, base(.c), radius: 0.5)
            bar(0, 12, 16, ink.line, height: 2, radius: 1)
        case .index:
            bar(0, 11.5, 16, ink.line, height: 1.5, radius: 0.5)
            for (step, x) in stride(from: CGFloat(0), through: 14.5, by: 3.625).enumerated() {
                let height: CGFloat = step.isMultiple(of: 2) ? 7 : 4
                bar(x, 12 - height, 1.5, ink.line, height: height, radius: 0.5)
            }
        case .vcf:
            variants()
            bar(0, 12, 16, ink.line, height: 2, radius: 1)
        case .gvcf:
            variants()
            strand(11.5, [(4, .g), (4, .c), (4, .a), (4, .t)], height: 3)
        case .genotypes:
            for (y, one, two) in [(CGFloat(3), Base.a, Base.g), (8, .c, .c), (13, .t, .a)] {
                bar(0, y - 0.75, 6, ink.line, height: 1.5, radius: 0.75)
                dot(9.25, y, 1.75, base(one)); dot(14, y, 1.75, base(two))
            }
        case .bed:
            bar(0, 7.25, 16, ink.line, height: 1.5, radius: 0.75)
            for (x, width) in [(CGFloat(0), CGFloat(3)), (5, 6), (13, 2.5)] { bar(x, 5, width, base(.c), height: 6, radius: 0.75) }
        case .fasta:
            strand(1, [(3, .a), (5, .c), (4, .t), (4, .g)])
            strand(4.75, [(5, .g), (3, .a), (3, .c), (5, .t)])
            strand(8.5, [(4, .c), (4, .t), (5, .g), (3, .a)])
            strand(12.25, [(3, .t), (4, .g), (3, .a)])
        case .report:
            context.setStrokeColor(ink.line.cgColor)
            context.setLineWidth(1.5)
            context.addPath(CGPath(roundedRect: CGRect(x: 2.25, y: 0.75, width: 11.5, height: 14.5), cornerWidth: 2, cornerHeight: 2, transform: nil))
            context.strokePath()
            for (x, kind) in zip([CGFloat(4.5), 6.5, 8.5, 10.5], Base.allCases) { bar(x, 3.75, 1.5, base(kind), height: 1.5, radius: 0.75) }
            for (y, width) in [(CGFloat(7.25), CGFloat(7)), (9.5, 7), (11.75, 4.5)] { bar(4.5, y, width, ink.line, height: 1.25, radius: 0.6) }
        case .record:
            for (y, width) in [(CGFloat(1.75), CGFloat(14)), (5.25, 9), (8.75, 12), (12.25, 6)] { bar(1, y, width, ink.faint, height: 1.75, radius: 0.85) }
        }
    }
}

/// A file's sign in a list, as high as its text.
struct FileSignView: View {
    let sign: FileSign
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            context.withCGContext { sign.draw(in: $0, rect: CGRect(origin: .zero, size: size), ink: .system(dark: scheme == .dark)) }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)  // the row's Contents says what the file is
    }
}
