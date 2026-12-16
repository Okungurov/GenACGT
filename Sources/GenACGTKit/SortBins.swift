import Darwin
import Foundation

/// Sorting by position in bins (14 December 2026, the person's wish: the unsorted BAM and sort's parts on disk side by side
/// were the build's weakest point, 2.4 GB of Temp per gigabase). The aligner's pipe hands its records to `genacgt-bins
/// split` in place of `samtools view -b`: each record goes into a bin by its position, the reference cut by length. After
/// the aligning, each bin is sorted whole in memory (no parts on disk), several side by side, and the sorted bins flow in
/// order through FIFOs into markdup, which writes the BAM and its index. Measured (docs/PERFORMANCE.md section 25): the same
/// records, flagstat and duplicates; a whole 104 Gbp kit on an M5 Pro in 22.5 min against 44.8 with 84 GB of Temp against
/// 179, and chromosome 1 of it on an M1 Pro with 16 GB in 86 s against 105 with 6 GB against 13. Each bin goes once its
/// sorted copy has been read (`drain --remove`). A BAM or CRAM realigned in parts, the YFull candidates (sorted in the
/// aligner's pipe), and lanes whose read groups share an ID sort as before.
public enum SortBins {
    private final class Marker {}
    /// The switch (defaults `build.sortInBins`, on unless set false): off, a build sorts as before.
    public static let key = "build.sortInBins"
    /// GENACGT_BINS_TOOL names the tool, for checks; the app's own sits beside its executable.
    public static let toolName = "genacgt-bins"

    /// The tool when the switch is on and it is found: beside the app's executable, else (tests) beside the test bundle.
    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment,
                              defaults: UserDefaults = .standard) -> URL? {
        if defaults.object(forKey: key) as? Bool == false { return nil }
        let fm = FileManager.default
        if let named = environment["GENACGT_BINS_TOOL"] {
            return named.isEmpty || named == "0" ? nil : URL(fileURLWithPath: named)
        }
        var places: [URL] = []
        if let main = Bundle.main.executableURL { places.append(main.deletingLastPathComponent()) }
        // The bundle this code is loaded from: the app, or (tests) the test bundle beside the built tools.
        places.append(Bundle(for: Marker.self).bundleURL.deletingLastPathComponent())
        return places.map { $0.appending(path: toolName) }.first { fm.isExecutableFile(atPath: $0.path) }
    }

    /// How the bins are sorted on this Mac: how many side by side, each with its threads and memory, and how many bins so
    /// that each fits that memory whole. `expectedGB`: the unsorted BAM the aligning would have written (level 1).
    public struct Layout: Sendable, Equatable {
        public var bins: Int
        public var parallel: Int
        public var threadsEach: Int
        public var memoryEach: UInt64   // per thread, samtools sort -m

        public var memoryArgument: String { "\(memoryEach / ResourcePlanner.mib)M" }

        public init(bins: Int, parallel: Int, threadsEach: Int, memoryEach: UInt64) {
            (self.bins, self.parallel, self.threadsEach, self.memoryEach) = (bins, parallel, threadsEach, memoryEach)
        }

        /// A bin holds about 3.5 times its compressed size once in memory; sort needs about that much, and the bins are not
        /// even (a satellite, the unplaced reads): a bin larger than its memory is still sorted right, with parts of its own.
        /// The most bins sorted side by side: 4 were as fast as 8 and faster than 12 or 18 on an M5 Pro (85, 85, 98, 101 s
        /// for chr1-3: one markdup reading the bins in order is the step's pace, docs/PERFORMANCE.md section 25b), with
        /// half the memory of 8.
        public static let mostAtOnce = 4
        /// A Mac whose plan has under 16 GB for the run (a 16 GB Mac's is about 12) sorts 2 at a time: on an M1 Pro with
        /// 16 GB, 2 were as fast as 4 with the same memory shared (127-128 s against 128-129 s for chr1-3, the same records,
        /// docs/PERFORMANCE.md section 25d), and a whole build's 4 sorts had the Mac swap 3.8 GB more.
        public static let mostAtOnceSmall = 2
        static let smallBudget: UInt64 = 16 << 30

        public static func plan(_ alone: ResourcePlan, expectedGB: Double) -> Layout {
            let threadsEach = 2
            let most = alone.memoryBudget < smallBudget ? Self.mostAtOnceSmall : Self.mostAtOnce
            let parallel = max(1, min(most, alone.threads / threadsEach))
            let usable = Double(alone.memoryBudget) * 0.6
            let perSort = max(Double(256 * ResourcePlanner.mib), usable / Double(parallel))
            let memoryEach = UInt64(perSort / Double(threadsEach)) / ResourcePlanner.mib * ResourcePlanner.mib
            let inMemory = max(0.1, expectedGB) * 3.5 * 1.3 * Double(1 << 30)
            let bins = min(2048, max(64, Int((inMemory / perSort).rounded(.up)) + 1))
            return Layout(bins: bins, parallel: parallel, threadsEach: threadsEach, memoryEach: memoryEach)
        }
    }

    /// The folder of a run's bins and the names in it.
    public struct Files: Sendable {
        public var folder: URL
        public init(work: URL) { folder = work.appending(path: "bins", directoryHint: .isDirectory) }
        public func header(_ unit: Int) -> URL { folder.appending(path: "hdr\(unit).bam") }
        public var mergedHeader: URL { folder.appending(path: "hdr.bam") }
        public func prefix(_ unit: Int) -> String { folder.appending(path: "u\(unit)_").path }
        public func bin(_ unit: Int, _ k: Int) -> URL { folder.appending(path: String(format: "u%d_%04d.bin", unit, k)) }
        public func fifo(_ k: Int) -> URL { folder.appending(path: String(format: "s%04d.bam", k)) }
    }

    /// The end of the aligner's pipe: the records into bins (in place of `samtools view -b -o unsorted.bam`).
    public static func split(_ tool: URL, files: Files, unit: Int, layout: Layout, threads: Int) -> ToolCommand {
        ToolCommand(tool, ["split", "--bins", String(layout.bins), "--header", files.header(unit).path,
                           "--prefix", files.prefix(unit), "--threads", String(max(1, min(threads, 8))), "--level", "1"])
    }

    /// The step after the aligning: the units' headers made one (lanes keep a read group each; parts of one file are one,
    /// `combine` -c -p), each bin sorted in memory into its FIFO, the FIFOs read in order into `last` (markdup, or a plain
    /// writer), which writes the BAM and its index. Bins are started in order, so the one the reader waits for always runs.
    /// Duplicates are marked by one markdup reading every bin in order (`last`). Marking each bin on its own was tried and
    /// left (15 December 2026, docs/PERFORMANCE.md section 25b): samtools finds duplicates by unclipped positions, so a
    /// soft-clipped copy can fall in the next bin (one record of 694 M differed on a whole kit), and it gained about 5%.
    public static func finish(title: String, tool: URL, files: Files, units: Int, layout: Layout, combine: [String],
                              last: ToolCommand, output: URL, tools: ToolSet, weight: Double) -> PipelineStep {
        var step = PipelineStep(title, .task { context in
            let fm = FileManager.default
            try? fm.removeItem(at: output)
            let headers = (1...units).map(files.header)
            guard headers.allSatisfy({ fm.fileExists(atPath: $0.path) }) else { throw PipelineError.message("The aligned reads' bins are missing.") }
            let header: URL
            if units == 1 {
                header = headers[0]
            } else {
                // Headers only (no records): samtools merge joins them as it joins the lanes' BAMs.
                try await context.run([CommandChain([ToolCommand(tools.samtools, ["merge", "-f", "--no-PG"] + combine
                    + ["-o", files.mergedHeader.path] + headers.map(\.path))])], parallel: 1)
                header = files.mergedHeader
            }
            var groups: [(k: Int, bins: [URL])] = []
            for k in 0..<layout.bins {
                let present = (1...units).map { files.bin($0, k) }.filter { fm.fileExists(atPath: $0.path) }
                if !present.isEmpty { groups.append((k, present)) }
            }
            for group in groups {
                let fifo = files.fifo(group.k)
                try? fm.removeItem(at: fifo)
                guard mkfifo(fifo.path, 0o600) == 0 else { throw PipelineError.message("Could not make a pipe in \(files.folder.path).") }
            }
            context.log("Sorting \(groups.count) bins in memory, \(layout.parallel) at a time (\(layout.threadsEach) threads, \(layout.memoryArgument) each)")
            // The sorted bins' own header: sort's, SO:coordinate and its @PG.
            let reader = CommandChain([ToolCommand(tool, ["cat"] + groups.map { files.fifo($0.k).path }), last])
            let sorts = groups.map { group in
                CommandChain([
                    ToolCommand(tool, ["cat", "--header", header.path] + group.bins.map(\.path)),
                    ToolCommand(tools.samtools, ["sort", "-u", "-@", String(layout.threadsEach), "-m", layout.memoryArgument,
                                                 "-T", files.folder.appending(path: String(format: "t%04d", group.k)).path, "-o", "-", "-"]),
                    ToolCommand(tool, ["drain", files.fifo(group.k).path, "--remove"] + group.bins.map(\.path)),
                ])
            }
            // The reader holds one place for the whole step; the sorts take the others in order, as many at a time as the
            // memory free when each starts allows (another app's memory comes and goes during a build: 15 December 2026,
            // Apple Intelligence's model took 9.6 GB on the M5 for a while and went).
            let physical = ProcessInfo.processInfo.physicalMemory
            let perSort = layout.memoryEach * UInt64(layout.threadsEach)
            let seen = SortsSeen()
            try await context.runByRoom([reader] + sorts, parallel: layout.parallel + 1, room: { running in
                let sorts = SortBins.sortsNow(planned: layout.parallel, running: max(0, running - 1), perSort: perSort,
                                              memory: MemorySnapshot.current(physical: physical))
                seen.note(sorts)
                return sorts + 1
            })
            if let line = seen.line(planned: layout.parallel) { context.log(line) }
            try? fm.removeItem(at: files.folder)
        }, weight: weight)
        step.probe = binsProbe(output: output)
        return step
    }

    /// How many bins may sort side by side now: those `planned`, fewer when the memory free would not hold another
    /// (`perSort` each, 2 GB kept for macOS and the reader), none added under the system's warning, one under critical
    /// pressure. One always runs: the reader waits for the bins in order. Free is `unused`, not the kernel's level, which
    /// counts memory macOS would have to compress to give.
    public static func sortsNow(planned: Int, running: Int, perSort: UInt64, memory: MemorySnapshot?) -> Int {
        guard let memory else { return planned }
        if memory.pressure == .critical { return 1 }
        let reserve: UInt64 = 2 << 30
        let fit = memory.unused > reserve ? Int((memory.unused - reserve) / max(1, perSort)) : 0
        var sorts = min(planned, running + fit)
        if memory.pressure == .warning { sorts = min(sorts, running) }
        return max(1, sorts)
    }

    /// The fewest and most sorts the memory allowed in a step, for its log.
    final class SortsSeen: @unchecked Sendable {
        private let lock = NSLock()
        private var low = Int.max, high = 0
        func note(_ n: Int) { lock.withLock { low = min(low, n); high = max(high, n) } }
        func line(planned: Int) -> String? {
            lock.withLock {
                guard high > 0, low < planned else { return nil }
                return "Memory was short at times: \(low == high ? "\(low)" : "\(low) to \(high)") bins sorted at a time, of \(planned) planned"
            }
        }
    }

    /// How far: the BAM written along the genome (its last blocks, as the sort into markdup was placed).
    static func binsProbe(output: URL) -> @Sendable ([Int32]) -> RunProgress? {
        let map = SortedBAMPositionOnce(output)
        return { pids in
            guard !pids.isEmpty else { return nil }
            let written = InputScanner.size(output)
            guard written > 0, let positions = map.value, let point = positions.locate(max(0, written - (4 << 16))),
                  let genome = BAMReadPosition.progress(contigs: positions.contigs, points: [point],
                                                        assembly: BuildDetector.identify(positions.contigs).build?.rawValue) else {
                return RunProgress(fraction: 0.02, detail: "sorting the bins in memory")
            }
            let along = genome.totalLength > 0
                ? Double(genome.chromosomes.reduce(0) { $0 + $1.done.reduce(0) { $0 + $1.count } + $1.running.reduce(0) { $0 + $1.count } }) / Double(genome.totalLength)
                : 0
            let place = point.contig < positions.contigs.count ? " · \(positions.contigs[point.contig].name)" : " · the reads that mapped nowhere"
            return RunProgress(fraction: min(0.99, along), detail: "sorting the bins and marking duplicates: \(Int((100 * along).rounded()))% of the genome written" + place,
                               genome: genome)
        }
    }
}
