import Foundation

/// How long an aligner's index of a human reference takes to build, once per reference, from measured builds
/// (GRCh38.d1.vd1 on an M5 Pro with 24 GB, 11 November 2026). Each builder runs on one core, so the time follows
/// the Mac's single-core speed, and for minibwa its memory:
///   - minibwa's default builder (libsais) holds the genome, both strands, and its suffix array at once (about 17 GB): with 64 GB
///     or more a few minutes; below that it swaps for an hour or more (T2T took 1 h 40 min at 24 GB).
///   - `index -l` builds it in blocks. samtools-rs' minibwa has a builder of its own for it (MIT; the C's is bwtgen, GPL,
///     and GenACGT's C minibwa is built without it since 24 December 2026): 29 to 30 minutes at a peak of 8.6 to 8.8 GB
///     (GRCh38 and T2T, 16 December 2026), the same files byte for byte as the C's 33 to 34 minutes and 10 to 12 GB.
///     On 24 GB swap stays untouched; a 16 GB Mac is short of it, which is what a downloaded index is for (`IndexCatalog`).
///   - bwa-mem4's index of a human genome is not built on a user's Mac but downloaded (`BWAMem4.indexesHere`); the M5 took 9 minutes.
/// Both builders give the same bytes each time, and minibwa's two builders the same index as each other (T2T's
/// were built again from the official FASTA and compared), so a published index can be checked by building it.
public enum IndexTime {
    /// Memory from which minibwa's default builder fits without swapping.
    public static let roomyMemory: UInt64 = 64 << 30

    /// How the minibwa index is built on a Mac with this much memory: in blocks (-l) when the default builder would swap
    /// and samtools-rs' minibwa, which has them, is here.
    public static func minibwaInBlocks(memory: UInt64, port: URL?) -> Bool { memory < roomyMemory && port != nil }

    /// Seconds for a human genome (3.1 Gbp); a smaller reference takes its share.
    public static func seconds(_ engine: AlignerEngine?, memory: UInt64, inBlocks: Bool) -> Double {
        switch engine {
        case nil: 60                                   // samtools faidx
        case .minibwa: memory >= roomyMemory ? 240 : inBlocks ? 2_250 : 6_000
        case .bwaMem: 600
        }
    }

    /// "about 40 minutes", for the step's title and the buttons that start it.
    public static func text(_ engine: AlignerEngine?, memory: UInt64, inBlocks: Bool) -> String {
        let minutes = seconds(engine, memory: memory, inBlocks: inBlocks) / 60
        switch minutes {
        case ..<2: return "seconds"
        case ..<75: return "about \(Int(max(5, (minutes / 5).rounded() * 5))) minutes"
        default: return String(format: "about %.0f–%.0f hours", (minutes / 60).rounded(.down), (minutes / 60).rounded(.up))
        }
    }

    /// samtools-rs' minibwa in the app's BundledResources, or in the folder GENACGT_BIN_DIR points at.
    public static var bundledPort: URL? {
        BinaryCatalog.locate(resourceURL: Bundle.main.resourceURL).flatMap { SamtoolsRS.Port(in: $0)?.minibwa }
    }

    /// The minibwa index's time on this Mac, as a step, a check, or a button says it: "about 40 minutes".
    public static func minibwaText(port: URL? = bundledPort, memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> String {
        let blocks = minibwaInBlocks(memory: memory, port: port)
        return text(.minibwa, memory: memory, inBlocks: blocks) + (blocks || memory >= roomyMemory ? "" : ", using swap")
    }
}
