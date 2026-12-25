import GenACGTKit
import SwiftUI

/// The genome as one row of chromosomes (1–22, X, Y, MT, each as wide as it is long) filling as a step reads along it, in the
/// four letters' colours (`Nucleotide`, the person's idea, 19 November 2026): what is read stands as bands of A, C, G, T, solid
/// where done and light where being read now. A chromosome read whole keeps its own bands (one blend for all looked alike
/// everywhere and said nothing about the chromosome); its name turns primary. Shown only
/// for a step that truly goes chromosome by chromosome (`RunProgress.genome`), never for an alignment, whose reads come from
/// everywhere at once.
struct GenomeStrip: View {
    let genome: GenomeProgress

    /// Bars, then the chromosomes' names under those wide enough to hold one.
    nonisolated private static let barHeight: CGFloat = 12
    nonisolated private static let labelHeight: CGFloat = 12
    nonisolated private static let gap: CGFloat = 2

    /// The width of one letter's band.
    nonisolated private static let band: CGFloat = 3

    var body: some View {
        let colours = DNAStrands.colours
        // The reference's own bases where they can be read (`ReferenceBases`: one a megabase), else the pattern.
        let real: [String: [Nucleotide?]] = Dictionary(uniqueKeysWithValues: genome.chromosomes.compactMap { chromosome in
            ReferenceBases.shared.bases(assembly: genome.assembly, chromosome: chromosome.name).map { (chromosome.name, $0) }
        })
        Canvas { context, size in
            let layout = Self.layout(genome, width: size.width)
            let empty = Color(nsColor: .quaternaryLabelColor)
            for (chromosome, frame) in zip(genome.chromosomes, layout) {
                let shape = Capsule().path(in: frame)
                context.fill(shape, with: .color(empty))
                var bar = context
                bar.clip(to: shape)
                do {
                    func fill(_ spans: [ClosedRange<Int>], opacity: Double) {
                        // Neighbouring pieces as one stretch, in thin bands: the reference's real base at each band's place
                        // when its FASTA can be read, else A, C, G, T in a mixed order fixed by the band's place; either way a
                        // stretch that grows keeps the bands it had.
                        for span in Self.joined(spans) {
                            let from = frame.minX + frame.width * CGFloat(span.lowerBound - 1) / CGFloat(chromosome.length)
                            let to = max(from + 1, frame.minX + frame.width * CGFloat(span.upperBound) / CGFloat(chromosome.length))
                            var stripe = bar
                            stripe.clip(to: Path(CGRect(x: from, y: frame.minY, width: to - from, height: frame.height)))
                            var index = Int(((from - frame.minX) / Self.band).rounded(.down))
                            var x = frame.minX + CGFloat(index) * Self.band
                            // Both strands (`DNAStrands`, GenACGT's one rule for progress): the base on top, its partner
                            // under it, A with T and C with G, each a link of its own.
                            let row = (frame.height - 1) / 2
                            let samples = real[chromosome.name]
                            while x < to {
                                // The real base under this band's middle; a gap in the reference (N: a centromere, a
                                // telomere) stays the empty bar's grey.
                                let base: Nucleotide?
                                if let samples, !samples.isEmpty {
                                    let share = min(0.999_999, max(0, (x + Self.band / 2 - frame.minX) / frame.width))
                                    base = samples[Int(share * CGFloat(samples.count))]
                                } else {
                                    base = Nucleotide.allCases[Self.letter(chromosome.name, index)]
                                }
                                guard let base else { x += Self.band; index += 1; continue }
                                stripe.fill(Path(CGRect(x: x, y: frame.minY, width: Self.band - 0.5, height: row)),
                                            with: .color((colours[base] ?? .gray).opacity(opacity)))
                                stripe.fill(Path(CGRect(x: x, y: frame.minY + row + 1, width: Self.band - 0.5, height: row)),
                                            with: .color((colours[DNAStrands.partner(base)] ?? .gray).opacity(opacity)))
                                x += Self.band
                                index += 1
                            }
                        }
                    }
                    fill(chromosome.done, opacity: 1)
                    fill(chromosome.running, opacity: 0.4)
                }
                if frame.width >= 14 {
                    // Being read: primary; the others secondary (their bars say how far each is).
                    let label = Text(chromosome.name).font(.own(.caption2))
                        .foregroundStyle(chromosome.running.isEmpty ? .secondary : .primary)
                    context.draw(label, at: CGPoint(x: frame.midX, y: Self.barHeight + Self.labelHeight / 2 + Self.gap), anchor: .center)
                }
            }
        }
        .frame(height: Self.barHeight + Self.labelHeight + Self.gap)
        .accessibilityElement()
        .accessibilityLabel("Genome")
        .accessibilityValue(accessibilityText)
        .help(helpText)
    }

    /// Each chromosome's bar, as wide as its share of the genome, a gap between them; none narrower than the gap.
    nonisolated static func layout(_ genome: GenomeProgress, width: CGFloat) -> [CGRect] {
        let count = genome.chromosomes.count
        guard count > 0, genome.totalLength > 0 else { return [] }
        let room = max(0, width - gap * CGFloat(count - 1))
        var x: CGFloat = 0
        return genome.chromosomes.map { chromosome in
            let bar = max(gap, room * CGFloat(chromosome.length) / CGFloat(genome.totalLength))
            defer { x += bar + gap }
            return CGRect(x: x, y: 0, width: bar, height: barHeight)
        }
    }

    /// The letter (0…3: A, C, G, T) of a chromosome's band: a fixed mix (FNV-1a of its name and place), the same every frame.
    nonisolated static func letter(_ chromosome: String, _ index: Int) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in chromosome.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        for shift in stride(from: 0, to: 64, by: 8) { hash = (hash ^ UInt64((index >> shift) & 0xff)) &* 0x100000001b3 }
        return Int(hash >> 62)
    }

    /// Stretches that touch or overlap joined into one.
    nonisolated static func joined(_ spans: [ClosedRange<Int>]) -> [ClosedRange<Int>] {
        spans.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { result, span in
            if let last = result.last, span.lowerBound <= last.upperBound + 1 {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                result.append(span)
            }
        }
    }

    private var doneShare: Double {
        let total = genome.totalLength
        guard total > 0 else { return 0 }
        return genome.chromosomes.reduce(0) { $0 + $1.fraction * Double($1.length) } / Double(total)
    }

    private var accessibilityText: String {
        let done = "\(Int((doneShare * 100).rounded()))% of the genome done"
        return genome.currentText.map { "Reading \($0), \(done)" } ?? done
    }

    private var helpText: String {
        "The chromosomes as this step reads them, in the colours of A, C, G, T: solid is done, light is being read now"
            + (genome.assembly.map { ", on \($0)" } ?? "") + ". " + accessibilityText + "."
    }
}
