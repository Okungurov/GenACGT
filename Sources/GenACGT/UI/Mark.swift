import AppKit
import SwiftUI

/// GenACGT's own signs of what is not a file: the haplogroup, the export, the Y chromosome, mtDNA, making, and showing in the Finder
/// (23 December 2026, from three sets each, `docs/design/marks/`). The language is the files' (`FileSign`): a read is a bar, the
/// reference a line, colour a base's. The tree's tips are bases; an export is a read leaving the reference; the Y and the
/// mitochondrion, a ring as it is, each carry one mutation. Making is a read coming down into its place (instead of a hammer);
/// what shows a file in the Finder is a window that smiles, two reads for its eyes, grey while no folder is chosen.
enum Mark: String, CaseIterable, Sendable {
    case haplogroup, export, y, mt, make, finder, noFolder

    /// Draws the mark in `rect` of a context whose y goes down, on a grid of 16 by 16.
    func draw(in context: CGContext, rect: CGRect, ink: FileSign.Ink) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / 16, y: rect.height / 16)
        context.setLineJoin(.round)

        func base(_ base: FileSign.Base) -> NSColor { ink.bases[base]! }
        func path(_ points: [(CGFloat, CGFloat)], _ width: CGFloat, _ color: NSColor, cap: CGLineCap = .round) {
            context.setLineCap(cap)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(width)
            context.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            context.strokePath()
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: NSColor) {
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }

        switch self {
        case .haplogroup:
            path([(8, 15), (8, 11)], 1.5, ink.line)
            path([(3, 4), (3, 7), (8, 11), (11, 8), (8.25, 4)], 1.5, ink.line)
            path([(11, 8), (13.5, 4)], 1.5, ink.line)
            dot(3, 3.5, 2.25, base(.a)); dot(8.25, 3, 2.25, base(.t)); dot(13.5, 3.5, 2.25, base(.c))
        case .export:
            path([(8, 10), (8, 2)], 2, base(.c))
            path([(4.75, 5), (8, 1.75), (11.25, 5)], 2, base(.c))
            path([(1.125, 10.625), (4.375, 10.625)], 2.25, ink.faint)
            path([(11.625, 10.625), (14.875, 10.625)], 2.25, ink.faint)
            path([(1, 14), (15, 14)], 2, ink.line)
        case .y:
            path([(3.5, 2.5), (8, 7.5), (12.5, 2.5)], 3, ink.line)
            path([(8, 7.5), (8, 13.75)], 3, ink.line)
            path([(8, 9.25), (8, 12)], 3, base(.c), cap: .butt)
        case .mt:
            context.setLineWidth(3)
            context.setStrokeColor(ink.line.cgColor)
            context.strokeEllipse(in: CGRect(x: 2.25, y: 2.25, width: 11.5, height: 11.5))
            context.setLineCap(.butt)
            context.setStrokeColor(base(.t).cgColor)
            context.addArc(center: CGPoint(x: 8, y: 8), radius: 5.75, startAngle: -75 * .pi / 180, endAngle: -25 * .pi / 180, clockwise: false)
            context.strokePath()
        case .make:
            path([(5.75, 2.5), (10.25, 2.5)], 3, base(.g))
            path([(5.75, 6), (8, 8), (10.25, 6)], 1.75, base(.g))
            path([(1.125, 10.625), (2.375, 10.625)], 2.25, ink.faint)
            path([(13.625, 10.625), (14.875, 10.625)], 2.25, ink.faint)
            path([(1, 14), (15, 14)], 2, ink.line)
        case .finder, .noFolder:
            context.addPath(CGPath(roundedRect: CGRect(x: 1.25, y: 1.25, width: 13.5, height: 13.5), cornerWidth: 3.25, cornerHeight: 3.25, transform: nil))
            context.setLineWidth(1.5)
            context.setStrokeColor(ink.line.cgColor)
            context.strokePath()
            path([(5, 5.45), (5, 6.8)], 1.9, self == .finder ? base(.c) : ink.faint)
            path([(11, 5.45), (11, 6.8)], 1.9, self == .finder ? base(.t) : ink.faint)
            path([(8.2, 6.6), (7.2, 9.1), (8.6, 9.1)], 1.2, ink.line)
            context.move(to: CGPoint(x: 4, y: 10.75))
            context.addQuadCurve(to: CGPoint(x: 12, y: 10.75), control: CGPoint(x: 8, y: 13.5))
            context.setLineWidth(1.5)
            context.setStrokeColor(ink.line.cgColor)
            context.strokePath()
        }
    }
}

/// What a test read, as the genome drawn in a ring (23 December 2026, the person's choice of four sets, `docs/design/test-kinds/`):
/// a genome is the whole ring in four bases, a low-pass genome the same ring thin, a chip a ring of dots, a Y test the ring grey
/// but for one piece in its reference's colour, a capture three pieces on a thin ring, a genome the lab cut the Y or MT out of
/// the ring with a piece gone. The Y's piece and the piece cut out are the same one, just before the top.
enum TestSign: Hashable, Sendable {
    /// A Y test's `Base` is its reference's letter (GRCh38 G, T2T T, GRCh37 C); nil, the reference is not known: grey.
    case genome, lowPass, chip, y(FileSign.Base?), capture, cutOut

    /// Draws the sign in `rect` of a context whose y goes down, on a grid of 16 by 16.
    func draw(in context: CGContext, rect: CGRect, ink: FileSign.Ink) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / 16, y: rect.height / 16)

        let thick: CGFloat = 3, thin: CGFloat = 1.1, radius: CGFloat = 6
        func base(_ base: FileSign.Base) -> NSColor { ink.bases[base]! }
        /// A piece of the ring, in degrees from the top, clockwise.
        func arc(_ from: CGFloat, _ to: CGFloat, _ width: CGFloat, _ color: NSColor) {
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(width)
            context.setLineCap(.butt)
            context.addArc(center: CGPoint(x: 8, y: 8), radius: radius, startAngle: (from - 90) * .pi / 180, endAngle: (to - 90) * .pi / 180, clockwise: false)
            context.strokePath()
        }

        switch self {
        case .genome:
            arc(5, 85, thick, base(.a)); arc(95, 175, thick, base(.c)); arc(185, 265, thick, base(.g)); arc(275, 355, thick, base(.t))
        case .lowPass:
            arc(8, 82, thin, base(.a)); arc(98, 172, thin, base(.c)); arc(188, 262, thin, base(.g)); arc(278, 352, thin, base(.t))
        case .chip:
            for (index, color) in [base(.a), ink.faint, base(.c), ink.faint, base(.g), ink.faint, base(.t), ink.faint].enumerated() {
                let angle = CGFloat(index) * .pi / 4, dot: CGFloat = 1.35
                context.setFillColor(color.cgColor)
                context.fillEllipse(in: CGRect(x: 8 + radius * sin(angle) - dot, y: 8 - radius * cos(angle) - dot, width: dot * 2, height: dot * 2))
            }
        case .y(let reference):
            arc(0, 312, thick, ink.faint); arc(312, 360, thick, reference.map(base) ?? ink.line)
        case .capture:
            arc(0, 360, thin, ink.faint)
            arc(20, 62, thick, base(.a)); arc(140, 182, thick, base(.c)); arc(255, 297, thick, base(.g))
        case .cutOut:
            arc(5, 85, thick, base(.a)); arc(95, 175, thick, base(.c)); arc(185, 265, thick, base(.g)); arc(275, 307, thick, base(.t))
        }
    }
}

/// A sign of GenACGT's own at any size: a file's, a mark, or a test's. The words beside it say what it is, so VoiceOver skips it.
struct SignView: View {
    enum Sign { case file(FileSign), mark(Mark), test(TestSign) }

    let sign: Sign
    let side: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let ink = FileSign.Ink.system(dark: scheme == .dark), rect = CGRect(origin: .zero, size: size)
            context.withCGContext {
                switch sign {
                case .file(let file): file.draw(in: $0, rect: rect, ink: ink)
                case .mark(let mark): mark.draw(in: $0, rect: rect, ink: ink)
                case .test(let test): test.draw(in: $0, rect: rect, ink: ink)
                }
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}
