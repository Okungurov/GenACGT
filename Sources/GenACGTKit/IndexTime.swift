import Foundation

/// How long an aligner's index of a human reference takes to build, once per reference, from measured builds
/// (GRCh38.d1.vd1 on an M5 Pro with 24 GB, 11 November 2026). Each builder runs on one core, so the time follows
/// the Mac's single-core speed, and for minibwa its memory:
///   - minibwa's default builder holds the genome, both strands, and its suffix array at once (about 17 GB): with 64 GB
///     or more a few minutes; below that it swaps for an hour or more (T2T took 1 h 40 min at 24 GB).
///   - minibwa -l builds it in blocks: 33 to 34 minutes, at a peak of 10 to 12 GB (measured 14 November 2026 with
///     /usr/bin/time -l: GRCh38 9.8 GB, T2T 11.3 GB, hs37d5 11.9 GB; an earlier note here said 6 GB). On 24 GB swap
///     stays untouched; a 16 GB Mac is short of it, which is what a downloaded index is for (`IndexCatalog`). Only a
///     minibwa built with its GPL'd bwtgen has -l (Homebrew's is built gpl=0): `buildsInBlocks` tells.
///   - bwa index (BWT-SW): 33 minutes at a peak of 4.9 GB, where its own help says about an hour.
/// Both builders give the same bytes each time, and minibwa's two builders the same index as each other (T2T's
/// were built again from the official FASTA and compared), so a published index can be checked by building it.
public enum IndexTime {
    /// Memory from which minibwa's default builder fits without swapping.
    public static let roomyMemory: UInt64 = 64 << 30

    /// How the minibwa index is built on a Mac with this much memory: in blocks (-l) when the default builder would swap
    /// and this minibwa can.
    public static func minibwaInBlocks(memory: UInt64, minibwa: URL?) -> Bool {
        memory < roomyMemory && minibwa.map(buildsInBlocks) == true
    }

    /// Seconds for a human genome (3.1 Gbp); a smaller reference takes its share.
    public static func seconds(_ engine: AlignerEngine?, memory: UInt64, inBlocks: Bool) -> Double {
        switch engine {
        case nil: 60                                   // samtools faidx
        case .minibwa: memory >= roomyMemory ? 240 : inBlocks ? 2_250 : 6_000
        case .bwaMem: 2_100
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

    /// The minibwa that ships with the app (BundledResources/bin), or the one GENACGT_BIN_DIR points at.
    public static var bundledMinibwa: URL? {
        guard let folder = BinaryCatalog.locate(resourceURL: Bundle.main.resourceURL) else { return nil }
        return [folder.appending(path: "bin/minibwa"), folder.appending(path: "minibwa")]
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The minibwa index's time on this Mac, as a step, a check, or a button says it: "about 40 minutes".
    public static func minibwaText(minibwa: URL? = bundledMinibwa, memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> String {
        let blocks = minibwaInBlocks(memory: memory, minibwa: minibwa)
        return text(.minibwa, memory: memory, inBlocks: blocks) + (blocks || memory >= roomyMemory ? "" : ", using swap")
    }

    /// Whether this minibwa has -l: the GPL'd bwtgen's log text is in a binary built with it.
    public static func buildsInBlocks(_ minibwa: URL) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let known = probed[minibwa.path] { return known }
        let marker = Data("BWTIncConstructFromPacked".utf8)
        let found = (try? Data(contentsOf: minibwa, options: .mappedIfSafe))?.range(of: marker) != nil
        probed[minibwa.path] = found
        return found
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var probed: [String: Bool] = [:]
}
