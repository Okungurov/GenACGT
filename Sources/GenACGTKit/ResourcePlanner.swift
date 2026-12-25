import Foundation

public enum MemoryPressure: Int, Comparable, Sendable {
    case normal, warning, critical
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Threads and memory the pipeline gets, and why it got less than it asked for.
public struct ResourcePlan: Sendable, Equatable {
    public enum Limit: Sendable, Equatable {
        /// Fewer threads than cores, so every thread has its memory.
        case memory(maxThreads: Int)
        case pressureWarning
        case pressureCritical
    }

    public var threads: Int
    public var totalCores: Int
    /// Memory the pipeline may use, after the reserve for macOS and other apps.
    public var memoryBudget: UInt64
    /// Memory kept free for macOS and other apps.
    public var memoryReserve: UInt64
    /// Buffer per sort thread, like `samtools sort -m`.
    public var sortMemoryPerThread: UInt64
    public var limits: [Limit]

    /// `samtools sort -m` value, in whole megabytes: "1024M".
    public var sortMemoryArgument: String { "\(sortMemoryPerThread / ResourcePlanner.mib)M" }
}

/// Turns the hardware and memory right now into a plan: every core (a run's tools take a lower priority, `PipelinePlan.lowPriority`,
/// so the Mac stays the person's; a Turbo at normal priority took the same time and is gone since 26 November 2026).
/// The RAM guard lives here: a reserve that is never handed out, a live cap
/// from free memory, and a step down under pressure.
public enum ResourcePlanner {
    public static let mib: UInt64 = 1 << 20
    public static let gib: UInt64 = 1 << 30

    /// Never hand out the larger of 4 GB or 20 % of installed memory.
    public static let reserveFloor: UInt64 = 4 * gib
    public static let reserveFraction = 0.20
    /// Keep this much of the memory that is free right now untouched.
    public static let liveHeadroom: UInt64 = 1 * gib
    /// Memory one worker thread needs when a step gives no figure (samtools, bcftools jobs).
    /// Sort buffers are sized from what is left, so this is a floor, not the buffer.
    public static let defaultMemoryPerThread: UInt64 = 512 * mib
    public static let minSortMemory: UInt64 = 256 * mib
    public static let maxSortMemory: UInt64 = 4 * gib

    /// A sort that runs beside the aligner (a parts build sorts part i-1 while part i aligns) gets at most this per thread: on an M5 Pro, 17
    /// minibwa threads beside a sort of 8 threads took 46 s with 256 MB each, 51 s with 384, 54 s with 512, 73 to 99 s with 768, against 45 s alone;
    /// on a 16 GB M1 Pro 8 × 768 MB beside the index swapped 6.5 GB (docs/PERFORMANCE.md, tools/bench_build.sh). The sort writes more temporary
    /// files instead, and it is hidden behind the alignment.
    public static let besideAlignerSortMemory: UInt64 = 256 * mib

    /// `samtools sort -m` for a sort beside the aligner: the plan's buffer, never over `besideAlignerSortMemory`.
    public static func besideAlignerSortArgument(_ plan: ResourcePlan) -> String {
        "\(min(plan.sortMemoryPerThread, besideAlignerSortMemory) / mib)M"
    }

    public static func reserve(for physical: UInt64) -> UInt64 {
        min(physical, max(reserveFloor, UInt64(Double(physical) * reserveFraction)))
    }

    /// One read batch (`-K 100000000`, about 100 Mbp) and the fixmate/view pipe: the same size at any thread count.
    public static let alignerBatchMemory: UInt64 = 1 * gib
    /// What one more aligner thread costs on top of the batch (bwa-mem4, minibwa thread buffers).
    public static let alignerMemoryPerThread: UInt64 = 64 * mib

    /// Threads and memory while the aligner runs. The index and one read batch are fixed memory;
    /// threads cost little each, so a run is not cut to a few cores by the index alone.
    public static func alignmentPlan(profile: HardwareProfile, memory: MemorySnapshot? = nil, indexBytes: UInt64) -> ResourcePlan {
        plan(profile: profile, memory: memory, memoryPerThread: alignerMemoryPerThread, fixedMemory: indexBytes + alignerBatchMemory)
    }

    /// Heat is left to the fans and macOS, which lowers clock speeds itself: only memory changes the plan.
    public static func plan(
        profile: HardwareProfile,
        memory: MemorySnapshot? = nil,
        memoryPerThread: UInt64 = defaultMemoryPerThread,
        fixedMemory: UInt64 = 0
    ) -> ResourcePlan {
        var limits: [ResourcePlan.Limit] = []
        let pressure = memory?.pressure ?? .normal

        // Memory budget: installed minus the reserve, never more than what is free now.
        let reserve = reserve(for: profile.physicalMemory)
        var budget = profile.physicalMemory - reserve
        if let memory {
            let live = memory.available > liveHeadroom ? memory.available - liveHeadroom : 0
            budget = min(budget, live)
        }
        switch pressure {
        case .normal: break
        case .warning:
            budget = budget / 4 * 3
            limits.append(.pressureWarning)
        case .critical:
            budget /= 2
            limits.append(.pressureCritical)
        }
        budget = max(budget, 512 * mib)

        var threads = max(1, profile.totalCores)
        // Memory getting tight: a third of the cores less (every core otherwise).
        if pressure >= .warning { threads = min(threads, max(1, profile.totalCores - max(2, profile.totalCores / 3))) }
        if pressure == .critical { threads = max(1, threads / 2) }

        let perThread = max(memoryPerThread, 64 * mib)
        let spare = budget > fixedMemory ? budget - fixedMemory : 0
        let byMemory = max(1, Int(spare / perThread))
        if byMemory < threads {
            threads = byMemory
            limits.append(.memory(maxThreads: byMemory))
        }

        // Half the spare memory goes to sort buffers, split across threads.
        let sortRaw = spare / 2 / UInt64(threads)
        let sort = min(maxSortMemory, max(minSortMemory, sortRaw / mib * mib))

        return ResourcePlan(
            threads: threads,
            totalCores: profile.totalCores,
            memoryBudget: budget,
            memoryReserve: reserve,
            sortMemoryPerThread: sort,
            limits: limits
        )
    }
}
