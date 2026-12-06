import Foundation

/// Which aligner builds a BAM. GenACGT has its own pick (`pick`), the same for every build, and the person can choose
/// another in Build BAM, per build; a choice is held to what this copy of GenACGT can run:
///   - minibwa: every build, when bundled, and GenACGT's pick for each: on T2T too it reads YFull's markers as bwa mem
///     does, in a third of the time (docs/VALIDATION.md: HG002, and two MGI kits in docs/CANDIDATES.md).
///   - bwa mem: every build, always.
public enum AlignerChoice {
    /// The aligner of the T2T that the file for YFull is cut from (minibwa's candidates, or a small kit's every read):
    /// bwa mem, whatever is chosen for whole builds. In Y's repeats it places reads with more confidence (on PersonC 4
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

    /// GenACGT's own pick for every whole build (hg19, GRCh37, GRCh38, T2T-CHM13): minibwa when bundled, else bwa mem.
    /// Build BAM's choice per build can say bwa mem, and the T2T the file for YFull is cut from is always bwa mem's (`yfullEngine`).
    public static func pick(minibwaBundled: Bool) -> AlignerEngine { minibwaBundled ? .minibwa : .bwaMem }

    /// Every aligner, GenACGT's pick first, then the others in a fixed order; those that can't run say why.
    public static func options(minibwaBundled: Bool) -> [Option] {
        let pick = pick(minibwaBundled: minibwaBundled)
        let all: [Option] = [AlignerEngine.minibwa, .bwaMem].map { engine in
            Option(engine: engine, unavailable: whyNot(engine, minibwaBundled: minibwaBundled), isDefault: engine == pick)
        }
        return all.filter(\.isDefault) + all.filter { !$0.isDefault }
    }

    /// The aligner a build runs with: the person's choice when it can run here, else GenACGT's pick.
    public static func resolve(_ preferred: AlignerEngine?, minibwaBundled: Bool) -> AlignerEngine {
        if let preferred, whyNot(preferred, minibwaBundled: minibwaBundled) == nil { return preferred }
        return pick(minibwaBundled: minibwaBundled)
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
            "bwa mem’s successor by the same author: about three times faster here; against GIAB’s truth set its calls are as good as bwa mem’s."
        case .bwaMem:
            "The aligner clinical pipelines and GIAB’s benchmarks are built on: three times slower; it finds 0.1% more variants. The T2T for YFull is always its work."
        }
    }
}
