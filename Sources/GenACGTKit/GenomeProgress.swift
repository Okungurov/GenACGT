import Foundation

/// Where along the genome a step is, for a step that truly goes chromosome by chromosome: the whole-genome VCF's pieces
/// (each a stretch of one chromosome), read side by side. The main chromosomes (1–22, X, Y, MT) in karyotype order, each
/// with the stretches done and the ones being read now. A step that does not go along the genome (an alignment: a FASTQ's
/// reads come from everywhere at once) has none, so the picture never says more than is known.
public struct GenomeProgress: Sendable, Equatable {
    public struct Chromosome: Sendable, Equatable, Identifiable {
        public var id: String { name }
        /// "1"…"22", "X", "Y", "MT".
        public var name: String
        public var length: Int
        /// Stretches done and being read now, as base ranges (1-based, inclusive).
        public var done: [ClosedRange<Int>]
        public var running: [ClosedRange<Int>]

        /// The share of the chromosome done.
        public var fraction: Double {
            guard length > 0 else { return 0 }
            return Double(done.reduce(0) { $0 + $1.count }) / Double(length)
        }
    }

    public var chromosomes: [Chromosome]
    /// The build it is read on ("GRCh38"), for its colour; nil when not known.
    public var assembly: String?

    /// The chromosomes being read now, in order: "7", "8".
    public var current: [String] { chromosomes.filter { !$0.running.isEmpty }.map(\.name) }
    /// Every chromosome's bases together, for the bars' widths.
    public var totalLength: Int { chromosomes.reduce(0) { $0 + $1.length } }

    /// The picture of `regions` ("chr7:1-20000000", as `Pipelines.genomeRegions` writes them) as if they ended in order:
    /// pieces 0..<finished done and the next `parallel` being read (the snapshot's picture; a run passes its `PieceProgress`).
    public static func pieces(_ regions: [String], contigs: [Contig], finished: Int, parallel: Int, assembly: String? = nil) -> GenomeProgress {
        pieces(stretches: regions.compactMap(region).map { [$0] }, contigs: contigs, finished: finished, parallel: parallel, assembly: assembly)
    }

    /// A stretch of one chromosome: its name ("7", canonical) and bases.
    public typealias Stretch = (name: String, bases: ClosedRange<Int>)

    /// The same for pieces that each cover one or more stretches (a piece of ClinVar's sites can run from one chromosome
    /// into the next).
    public static func pieces(stretches: [[Stretch]], contigs: [Contig], finished: Int, parallel: Int, assembly: String? = nil) -> GenomeProgress {
        let done = 0..<min(finished, stretches.count)
        let running = done.upperBound..<min(stretches.count, done.upperBound + max(1, parallel))
        return pieces(stretches: stretches, contigs: contigs, progress: PieceProgress(total: stretches.count, done: Set(done), running: Set(running)),
                      assembly: assembly)
    }

    /// The picture of `regions` as the engine says they stand: pieces end in any order, the next starting as one ends.
    public static func pieces(_ regions: [String], contigs: [Contig], progress: PieceProgress, assembly: String? = nil) -> GenomeProgress {
        pieces(stretches: regions.compactMap(region).map { [$0] }, contigs: contigs, progress: progress, assembly: assembly)
    }

    public static func pieces(stretches: [[Stretch]], contigs: [Contig], progress: PieceProgress, assembly: String? = nil) -> GenomeProgress {
        let done = progress.done.filter { $0 < stretches.count }.sorted()
        let running = progress.running.filter { $0 < stretches.count }.sorted()
        var chromosomes: [Chromosome] = []
        for name in BuildDetector.primaryOrder {
            guard let contig = contigs.first(where: { BuildDetector.canonical($0.name) == name }), contig.length > 0 else { continue }
            func spans(_ indices: [Int]) -> [ClosedRange<Int>] {
                indices.flatMap { stretches[$0] }.filter { $0.name == name }.map(\.bases)
            }
            chromosomes.append(Chromosome(name: name, length: contig.length, done: spans(done), running: spans(running)))
        }
        return GenomeProgress(chromosomes: chromosomes, assembly: assembly)
    }

    /// What pieces of sites cover along the genome, each piece a run of (chromosome, position) lines in genome order: from
    /// where the piece before ended to its last site, and on to its chromosome's end when the next piece starts on another
    /// chromosome or none follows, so the pieces together cover the main chromosomes without gaps.
    public static func siteStretches(_ pieces: [[(chrom: String, position: Int)]], contigs: [Contig]) -> [[Stretch]] {
        var length: [String: Int] = [:]
        for contig in contigs { length[BuildDetector.canonical(contig.name)] = contig.length }
        var result: [[Stretch]] = []
        var at: (name: String, next: Int)? = nil  // where the next piece starts
        for (index, piece) in pieces.enumerated() {
            let sites = piece.map { (name: BuildDetector.canonical($0.chrom), position: $0.position) }
            guard let last = sites.last else { result.append([]); continue }
            let nextName = pieces.dropFirst(index + 1).first { !$0.isEmpty }.map { BuildDetector.canonical($0[0].chrom) }
            var stretches: [Stretch] = []
            // Each chromosome the piece touches, in order.
            var names: [String] = []
            for site in sites where names.last != site.name { names.append(site.name) }
            for name in names {
                guard let end = length[name], end > 0 else { continue }
                let from = at?.name == name ? at!.next : 1
                let to = name == last.name && nextName == name ? min(end, last.position) : end
                if from <= to { stretches.append((name, from...to)) }
                at = (name, to + 1)
            }
            result.append(stretches)
        }
        return result
    }

    /// "chr7:1-20000000" → ("7", 1...20000000); a whole contig ("chrY") is not a piece.
    static func region(_ text: String) -> (name: String, bases: ClosedRange<Int>)? {
        guard let colon = text.lastIndex(of: ":") else { return nil }
        let bounds = text[text.index(after: colon)...].split(separator: "-").compactMap { Int($0) }
        guard bounds.count == 2, bounds[0] <= bounds[1] else { return nil }
        return (BuildDetector.canonical(String(text[..<colon])), bounds[0]...bounds[1])
    }

    /// What it reads now, for the step's line: "chr7, chr8".
    public var currentText: String? {
        let names = current
        guard !names.isEmpty else { return nil }
        return names.map { "chr\($0)" }.joined(separator: ", ")
    }
}
