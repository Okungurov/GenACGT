import Foundation

/// Which aligner builds a BAM. GenACGT has its own pick for each build (`pick`), and the person can choose another in
/// Build CRAM with ⌥ held, for that build alone; a choice is held to what this copy of GenACGT can run:
///   - minibwa: every build, when bundled; GenACGT's pick for GRCh38.
///   - bwa-mem4, bwa mem's own records: GRCh38 and T2T, whose indexes GenACGT has ready to download; GenACGT's pick for
///     T2T (25 December 2026, the person's word: 38 by minibwa, T2T by bwa-mem4), whose Y goes to YFull.
public enum AlignerChoice {
    /// The aligner of the T2T that the file for YFull is cut from (minibwa's candidates, or a small kit's every read):
    /// bwa mem's records (bwa-mem4), whatever is chosen for whole builds. In Y's repeats it places reads with more confidence (on PersonC 4
    /// markers under 4 reads at MAPQ 20+ against 28), the candidates take it 12 minutes, and YFull's filters are not known.
    public static let yfullEngine: AlignerEngine = .bwaMem

    public struct Option: Sendable, Equatable, Identifiable {
        public var engine: AlignerEngine
        /// Why it can't run this build here, in a sentence; nil when it can.
        public var unavailable: String?
        /// GenACGT's own pick for this build on this Mac.
        public var isDefault: Bool
        public var id: String { engine.rawValue }
        public var isAvailable: Bool { unavailable == nil }
    }

    /// GenACGT's own pick for a whole build: bwa-mem4 for T2T, minibwa for the others when it is bundled.
    /// The T2T the file for YFull is cut from is always bwa-mem4's work (`yfullEngine`).
    public static func pick(for build: GenomeBuild?, minibwaBundled: Bool) -> AlignerEngine { build != .t2t && minibwaBundled ? .minibwa : .bwaMem }

    /// Every aligner, GenACGT's pick first, then the others in a fixed order; those that can't run say why.
    public static func options(for build: GenomeBuild?, minibwaBundled: Bool) -> [Option] {
        let pick = pick(for: build, minibwaBundled: minibwaBundled)
        let all: [Option] = [AlignerEngine.minibwa, .bwaMem].map { engine in
            Option(engine: engine, unavailable: whyNot(engine, minibwaBundled: minibwaBundled), isDefault: engine == pick)
        }
        return all.filter(\.isDefault) + all.filter { !$0.isDefault }
    }

    /// The aligner a build runs with: the person's choice when it can run here, else GenACGT's pick.
    public static func resolve(_ preferred: AlignerEngine?, for build: GenomeBuild?, minibwaBundled: Bool) -> AlignerEngine {
        if let preferred, whyNot(preferred, minibwaBundled: minibwaBundled) == nil { return preferred }
        return pick(for: build, minibwaBundled: minibwaBundled)
    }

    static func whyNot(_ engine: AlignerEngine, minibwaBundled: Bool) -> String? {
        engine == .minibwa && !minibwaBundled ? "minibwa is not bundled with this copy of GenACGT." : nil
    }
}

extension AlignerEngine {
    /// What the aligner is, in a sentence, for the person choosing.
    public var about: String {
        switch self {
        case .minibwa:
            "bwa mem’s successor by the same author, and the faster of the two: against GIAB’s truth set its calls are as good as bwa mem’s."
        case .bwaMem:
            "bwa mem in Rust, with the same records to the byte: the aligner clinical pipelines and GIAB’s benchmarks are built on. About a tenth slower; it finds 0.1% more variants. The T2T of the haplogroup data is always its work. For GRCh38 and T2T."
        }
    }
}
