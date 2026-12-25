import Darwin
import Foundation

/// Sorting by position in bins (14 December 2026, the person's wish: the unsorted BAM and sort's parts on disk side by side
/// were the build's weakest point, 2.4 GB of Temp per gigabase). The aligner's pipe hands its records to `genacgt-bins
/// split` in place of `samtools view -b`: each record goes into a bin by its position, the reference cut by length. After
/// the aligning, each bin is sorted whole in memory (no parts on disk), several side by side, and the sorted bins flow in
/// order through FIFOs into markdup, which writes the BAM and its index. Measured (docs/PERFORMANCE.md section 25): the same
/// records, flagstat and duplicates; a whole 104 Gbp kit on an M5 Pro in 22.5 min against 44.8 with 84 GB of Temp against
/// 179, and chromosome 1 of it on an M1 Pro with 16 GB in 86 s against 105 with 6 GB against 13. Each bin goes once its
/// sorted copy has been read (`drain --remove`). A BAM or CRAM realigned in parts and the YFull candidates (sorted in the
/// aligner's pipe) sort as before.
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

        /// The least memory a sort is given: 14 at once with 0.8 GB each lost nothing on the M5 Pro (below). A whole build gives
        /// 1.2 GB to each of nine there and 1.4 GB to each of five on the M1 Pro with 16 GB, so only a smaller Mac meets this.
        public static let leastMemory: UInt64 = 1 << 30

        /// A bin holds about 3.5 times its compressed size once in memory; sort needs about that much, and the bins are not
        /// even (a satellite, the unplaced reads): a bin larger than its memory is still sorted right, with parts of its own.
        ///
        /// As many bins side by side as the cores take two threads each and the run's memory gives `leastMemory` each: 9 on
        /// the M5 Pro, 5 on the M1 Pro. The sort step alone, the same bins: M1 Pro 2 at once 685 s, 4 532, 6 518; M5 Pro 9 at
        /// once 260 s, 14 254 with a third less memory each (24 December 2026, docs/PERFORMANCE.md section 37). The rules
        /// before, 4 at most and 2 on 16 GB, were for one markdup reading the bins in order, which set the pace.
        ///
        /// GENACGT_SORTS_AT_ONCE=N: that many at once, for a test.
        public static func plan(_ alone: ResourcePlan, expectedGB: Double,
                                environment: [String: String] = ProcessInfo.processInfo.environment) -> Layout {
            let threadsEach = 2
            let asked = environment["GENACGT_SORTS_AT_ONCE"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
            let usable = Double(alone.memoryBudget) * 0.6
            let parallel = asked ?? max(1, min(alone.threads / threadsEach, Int(usable / Double(leastMemory))))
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
        /// A unit about to be aligned again: `split` opens a bin only for its first record, so one left from before would stay.
        func remove(unit: Int) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix("u\(unit)_") {
                try? FileManager.default.removeItem(at: folder.appending(path: name))
            }
        }
        public func bin(_ unit: Int, _ k: Int) -> URL { folder.appending(path: String(format: "u%d_%04d.bin", unit, k)) }
        /// The records within `halo` of bin k's edges from its neighbours (`split --halo`), the context of its own markdup.
        public func context(_ unit: Int, _ k: Int) -> URL { folder.appending(path: String(format: "u%d_%04d.ctx", unit, k)) }
        public func fifo(_ k: Int) -> URL { folder.appending(path: String(format: "s%04d.bam", k)) }
        /// A marked bin's packed piece (`keep --out`), joined into the BAM in order by `cat --raw --wait --remove`.
        public func piece(_ k: Int) -> URL { folder.appending(path: String(format: "p%04d.bam", k)) }
        /// A CRAM build's: the bin packed, the count and sum of the records that went into it, and the header with every
        /// contig's checksum (`finishCRAM`).
        public func cramPiece(_ k: Int) -> URL { folder.appending(path: String(format: "p%04d.cram", k)) }
        public func sums(_ k: Int) -> URL { folder.appending(path: String(format: "p%04d.sums", k)) }
        public var checksumHeader: URL { folder.appending(path: "hdr_m5.bam") }
    }

    /// The end of the aligner's pipe: the records into bins (in place of `samtools view -b -o unsorted.bam`).
    public static func split(_ tool: URL, files: Files, unit: Int, layout: Layout, threads: Int, halo: Int = 0, quals: URL? = nil) -> ToolCommand {
        ToolCommand(tool, ["split", "--bins", String(layout.bins), "--header", files.header(unit).path,
                           "--prefix", files.prefix(unit), "--threads", String(max(1, min(threads, 8))), "--level", "1"]
                    + (halo > 0 ? ["--halo", String(halo)] : []) + (quals.map { ["--quals", $0.path] } ?? []))
    }

    /// How far around a bin's edges its markdup sees its neighbours' records (`split --halo`, `keep`; 20 December 2026). Two
    /// duplicates share an unclipped 5' end, so their positions differ by their clipping, under a read's length: 1 kb is
    /// several reads' worth.
    public static let halo = 1000
    /// Marking duplicates in each bin, side by side, in place of one markdup over every bin in order (20 December 2026): on
    /// the M5 the one markdup ran on one thread all through the step while the sorted bins waited for it (no sort at work
    /// 62% of the time). Each bin is packed by its own chain too and the reader only joins their blocks (`cat --raw`), the index made after (a first
    /// try packed every bin in one `view`, which became the step's limit: 9.5 min against 8.5). On by default;
    /// `build.markdupPerBin` false goes back to one markdup.
    public static let perBinKey = "build.markdupPerBin"
    public static func marksPerBin(defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: perBinKey) == nil ? true : defaults.bool(forKey: perBinKey) }
    /// A lab BAM's or CRAM's parts go into the aligner with no FASTQ on disk: `genacgt-bins parts` reads the file once and packs
    /// each part's reads by name, `genacgt-bins pairs` joins the mates in memory as the part's aligner reads them (24 December
    /// 2026, docs/PERFORMANCE.md section 39). One way on every Mac: it takes less time, memory, and disk than FASTQ did on the
    /// M5 Pro and the M1 Pro, the same CRAM records. `build.streamParts` false unpacks to disk, as before.
    /// Each part goes into its own aligner, one after another, the same reads in the same order as from the disk (same records).
    /// Every part into one aligner was tried and left (21 December 2026: 19.5% faster, but its order hung on timing).
    /// Read with bool(forKey:): an argument `-build.streamParts YES` is the string "YES", which `as? Bool` took for unset
    /// (21 December 2026: A4 ran the old parts path with the switch given).
    public static let streamPartsKey = "build.streamParts"
    public static func streamsParts(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: streamPartsKey) == nil ? true : defaults.bool(forKey: streamPartsKey)
    }
    /// The parts of a lab BAM or CRAM unpacked to disk go into the bins too, in place of a sort of each part, a merge of the
    /// sorted parts, and one markdup reading it (24 December 2026: a whole 25.8x build on an M1 Pro 68.5 -> 58.5 min, the same
    /// records). On by default; `build.binsForParts` false goes back to the merge.
    public static let binsForPartsKey = "build.binsForParts"
    public static func binsForParts(defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: binsForPartsKey) == nil ? true : defaults.bool(forKey: binsForPartsKey) }
    /// The step after the aligning: the units' headers made one (lanes keep a read group each; parts of one file are one,
    /// `combine` -c -p), each bin sorted in memory into its FIFO, the FIFOs read in order into `last` (markdup, or a plain
    /// writer), which writes the BAM and its index. Bins are started in order, so the one the reader waits for always runs.
    /// Duplicates are marked by one markdup reading every bin in order (`last`). Marking each bin on its own was tried and
    /// left (15 December 2026, docs/PERFORMANCE.md section 25b): samtools finds duplicates by unclipped positions, so a
    /// soft-clipped copy can fall in the next bin (one record of 694 M differed on a whole kit), and it gained about 5%.
    /// `markEach`: markdup's own arguments for marking each bin side by side (with its context, `keep` dropping that after);
    /// then `last` only packs the records and writes the index. nil: `last` marks them, one markdup over every bin.
    static func finish(title: String, tool: URL, files: Files, units: Int, layout: Layout, combine: [String],
                              last: ToolCommand, output: URL, tools: ToolSet, weight: Double, markEach: [String]? = nil,
                              journal: CarryOnJournal? = nil) -> PipelineStep {
        var step = PipelineStep(title, .task { context in
            let fm = FileManager.default
            // A bin goes as soon as its records are in the BAM, which is nothing before its end: from here a build cut off starts over.
            journal?.drop()
            try? fm.removeItem(at: output)
            let header = try await joinedHeader(files, units: units, combine: combine, tools: tools, context: context)
            let groups = present(files, units: units, bins: layout.bins)
            for group in groups {
                let fifo = files.fifo(group.k)
                try? fm.removeItem(at: fifo)
                guard mkfifo(fifo.path, 0o600) == 0 else { throw PipelineError.message("Could not make a pipe in \(files.folder.path).") }
            }
            // Every sort the same small share (20 December 2026: memory by each bin's size, 3.5 times it, made each sort hold
            // 1.9 GB on average and let fewer run at once: the step 9.7 min against 4.9 with 8 at once of a small share).
            context.log("Sorting \(groups.count) bins in memory, \(layout.parallel) at a time (\(layout.threadsEach) threads, \(layout.memoryArgument) each)"
                        + (markEach == nil ? "" : ", the biggest first"))
            // The sorted bins' own header: sort's, SO:coordinate and its @PG.
            // Marked in the bins: each bin packed by its own chain (keep --level 1), so the reader only joins their blocks and
            // an index is made after (20 December 2026: one view packing every bin was the step's limit).
            let reader = markEach == nil
                ? CommandChain([ToolCommand(tool, ["cat"] + groups.map { files.fifo($0.k).path }), last])
                : CommandChain([ToolCommand(tool, ["cat", "--raw", "--wait", "--remove"] + groups.map { files.piece($0.k).path })], stdout: output)
            // Marked bins start biggest first (20 December 2026, the person's idea): the last bin (the reads placed nowhere) is
            // often several times the others and, started last, sorted alone while every core waited; their pieces wait in
            // files and are joined in the genome's order whatever order they are made in. The FIFO path keeps the order.
            let order = markEach == nil ? Array(groups.indices) : groups.indices.sorted { groups[$0].size > groups[$1].size }
            let sorts = order.map { i -> CommandChain in let group = groups[i]
                // Marked in the bin: its context read with it, markdup on the sorted bin, then only its own records, packed
                // into the bin's piece; the chain ends there and its place goes to the next bin (20 December 2026: chains
                // that held their sorted bin until the reader took it in order kept the others waiting, 4 sorts at once 41%
                // of the step).
                if let args = markEach {
                    return CommandChain(sorted(group, header: header, tool: tool, files: files, layout: layout, tools: tools) + [
                        ToolCommand(tools.samtools, args + ["-u", "-T", files.folder.appending(path: String(format: "m%04d", group.k)).path, "-", "-"]),
                        ToolCommand(tool, ["keep", "--bins", String(layout.bins), "--bin", String(group.k), "--level", "1",
                                           "--out", files.piece(group.k).path, "--remove"] + group.bins.map(\.path) + group.context.map(\.path)),
                    ])
                }
                return CommandChain([
                    ToolCommand(tool, ["cat", "--header", header.path] + group.bins.map(\.path)),
                    ToolCommand(tools.samtools, ["sort", "-u", "-@", String(layout.threadsEach), "-m", layout.memoryArgument,
                                                 "-T", files.folder.appending(path: String(format: "t%04d", group.k)).path, "-o", "-", "-"]),
                    // Held in memory up to what its sort had; more, or macOS short of memory, waits on disk beside the FIFO.
                    ToolCommand(tool, ["drain", files.fifo(group.k).path, "--hold", String(layout.memoryEach * UInt64(layout.threadsEach) / ResourcePlanner.mib),
                                       "--remove"] + group.bins.map(\.path) + group.context.map(\.path)),
                ])
            }
            try await run(sorts, beside: [reader], layout: layout, perSort: layout.memoryEach * UInt64(layout.threadsEach), context: context)
            if markEach != nil {
                let cores = String(max(2, ProcessInfo.processInfo.activeProcessorCount - 2))
                try await context.run([CommandChain([ToolCommand(tools.samtools, ["index", "-@", cores, output.path])])], parallel: 1)
            }
            try? fm.removeItem(at: files.folder)
        }, weight: weight)
        step.probe = binsProbe(output: output)
        return step
    }

    /// A bin as it lies on disk after the aligning: its records' files (one a unit), the context of its own markdup.
    struct Group: Sendable {
        var k: Int
        var bins: [URL]
        var context: [URL]
        /// Bytes on disk, by which the biggest starts first.
        var size: Int64

        /// Its piece of the CRAM was packed and read back before the build was cut off: nothing left to sort.
        var isPacked = false

        init(k: Int, bins: [URL], context: [URL]) {
            (self.k, self.bins, self.context) = (k, bins, context)
            size = (bins + context).map { max(0, InputScanner.size($0)) }.reduce(0, +)
        }

        /// A bin by the build's record (`CarryOn`).
        init(_ bin: CarryOn.Bin, work: URL) {
            (k, size, isPacked) = (bin.k, bin.size, bin.isPacked)
            bins = bin.bins.map { work.appending(path: $0) }
            context = bin.context.map { work.appending(path: $0) }
        }
    }

    /// The bins that hold records, in the genome's order; an empty bin's context goes.
    private static func present(_ files: Files, units: Int, bins: Int) -> [Group] {
        let fm = FileManager.default
        return (0..<bins).compactMap { k in
            let own = (1...units).map { files.bin($0, k) }.filter { fm.fileExists(atPath: $0.path) }
            let context = (1...units).map { files.context($0, k) }.filter { fm.fileExists(atPath: $0.path) }
            guard own.isEmpty else { return Group(k: k, bins: own, context: context) }
            for file in context { try? fm.removeItem(at: file) }
            return nil
        }
    }

    /// The units' headers made one. Headers only (no records): samtools merge joins them as it joins the lanes' BAMs.
    private static func joinedHeader(_ files: Files, units: Int, combine: [String], tools: ToolSet, context: StepContext) async throws -> URL {
        let headers = (1...units).map(files.header)
        guard headers.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { throw PipelineError.message("The aligned reads' bins are missing.") }
        guard units > 1 else { return headers[0] }
        try await context.run([CommandChain([ToolCommand(tools.samtools, ["merge", "-f", "--no-PG"] + combine
            + ["-o", files.mergedHeader.path] + headers.map(\.path))])], parallel: 1)
        return files.mergedHeader
    }

    /// A bin with its context sorted whole in memory, uncompressed on stdout. Every sort has the same small share of memory
    /// (20 December 2026: memory by each bin's size, 3.5 times it, made each sort hold 1.9 GB on average and let fewer run at
    /// once: the step 9.7 min against 4.9 with 8 at once of a small share).
    private static func sorted(_ group: Group, header: URL, tool: URL, files: Files, layout: Layout, tools: ToolSet) -> [ToolCommand] {
        [ToolCommand(tool, ["cat", "--header", header.path] + group.bins.map(\.path) + group.context.map(\.path)),
         ToolCommand(tools.samtools, ["sort", "-u", "-@", String(layout.threadsEach), "-m", layout.memoryArgument,
                                      "-T", files.folder.appending(path: String(format: "t%04d", group.k)).path, "-o", "-", "-"])]
    }

    /// The bins' chains, as many at a time as the memory free when each starts allows, up to the layout's (another app's
    /// memory comes and goes during a build: 15 December 2026, Apple Intelligence's model took 9.6 GB on the M5 for a while
    /// and went). `beside`: chains that hold a place of their own for the whole step (the reader of the bins in order).
    private static func run(_ sorts: [CommandChain], beside: [CommandChain] = [], layout: Layout, perSort: UInt64, context: StepContext,
                            onPieces: (@Sendable (PieceProgress) -> Void)? = nil) async throws {
        let physical = ProcessInfo.processInfo.physicalMemory
        let seen = SortsSeen()
        let level = SortLevel()
        let others = beside.count
        try await context.runByRoom(beside + sorts, parallel: layout.parallel + others, room: { running in
            let ages = running.filter { $0.key >= others }.map { Date.now.timeIntervalSince($0.value) }
            let sorts = level.allow(planned: layout.parallel, ages: ages, perSort: perSort, memory: MemorySnapshot.current(physical: physical))
            seen.note(sorts)
            return sorts + others
        }, onPieces: onPieces)
        if let line = seen.line(planned: layout.parallel) { context.log(line) }
    }

    // MARK: A CRAM straight away

    /// What `samtools view` needs to write the CRAM GenACGT keeps: version 3.1, the reference embedded.
    public static func cramArguments(_ reference: URL) -> [String] {
        ["-O", "cram,version=3.1", "-T", reference.path, "--output-fmt-option", "embed_ref=1"]
    }

    /// Threads of each bin's packing: what the bins side by side leave of the cores, one more for the bins that wait for
    /// theirs. 15 bins of chr20 of four kits, 9 at a time on the M5 (23 December 2026): 1 thread 14.0 s, 2 10.4, 3 8.3, 4 7.6;
    /// the same bins into a BAM 6.3 s, with no check of it.
    public static func packThreads(cores: Int, parallel: Int) -> Int { max(2, min(6, cores / max(1, parallel) + 1)) }
    /// Memory a bin's packing takes beside its sort's (264 MB measured with 4 threads on chr20, chr1's reference 190 MB more).
    static let packMemory: UInt64 = 450 * ResourcePlanner.mib

    /// The step after the aligning when the build keeps a CRAM and no BAM (23 December 2026, the person's wish: half the space
    /// kept, a third less at the peak). Each bin, in its own place: sorted in memory, its duplicates marked (`mark`, with its
    /// context), its own records counted and summed as they go (`keep --sums`) and packed into its piece of the CRAM; the
    /// piece is then read back, and only when it holds the same records is the bin removed. The pieces are joined
    /// (`samtools cat`: their containers as they are) and the CRAM indexed; how many records it must hold is left in
    /// `records` for the last check (`Pipelines.finalizeBAM`). There is no BAM to fall back on, so a CRAM that fails fails
    /// the build.
    static func finishCRAM(title: String, tool: URL, files: Files, units: Int, layout: Layout, combine: [String], reference: URL,
                                  assembly: String?, output: URL, records: URL, tools: ToolSet, weight: Double, mark: Bool,
                                  journal: CarryOnJournal? = nil) -> PipelineStep {
        PipelineStep(title, .task { context in
            let fm = FileManager.default
            try? fm.removeItem(at: output)
            let joined = try await joinedHeader(files, units: units, combine: combine, tools: tools, context: context)
            // A CRAM's header names each contig's checksum: without them in the bins' header every piece hashed the whole
            // reference for them, 3.5 s each. The header goes through a CRAM once and back into a BAM.
            let cram = cramArguments(reference), header = files.checksumHeader
            try await context.run([CommandChain([ToolCommand(tools.samtools, ["view", "--no-PG"] + cram + [joined.path]),
                                                 ToolCommand(tools.samtools, ["view", "--no-PG", "-b", "-o", header.path, "-"])])], parallel: 1)
            let groups = try journal.map { journal in try journal.current.binsLeft(in: journal.work).map { Group($0, work: journal.work) } }
                ?? present(files, units: units, bins: layout.bins)
            let contigs = headerContigs(ForensicsReader.output(tools.samtools, ["view", "-H", "--no-PG", header.path], environment: tools.environment,
                                                               limit: 64 << 20).text)
            // The biggest first, as in `finish`.
            let order = groups.filter { !$0.isPacked }.sorted { $0.size > $1.size }
            let threads = String(packThreads(cores: ProcessInfo.processInfo.activeProcessorCount, parallel: layout.parallel))
            /// A piece read back against what went into it; then its bin goes.
            func readBack(_ group: Group) -> CommandChain {
                CommandChain([ToolCommand(tools.samtools, ["view", "-u", "-@", threads, files.cramPiece(group.k).path]),
                              ToolCommand(tool, ["sums", "--expect", files.sums(group.k).path, "--remove"] + (group.bins + group.context).map(\.path))])
            }
            // Packed before the build was cut off, their bins gone: read back once more, for a Mac that lost its power may have
            // lost the end of a file.
            let packed = groups.filter(\.isPacked)
            if !packed.isEmpty {
                context.log("\(packed.count) of \(groups.count) bins were packed before the build was cut off: read back once more")
                do {
                    try await context.run(packed.map(readBack), parallel: layout.parallel)
                } catch let error as PipelineError {
                    if case .cancelled = error { throw error }
                    journal?.drop()
                    throw PipelineError.message("A piece of the CRAM packed before the build was cut off is not whole: the build has to start over.")
                }
            }
            context.log("Sorting \(order.count) bins in memory, \(layout.parallel) at a time (\(layout.threadsEach) threads, \(layout.memoryArgument) each), "
                        + "the biggest first; each packed as CRAM (\(threads) threads), read back, and its bin removed")
            let chains = order.map { group -> CommandChain in
                let piece = files.cramPiece(group.k), sums = files.sums(group.k)
                let marking = mark ? [ToolCommand(tools.samtools, ["markdup", "-u", "-T", files.folder.appending(path: String(format: "m%04d", group.k)).path, "-", "-"])] : []
                return CommandChain(sorted(group, header: header, tool: tool, files: files, layout: layout, tools: tools) + marking + [
                    ToolCommand(tool, ["keep", "--bins", String(layout.bins), "--bin", String(group.k), "--sums", sums.path]),
                    ToolCommand(tools.samtools, ["view", "--no-PG", "-@", threads] + cram + ["-o", piece.path, "-"]),
                ], then: [readBack(group)])
            }
            let places = order.map { stretches(ofBin: $0.k, of: layout.bins, contigs: contigs) }
            let sizes = order.map { Double($0.size) }, whole = max(1, sizes.reduce(0, +))
            try await run(chains, layout: layout, perSort: layout.memoryEach * UInt64(layout.threadsEach) + packMemory, context: context, onPieces: { pieces in
                let done = pieces.done.reduce(0) { $0 + sizes[$1] } / whole
                context.progress(0.97 * done, "sorting the bins\(mark ? ", marking duplicates" : ""), writing the CRAM: \(pieces.finished) of \(pieces.total)",
                                 genome: contigs.isEmpty ? nil : .pieces(stretches: places, contigs: contigs, progress: pieces, assembly: assembly))
            })
            let total = try groups.reduce(0) { sum, group in
                guard let count = Pipelines.recordCount(files.sums(group.k)) else { throw PipelineError.message("The count of a bin's records is missing.") }
                return sum + count
            }
            context.progress(0.97, "joining the CRAM's \(groups.count) pieces")
            try await context.run([CommandChain([ToolCommand(tools.samtools, ["cat", "--no-PG", "-o", output.path] + groups.map { files.cramPiece($0.k).path })])], parallel: 1)
            // With a record the pieces stay till the clean-up: a build cut off in the index or the last check joins them again
            // (the disk holds both at the joining anyway).
            if journal == nil { for group in groups { try? fm.removeItem(at: files.cramPiece(group.k)) } }
            context.progress(0.99, "indexing the CRAM")
            let cores = String(max(2, ProcessInfo.processInfo.activeProcessorCount - 2))
            try await context.run([CommandChain([ToolCommand(tools.samtools, ["index", "-@", cores, output.path])])], parallel: 1)
            try "\(total)\n".write(to: records, atomically: true, encoding: .utf8)
            context.log("Every piece read back holds the records that went into it: \(total.formatted(.number.locale(Locale(identifier: "en_US")))) records")
            if journal == nil { try? fm.removeItem(at: files.folder) }
        }, weight: weight)
    }

    /// The contigs a SAM header names, in its order.
    static func headerContigs(_ header: String) -> [Contig] {
        header.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("@SQ") else { return nil }
            let fields = line.split(separator: "\t")
            guard let name = fields.first(where: { $0.hasPrefix("SN:") })?.dropFirst(3),
                  let length = fields.first(where: { $0.hasPrefix("LN:") }).flatMap({ Int($0.dropFirst(3)) }) else { return nil }
            return Contig(name: String(name), length: length)
        }
    }

    /// The stretches of the main chromosomes bin `k` of `bins` covers: the tool's rule (`bin_of` in main.c), the contigs end
    /// to end cut in bins - 1 equal stretches, the last bin the reads placed nowhere.
    static func stretches(ofBin k: Int, of bins: Int, contigs: [Contig]) -> [GenomeProgress.Stretch] {
        let mapped = bins - 1, total = contigs.reduce(0) { $0 + $1.length }
        guard k < mapped, total > 0 else { return [] }
        // The first base (counted from 0 along the genome) of bin i: the least `along` with along * mapped / total >= i.
        func start(_ i: Int) -> Int { (i * total + mapped - 1) / mapped }
        let from = start(k), to = start(k + 1)
        var result: [GenomeProgress.Stretch] = [], at = 0
        for contig in contigs {
            let low = max(from, at), high = min(to, at + contig.length)
            if low < high { result.append((BuildDetector.canonical(contig.name), (low - at + 1)...(high - at))) }
            at += contig.length
            if at >= to { break }
        }
        return result
    }

    /// How many bins may sort side by side now: those `planned`, fewer when the memory free would not hold another
    /// (`perSort` each, 2 GB kept for macOS and the reader, and what is `promised` to the sorts running), none added under the
    /// system's warning, one under critical pressure. One always runs: the reader waits for the bins in order. Free is `unused`,
    /// not the kernel's level, which counts memory macOS would have to compress to give.
    public static func sortsNow(planned: Int, running: Int, perSort: UInt64, promised: UInt64 = 0, memory: MemorySnapshot?) -> Int {
        guard let memory else { return planned }
        if memory.pressure == .critical { return 1 }
        let reserve = (2 << 30) + promised
        let fit = memory.unused > reserve ? Int((memory.unused - reserve) / max(1, perSort)) : 0
        var sorts = min(planned, running + fit)
        if memory.pressure == .warning { sorts = min(sorts, running) }
        return max(1, sorts)
    }

    /// How many sorts side by side may run now. A sort takes its memory in the seconds after it starts, so what the youngest
    /// ones have yet to take is promised to them (`settle`: all of it at the start, none after 5 s): by the free memory alone every
    /// planned sort once started in the same instant (the tools' memory 0 to 20 GB in 15 s, 1.2-1.3 GB of swap at the start of
    /// every whole build on the M5, 17-18 December 2026), and with one more every 10 s, the rule after that, a build took 100 s to
    /// reach its nine (24 December). The number reached holds while the free memory does, so a finished sort is replaced at once.
    final class SortLevel: @unchecked Sendable {
        private let lock = NSLock()
        private var level = 0
        let settle: TimeInterval
        init(settle: TimeInterval = 5) { self.settle = settle }

        /// `ages`: how long each sort running has run, in seconds.
        func allow(planned: Int, ages: [TimeInterval], perSort: UInt64, memory: MemorySnapshot?) -> Int {
            let promised = UInt64(ages.reduce(0) { $0 + min(1, max(0, 1 - $1 / settle)) } * Double(perSort))
            let fits = SortBins.sortsNow(planned: planned, running: ages.count, perSort: perSort, memory: memory)
            let sure = SortBins.sortsNow(planned: planned, running: ages.count, perSort: perSort, promised: promised, memory: memory)
            return lock.withLock {
                level = min(fits, max(level, sure))
                return max(1, level)
            }
        }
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
