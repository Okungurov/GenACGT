import AppKit
import SwiftUI

/// GenACGT's own signs of the files it reads and makes (23 December 2026, the person's wish: signs in our own theme).
/// One small language: a read is a short bar, the reference a long line, an index a ruler's ticks, and colour is a base's
/// (A green, C blue, G orange, T red, as in the app's icon). FASTQ is the tracks of loose reads the others are made of; SAM, BAM,
/// and CRAM are the same reads piled on the reference, and as fat as the file is (the person's logic): SAM, plain text, the
/// fattest; BAM leaner; CRAM pressed flat. VCF, variants standing on the line. And the smaller the file, the less colour in its
/// sign (the person's too): every read of a SAM, three of a BAM, two thin ones of a CRAM, one base of a VCF, none of an index.
///
/// Drawn on a grid of 16 by 16. The same drawing makes Finder's document icons (`tools/file_signs.swift`): this file needs nothing
/// else of the app.
enum FileSign: String, CaseIterable, Sendable {
    case fastq, sam, bam, cram, index, vcf, gvcf, genotypes, bed, fasta, report, record

    /// By the file's name, as people read it: ".vcf.gz" is a VCF, ".g.vcf.gz" a gVCF, ".bam.bai" an index. nil: a folder, an
    /// archive, or a kind GenACGT has nothing to say about (Finder's own icon then). A text is a record here; whether it is a
    /// chip's genotypes only its first lines say (`TextFileKind`), so the list decides that.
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
        case "bed": self = .bed
        case "fasta", "fa", "fna": self = .fasta
        case "pdf": self = .report
        case "txt", "csv", "tsv", "md5", "sha256", "log", "json", "html", "flagstat", "idxstats", "stats": self = .record
        default: return nil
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

    /// The reads piled on the reference, three rows of them: the same pile in SAM, BAM, and CRAM. `rank`: which keep their
    /// colour the longest as the file gets smaller.
    private static let pile: [[(x: CGFloat, width: CGFloat, base: Base, rank: Int)]] = [
        [(4, 7.5, .t, 1)], [(1.5, 6, .g, 4), (8.5, 6, .a, 3)], [(0, 7.5, .c, 2), (8.5, 7.5, .t, 5)],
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
        /// One bar of several parts, each in its base's colour or none, its ends round.
        func strand(_ y: CGFloat, _ parts: [(CGFloat, Base?)], height: CGFloat = 2.5) {
            context.saveGState()
            let whole = CGRect(x: 0, y: y, width: parts.map(\.0).reduce(0, +), height: height)
            context.addPath(CGPath(roundedRect: whole, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil))
            context.clip()
            var x: CGFloat = 0
            for (width, kind) in parts {
                fill(kind.map(base) ?? ink.faint)
                context.fill(CGRect(x: x, y: y, width: width, height: height))
                x += width
            }
            context.restoreGState()
        }
        /// The pile, its rows as high as asked and so many of its reads in colour, in the middle of the sign.
        func pile(read: CGFloat, gap: CGFloat, line: CGFloat, coloured: Int) {
            var y = (16 - 3 * (read + gap) - line) / 2
            for row in Self.pile {
                for part in row { bar(part.x, y, part.width, part.rank <= coloured ? base(part.base) : ink.faint, height: read, radius: read / 2) }
                y += read + gap
            }
            bar(0, y, 16, ink.line, height: line, radius: line / 2)
        }
        /// Variants stand on the line where they lie, one of them in its base's colour.
        func variants() {
            for (x, y, color) in [(CGFloat(2.5), CGFloat(6), ink.faint), (8, 2.5, base(.t)), (13.5, 7, ink.faint)] {
                bar(x - 0.5, y, 1, ink.line, height: 12.5 - y, radius: 0)
                dot(x, y, 2.5, color)
            }
        }

        switch self {
        case .fastq:
            bar(2, 1, 6, base(.a)); bar(10, 1, 5, base(.g))
            bar(0, 4.75, 5, base(.t)); bar(7, 4.75, 7, base(.c))
            bar(3, 8.5, 7, base(.g)); bar(12, 8.5, 4, base(.a))
            bar(0.5, 12.25, 5.5, base(.c)); bar(8, 12.25, 6, base(.t))
        case .sam: pile(read: 3.5, gap: 0.5, line: 3, coloured: 5)
        case .bam: pile(read: 2.25, gap: 0.75, line: 2, coloured: 3)
        case .cram: pile(read: 1.25, gap: 0.5, line: 1.25, coloured: 2)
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
            strand(11.5, [(4, .g), (4, nil), (4, .c), (4, nil)], height: 3)
        case .genotypes:
            for (y, one, two) in [(CGFloat(3), ink.faint, ink.faint), (8, base(.a), base(.g)), (13, ink.faint, ink.faint)] {
                bar(0, y - 0.75, 6, ink.line, height: 1.5, radius: 0.75)
                dot(9.25, y, 1.75, one); dot(14, y, 1.75, two)
            }
        case .bed:
            // Regions marked out on the reference.
            bar(0.5, 6, 5, ink.faint, height: 5, radius: 1); bar(7, 6, 3, base(.c), height: 5, radius: 1); bar(11.5, 6, 4, ink.faint, height: 5, radius: 1)
            bar(0, 12, 16, ink.line, height: 2, radius: 1)
        case .fasta:
            strand(1, [(3, nil), (3, .a), (10, nil)])
            strand(4.75, [(9, nil), (3, .c), (4, nil)])
            strand(8.5, [(5, nil), (3, .g), (8, nil)])
            strand(12.25, [(6, nil), (3, .t)])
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

/// A file's sign in a list, no louder than the 37, 38, and T2T beside it (the person's, 23 December 2026: at 16 points a FASTQ's
/// stood out of its row): the signs that fill their grid from top to bottom are drawn smaller than the flat ones.
struct FileSignView: View {
    let sign: FileSign
    @Environment(\.colorScheme) private var scheme

    private static let slot: CGFloat = 13

    private var side: CGFloat {
        switch sign {
        case .fastq, .sam, .vcf, .gvcf, .fasta, .report: 11
        case .bam, .cram, .index, .genotypes, .bed, .record: Self.slot
        }
    }

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
            context.withCGContext { sign.draw(in: $0, rect: rect, ink: .system(dark: scheme == .dark)) }
        }
        .frame(width: Self.slot, height: Self.slot)
        .accessibilityHidden(true)  // the row's Contents says what the file is
    }
}
