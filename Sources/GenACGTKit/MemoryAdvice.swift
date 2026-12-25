import Foundation

/// The memory another app holds (its own process and the helpers it is responsible for: Safari's web pages).
public struct AppMemory: Sendable, Equatable {
    public var name: String
    public var bytes: Int64
    public init(name: String, bytes: Int64) {
        self.name = name
        self.bytes = bytes
    }
}

/// Whether other apps hold enough of a small Mac's memory to slow a whole-genome build, said before it starts (the Build CRAM
/// sheet) and at the top of its log. GenACGT never quits them: the person decides.
///
/// Measured on an M1 Pro with 16 GB (28 November 2026, the same 57 GB FASTQ to T2T with minibwa, Temp on the internal disk):
/// aligning took 1.34 minutes per gigabase with little else open and 2.18 with Safari and the Claude app open, when 8.7 GB sat
/// in macOS's memory compressor (2.2 GB once they were quit) and `kernel_task` took about 270% of the processor. minibwa's
/// T2T index peaks at 7.8 GB on its own.
public enum MemoryAdvice {
    /// How much longer the build took with the other apps open: 2.18 against 1.34 minutes per gigabase.
    public static let measuredSlowdown = 2.18 / 1.34 - 1
    /// Macs with this much memory or more were never seen compressing under a build.
    public static let enoughMemory: UInt64 = 32 << 30
    /// What the build itself holds: minibwa's T2T index peaked at 7.8 GB on the M1 (GRCh38's is about the same).
    public static let buildPeak: Int64 = 8_000_000_000
    /// What macOS and the build's file cache (an 83 GB BAM written, a 57 GB FASTQ read) want besides.
    public static let systemReserve: Int64 = 6_000_000_000
    /// Never less than this is worth a word.
    public static let worthSaying: Int64 = 1_500_000_000

    /// The other apps' memory above which the build no longer has room: about 3 GB on a 16 GB Mac, 12 GB on 24 GB.
    public static func roomForOthers(memory: UInt64) -> Int64 {
        max(worthSaying, Int64(memory) - buildPeak - systemReserve)
    }
    /// Apps holding less than this are not named.
    public static let named: Int64 = 300_000_000

    /// The apps worth naming, the biggest first, and their total; nil when the Mac has memory enough or they hold little.
    public static func heavyApps(memory: UInt64, others: [AppMemory]) -> (apps: [AppMemory], total: Int64)? {
        guard memory < enoughMemory else { return nil }
        let apps = others.filter { $0.bytes >= named }.sorted { $0.bytes > $1.bytes }
        let total = apps.reduce(0) { $0 + $1.bytes }
        guard total > roomForOthers(memory: memory) else { return nil }
        return (apps, total)
    }

    /// One sentence for the sheet and the log, or nil.
    public static func advice(memory: UInt64, others: [AppMemory]) -> String? {
        guard let heavy = heavyApps(memory: memory, others: others) else { return nil }
        let size = { (bytes: Int64) in bytes.formatted(.byteCount(style: .memory)) }
        let shown = heavy.apps.prefix(4).map { "\($0.name) \(size($0.bytes))" }.joined(separator: ", ")
        let more = heavy.apps.count > 4 ? " and \(heavy.apps.count - 4) more" : ""
        let percent = Int((measuredSlowdown * 100 / 10).rounded()) * 10
        return "Other apps hold \(size(heavy.total)) of this Mac’s \(size(Int64(memory))) (\(shown)\(more)). "
            + "While a build runs, macOS then compresses memory: on an M1 Pro with 16 GB that made a build take about \(percent)% longer. "
            + "Quitting them before the build makes it fastest."
    }
}
