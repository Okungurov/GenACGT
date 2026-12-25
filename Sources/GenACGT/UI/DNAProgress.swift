import SwiftUI

/// GenACGT's one rule for progress (16 December 2026, the person's choice, the Live Activity's style A): a bar is a stretch
/// of real DNA, both strands of base pairs. The top strand is rCRS's first bases (the mitochondrion's reference, which the
/// Dock's reading starts from too), 5′→3′; under each base its partner, A with T and C with G. Every base is a link of its own
/// in its colour (`Palette.nucleotide`: A green, C blue, G orange, T red), never blended into the next; what is not done
/// yet shows dim, what is done lights, both strands together, and the edge moves smoothly, cutting a pair midway.
/// Every progress bar but the Dock's icon follows it; a share not known stays the system's moving bar.
enum DNAStrands {
    /// rCRS's first 100 bases.
    nonisolated static let top: [Nucleotide] =
        "GATCACAGGTCTATCACCCTATTAACCACTCACGGGAGCTCTCCATGCATTTGGTATTTTCGTCTGGGGGGTGTGCACGCGATAGCATTGCGAGACGCTG"
            .compactMap { Nucleotide(rawValue: String($0)) }

    nonisolated static func partner(_ base: Nucleotide) -> Nucleotide {
        switch base {
        case .a: .t
        case .t: .a
        case .c: .g
        case .g: .c
        }
    }

    /// The width of one pair and the gap after it, in points.
    nonisolated static let pairWidth: CGFloat = 5
    nonisolated static let pairGap: CGFloat = 1
    /// How strongly the pairs not done yet show.
    nonisolated static let dim: Double = 0.18

    /// Each letter's colour, read on the main actor and handed to `draw`, which runs in a Canvas's renderer.
    static var colours: [Nucleotide: Color] {
        Dictionary(uniqueKeysWithValues: Nucleotide.allCases.map { ($0, Palette.nucleotide($0)) })
    }

    /// Draws both strands across `rect`: lit up to `litTo` (an x in the same space), dim after it. `start` shifts which base
    /// the first pair is, so neighbouring bars don't all begin alike.
    /// `pair`: a pair's width and the gap after it; a gauge a few points wide takes narrower ones.
    nonisolated static func draw(in context: inout GraphicsContext, rect: CGRect, litTo: CGFloat, start: Int = 0,
                                 pair: (width: CGFloat, gap: CGFloat) = (pairWidth, pairGap), colours: [Nucleotide: Color]) {
        let rowGap: CGFloat = rect.height >= 6 ? 1 : 0
        let row = (rect.height - rowGap) / 2
        var x = rect.minX
        var index = start
        while x < rect.maxX {
            let width = min(pair.width, rect.maxX - x)
            let base = top[((index % top.count) + top.count) % top.count]
            for (y, letter) in [(rect.minY, base), (rect.minY + row + rowGap, partner(base))] {
                let cell = CGRect(x: x, y: y, width: width, height: row)
                let colour = colours[letter] ?? .gray
                if cell.maxX <= litTo {
                    context.fill(Path(cell), with: .color(colour))
                } else if cell.minX >= litTo {
                    context.fill(Path(cell), with: .color(colour.opacity(dim)))
                } else {
                    let lit = litTo - cell.minX
                    context.fill(Path(CGRect(x: cell.minX, y: cell.minY, width: lit, height: row)), with: .color(colour))
                    context.fill(Path(CGRect(x: litTo, y: cell.minY, width: cell.width - lit, height: row)),
                                 with: .color(colour.opacity(dim)))
                }
            }
            x += pair.width + pair.gap
            index += 1
        }
    }
}

/// A share done as DNA (`DNAStrands`); nil, a share not known, is the system's moving bar.
struct DNAProgressBar: View {
    let fraction: Double?
    var height: CGFloat = 8

    init(_ fraction: Double?, height: CGFloat = 8) {
        self.fraction = fraction
        self.height = height
    }

    var body: some View {
        if let fraction {
            let share = min(max(fraction, 0), 1)
            let colours = DNAStrands.colours
            Canvas { context, size in
                let rect = CGRect(origin: .zero, size: size)
                DNAStrands.draw(in: &context, rect: rect, litTo: size.width * share, colours: colours)
            }
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .clipShape(.rect(cornerRadius: 2))
            .accessibilityElement()
            .accessibilityLabel("Progress")
            .accessibilityValue("\(Int((share * 100).rounded()))%")
        } else {
            ProgressView().progressViewStyle(.linear)
        }
    }
}
