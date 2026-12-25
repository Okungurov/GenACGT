import Foundation

/// Storage: a BAM kept as a CRAM (checked record by record), FASTQ packed.
extension Pipelines {
    // MARK: BAM -> CRAM (storage)

    /// The check hashes each record's eleven fields as text: name, flags, position, CIGAR, sequence, and qualities. cut
    /// does it at C speed (an awk per record took 14 minutes on a 30x BAM). Tags are left out of this hash: a CRAM writes
    /// its tags in its own order and derives MD from the reference, so they are not comparable line by line.

    /// Kept with a CRAM checked against the lab's original BAM: the same reads, so the CRAM counts as the lab's original.
    public struct LabCopy: Codable, Sendable {
        public var bam: String
        public var bamSize: Int64
        public var checkedAt: Date
    }

    /// Whether a file is a checked copy of the lab's original (a CRAM made here holding exactly its reads).
    public static func isLabCopy(_ file: URL) -> Bool { FileResults.read("labcopy", for: file) != nil }

    /// Where a CRAM of GenACGT's own is written: `file`, or a name beside it when the file there is the lab's original reads.
    /// The lab's BAM kept as CRAM is named as a build is (kit, reference, coverage), and may be the only copy of the lab's reads.
    static func besideLabCopy(_ file: URL) -> URL {
        isLabCopy(file) ? file.deletingPathExtension().appendingPathExtension("build.cram") : file
    }

    /// Kept with an unaligned CRAM 3.1 that holds the lab's FASTQ pair: unpacked (samtools fastq -N) it gave the same text
    /// as the lab's R1 and R2, by MD5. It is the lab's original then, in a third less space than their gzip.
    public struct PackedFASTQ: Codable, Sendable {
        public var r1: String
        public var r2: String
        public var r1Size: Int64
        public var r2Size: Int64
        /// MD5 of the unpacked text of each file.
        public var r1MD5: String
        public var r2MD5: String
        public var checkedAt: Date
        public init(r1: String, r2: String, r1Size: Int64, r2Size: Int64, r1MD5: String, r2MD5: String, checkedAt: Date) {
            self.r1 = r1; self.r2 = r2; self.r1Size = r1Size; self.r2Size = r2Size
            self.r1MD5 = r1MD5; self.r2MD5 = r2MD5; self.checkedAt = checkedAt
        }
    }

    public static func packedFASTQ(_ file: URL) -> PackedFASTQ? {
        FileResults.read("fastqpack", for: file).flatMap { try? JSONDecoder().decode(PackedFASTQ.self, from: $0) }
    }

    /// The lab's FASTQ pair packed without loss into one unaligned CRAM 3.1 (fqzcomp for the qualities: about a third smaller than
    /// gzip), next to the pair. It counts only when each file, unpacked from it (samtools fastq -N, R1 and R2 apart), gives
    /// the MD5 of the lab's file unzipped; then the gzip files go to the Trash. On a mismatch the CRAM goes and the pair stays.
    public static func packFASTQ(r1: URL, r2: URL, folders: RunFolders, plan: ResourcePlan, tools: ToolSet, runID: UUID = UUID(),
                                 discard: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> PipelinePlan {
        let work = workFolder(folders, runID)
        let threads = String(plan.threads)
        let gb = gigabytes(InputScanner.size(r1) + InputScanner.size(r2))
        let stem = commonStem(r1.lastPathComponent, r2.lastPathComponent)
        let output = r1.deletingLastPathComponent().appending(path: "\(stem)_fastq.cram")
        let temp = work.appending(path: output.lastPathComponent)
        let md5 = (r1: work.appending(path: "r1.md5"), r2: work.appending(path: "r2.md5"),
                   back1: work.appending(path: "r1.back.md5"), back2: work.appending(path: "r2.back.md5"))
        let gzip = URL(fileURLWithPath: "/usr/bin/gzip"), md5Tool = URL(fileURLWithPath: "/sbin/md5")
        @Sendable func read(_ url: URL) -> String { ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let steps: [PipelineStep] = [
            createFolders(folders, work: work),
            PipelineStep("Pack R1 and R2 into a CRAM, and read the MD5 of each file unzipped", .chains([
                CommandChain([ToolCommand(tools.samtools, ["import", "-@", threads, "-1", r1.path, "-2", r2.path,
                                                           "-O", "cram,version=3.1", "-o", temp.path])]),
                CommandChain([ToolCommand(gzip, ["-dc", r1.path]), ToolCommand(md5Tool, ["-q"])], stdout: md5.r1),
                CommandChain([ToolCommand(gzip, ["-dc", r2.path]), ToolCommand(md5Tool, ["-q"])], stdout: md5.r2),
            ], parallel: 3), weight: 5 * gb),
            PipelineStep("Unpack R1 and R2 from the CRAM and read their MD5", .chains([
                CommandChain([ToolCommand(tools.samtools, ["fastq", "-@", "4", "-N", "-f", "0x40", "-F", "0x900", temp.path]),
                              ToolCommand(md5Tool, ["-q"])], stdout: md5.back1),
                CommandChain([ToolCommand(tools.samtools, ["fastq", "-@", "4", "-N", "-f", "0x80", "-F", "0x900", temp.path]),
                              ToolCommand(md5Tool, ["-q"])], stdout: md5.back2),
            ], parallel: 2), weight: 12 * gb),
            PipelineStep("Keep the CRAM and move the gzip files to the Trash", .task { context in
                let sums = (read(md5.r1), read(md5.r2), read(md5.back1), read(md5.back2))
                context.log("R1 \(sums.0) unzipped, \(sums.2) from the CRAM; R2 \(sums.1) unzipped, \(sums.3) from the CRAM")
                guard sums.0.count == 32, sums.1.count == 32, sums.0 == sums.2, sums.1 == sums.3 else {
                    throw PackMismatch(detail: "R1 \(sums.0) against \(sums.2), R2 \(sums.1) against \(sums.3)")
                }
                guard !FileManager.default.fileExists(atPath: output.path) else { throw PackMismatch(detail: "\(output.lastPathComponent) is there already") }
                try FileManager.default.moveItem(at: temp, to: output)
                let packed = PackedFASTQ(r1: r1.lastPathComponent, r2: r2.lastPathComponent, r1Size: InputScanner.size(r1),
                                         r2Size: InputScanner.size(r2), r1MD5: sums.0, r2MD5: sums.1, checkedAt: .now)
                if let data = try? JSONEncoder().encode(packed) { FileResults.write("fastqpack", data, for: output) }
                context.log("\(output.lastPathComponent): \(InputScanner.size(output).formatted(.byteCount(style: .file))), from \((packed.r1Size + packed.r2Size).formatted(.byteCount(style: .file))) of gzip")
                for file in [r1, r2] { try discard(file) }
                context.log("moved \(r1.lastPathComponent) and \(r2.lastPathComponent) to the Trash")
            }, weight: 0),
            cleanup(work),
        ]
        return PipelinePlan(kind: .pack, title: "Pack the lab’s FASTQ \(stem)", steps: steps, outputs: [],
                            environment: tools.environment, workingDirectory: r1.deletingLastPathComponent(), logURL: logURL(folders, .pack, runID))
    }

    struct PackMismatch: LocalizedError {
        var detail: String
        var errorDescription: String? { "The CRAM did not unpack to the lab’s files (\(detail)). The FASTQ stay as they are." }
    }

    /// "ULMEDCB00001_1.fq.gz" and "ULMEDCB00001_2.fq.gz" -> "ULMEDCB00001": the names' common start, without a trailing _ - .
    public static func commonStem(_ a: String, _ b: String) -> String {
        let common = String(zip(a, b).prefix { $0 == $1 }.map(\.0))
        let trimmed = common.trimmingCharacters(in: CharacterSet(charactersIn: "_-. "))
        // "…_R" of R1/R2, "….1" of .1/.2
        let stem = trimmed.hasSuffix("_R") || trimmed.hasSuffix("-R") ? String(trimmed.dropLast(2)) : trimmed
        return stem.isEmpty ? "reads" : stem
    }

    /// Kept with the BAM once its CRAM is checked: the CRAM it matches. Optimize then offers to free the BAM.
    public struct CRAMCheck: Codable, Sendable {
        public var cram: String
        public var checkedAt: Date
        /// The CRAM as it was checked (its size and inode): a CRAM written again at the same path since (an archive run
        /// started again, cut short) is not the one that was checked. nil in checks kept before 20 November 2026.
        public var size: Int64?
        public var inode: Int64?

        public init(cram: URL, checkedAt: Date = .now) {
            self.cram = cram.path
            self.checkedAt = checkedAt
            let identity = SessionVault.identity(cram)
            self.size = identity?.size
            self.inode = identity?.inode
        }

        /// Whether `file` (the checked CRAM, or where its record says it is now) is still the file that was checked:
        /// the same size and inode, or for a check kept without them, a file not changed since the check.
        public func stillHolds(_ file: URL) -> Bool {
            guard let now = SessionVault.identity(file) else { return false }
            if let size, let inode { return now.size == size && now.inode == inode }
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantFuture
            return changed <= checkedAt.addingTimeInterval(60)
        }

        /// The check kept with `bam` whose CRAM is still the one that was checked, or nil. `at` is where the CRAM is now
        /// when its record knows it moved (a rename); else the path the check names.
        public static func current(for bam: URL, at moved: URL? = nil) -> CRAMCheck? {
            guard let data = FileResults.read("cramcheck", for: bam),
                  let check = try? JSONDecoder().decode(CRAMCheck.self, from: data),
                  check.stillHolds(moved ?? URL(fileURLWithPath: check.cram)) else { return nil }
            return check
        }
    }

    /// The check's reads, piece by piece: the genome in 20 Mb windows (and the unplaced reads), each read from the BAM
    /// and from the CRAM through their indexes and hashed, every piece at once on every core. samtools drops the tags
    /// itself but the read group (--keep-tag RG: one tag has no order to differ in; a CRAM orders its tags its own way and
    /// derives MD from the reference, so the others are not comparable line by line; RG since 14 December 2026, Valery
    /// Metov's review: the lab's original is marked by this check). Measured on a 30x BAM: 0.7 s per 5 Mb against 8.6 s with cut, so minutes in all.
    static func regionHashes(bam: URL, output: URL, reference: ReferenceStatus, threads: String, gb: Double,
                             work: URL, tools: ToolSet) -> PipelineStep {
        let bamHash = work.appending(path: "bam.records.md5"), cramHash = work.appending(path: "cram.records.md5")
        let pieces = work.appending(path: "pieces", directoryHint: .isDirectory)
        return PipelineStep(CRAMSpeed.compareTitle, .task { context in
            try FileManager.default.createDirectory(at: pieces, withIntermediateDirectories: true)
            let counted = ForensicsReader.output(tools.samtools, ["idxstats", bam.path], environment: tools.environment, limit: 16 << 20)
            guard counted.status == 0, !counted.text.isEmpty else {
                throw NSError(domain: "GenACGT", code: 1, userInfo: [NSLocalizedDescriptionKey: "samtools idxstats could not read the BAM’s index: \(counted.text.suffix(200))"])
            }
            let index = counted.text
            var regions: [String] = []
            // Reads in each piece, to weigh progress by them: a 20 Mb piece of chr1 holds a million times what a decoy contig does.
            var regionReads: [Double] = []
            var unplaced = false
            var unplacedReads = 0.0
            for line in index.split(separator: "\n") {
                let f = line.split(separator: "\t").map(String.init)
                guard f.count >= 4, let length = Int(f[1]), let mapped = Int(f[2]) else { continue }
                if f[0] == "*" { unplaced = (Int(f[3]) ?? 0) > 0; unplacedReads = Double(f[3]) ?? 0; continue }
                guard mapped > 0 else { continue }
                var start = 1
                while start <= length {
                    let end = min(length, start + 20_000_000 - 1)
                    regions.append("\(f[0]):\(start)-\(end)")
                    regionReads.append(Double(mapped) * Double(end - start + 1) / Double(max(1, length)))
                    start = end + 1
                }
            }
            // The unplaced reads are one piece that can't be split: it starts first.
            if unplaced { regions.insert("*", at: 0); regionReads.insert(unplacedReads, at: 0) }
            let md5 = ToolCommand(URL(fileURLWithPath: "/sbin/md5"), ["-q"])
            var chains: [CommandChain] = []
            for (i, region) in regions.enumerated() {
                chains.append(CommandChain([ToolCommand(tools.samtools, ["view", "--keep-tag", "RG", bam.path, region]), md5],
                                           stdout: pieces.appending(path: "bam.\(i).md5")))
                // A CRAM's index gives only a few of the unplaced reads for "*" (5,014 of 52 million in a 30x CRAM, while
                // idxstats counts them all): they are read with a filter over the whole CRAM instead, which starts first.
                let cramArgs = region == "*"
                    ? ["view", "-@", "4", "--keep-tag", "RG", "-T", reference.fasta.path, "-e", #"rname=="*""#, output.path]
                    : ["view", "--keep-tag", "RG", "-T", reference.fasta.path, output.path, region]
                chains.append(CommandChain([ToolCommand(tools.samtools, cramArgs), md5], stdout: pieces.appending(path: "cram.\(i).md5")))
            }
            // Each piece's share of the work: its reads, and a start-up cost (a process and an index) in the same units, so
            // thousands of tiny contigs after the chromosomes count for what they are, not as much as a chromosome's piece.
            var running = 0.0
            var cumulative: [Double] = [0]
            for reads in regionReads { for _ in 0..<2 { running += reads + 300_000; cumulative.append(running) } }
            let total = chains.count
            let steps = cumulative, all = max(1, running)
            context.progress(0, "\(regions.count) pieces of the BAM and the CRAM")
            try await context.run(chains, parallel: max(1, Int(threads) ?? 4)) { n in
                let share = n < steps.count ? steps[n] / all : 1
                context.progress(min(0.99, share), "\(n) of \(total) pieces read and hashed")
            }
            var bamList: [String] = [], cramList: [String] = []
            let nothing = "d41d8cd98f00b204e9800998ecf8427e"
            for i in regions.indices {
                let a = ((try? String(contentsOf: pieces.appending(path: "bam.\(i).md5"), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let b = ((try? String(contentsOf: pieces.appending(path: "cram.\(i).md5"), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                // The MD5 of nothing on both sides: a stretch with no reads (a small BAM, a centromere), or a tool that read
                // nothing. The BAM's own count of the stretch tells which.
                var matches = !a.isEmpty && a == b
                if matches, a == nothing {
                    let count = ForensicsReader.output(tools.samtools, ["view", "-c", bam.path, regions[i]], environment: tools.environment, limit: 1 << 10)
                    matches = count.status == 0 && count.text.trimmingCharacters(in: .whitespacesAndNewlines) == "0"
                }
                guard matches else {
                    throw NSError(domain: "GenACGT", code: 1, userInfo: [NSLocalizedDescriptionKey: "The CRAM does not hold the same reads as the BAM in \(regions[i]) (piece \(i + 1) of \(regions.count))"])
                }
                bamList.append(a); cramList.append(b)
            }
            try bamList.joined(separator: "\n").write(to: bamHash, atomically: true, encoding: .utf8)
            try cramList.joined(separator: "\n").write(to: cramHash, atomically: true, encoding: .utf8)
            context.log("Every piece matches: \(regions.count) pieces of the BAM and the CRAM, read and hashed in parallel")
        }, weight: Cost.cramPerGB * gb * 2)
    }

    /// The check of a CRAM against its BAM: the same reads (each record's eleven fields and read group hashed on both
    /// sides, the other tags left out; the headers' @RG IDs the same) and the same counts (flagstat). On success the check is kept with the BAM (CRAMCheck), so
    /// Optimize can free the BAM.
    static func cramCheckSteps(bam: URL, output: URL, reference: ReferenceStatus, threads: String, gb: Double,
                               work: URL, tools: ToolSet, labOriginal: Bool = false) -> [PipelineStep] {
        // The check: the same reads (every record's text hashed on both sides), and the same counts (flagstat).
        let bamCount = work.appending(path: "bam.flagstat"), cramCount = work.appending(path: "cram.flagstat")
        let bamHash = work.appending(path: "bam.records.md5"), cramHash = work.appending(path: "cram.records.md5")
        return [
            // A BAM cut inside its first BGZF block makes `flagstat -@ N` (htslib 1.25) wait for ever; quickcheck ends at once
            // on it (exit 56, no EOF block), so the run fails with a reason instead of hanging (#2, htslib#2234).
            .run("Check the BAM is complete (quickcheck)", ToolCommand(tools.samtools, ["quickcheck", "-v", bam.path]), weight: 1),
            .run("Check the CRAM is complete (quickcheck)", ToolCommand(tools.samtools, ["quickcheck", "-v", output.path]), weight: 1),
            .run("Count the BAM's reads",ToolCommand(tools.samtools, ["flagstat", "-@", threads, bam.path]), stdout: bamCount, weight: Cost.indexPerGB * gb),
            // The CRAM decoded by `view -T` and counted from the stream (21 December 2026: samtools-rs' flagstat takes no
            // --input-fmt-option, "Check CRAM against BAM" failed at once; the counts are the same either way).
            .run("Count the CRAM's reads",
                 ToolCommand(tools.samtools, ["view", "-u", "-@", threads, "-T", reference.fasta.path, output.path]),
                 ToolCommand(tools.samtools, ["flagstat", "-@", threads, "-"]),
                 stdout: cramCount, weight: Cost.indexPerGB * gb),
            // Every record as text, streamed through a hash: the same bytes mean the same reads and tags.
            regionHashes(bam: bam, output: output, reference: reference, threads: threads, gb: gb, work: work, tools: tools),
            PipelineStep("Keep the check with the BAM", .task { context in
                let a = (try? String(contentsOf: bamCount, encoding: .utf8)) ?? "", b = (try? String(contentsOf: cramCount, encoding: .utf8)) ?? ""
                let ha = (try? String(contentsOf: bamHash, encoding: .utf8)) ?? "", hb = (try? String(contentsOf: cramHash, encoding: .utf8)) ?? ""
                guard !a.isEmpty, a == b, !ha.isEmpty, ha == hb else {
                    throw NSError(domain: "GenACGT", code: 1, userInfo: [NSLocalizedDescriptionKey: "The CRAM does not hold the same reads as the BAM"])
                }
                // Each record's read group is in its hash (--keep-tag RG); the groups it names must be the same in both headers.
                func groups(_ file: URL, _ extra: [String]) -> [String] {
                    ForensicsReader.output(tools.samtools, ["view", "-H"] + extra + [file.path], environment: tools.environment, limit: 32 << 20).text
                        .split(separator: "\n").filter { $0.hasPrefix("@RG") }
                        .compactMap { $0.split(separator: "\t").first { $0.hasPrefix("ID:") }.map(String.init) }.sorted()
                }
                guard groups(bam, []) == groups(output, ["-T", reference.fasta.path]) else {
                    throw NSError(domain: "GenACGT", code: 1, userInfo: [NSLocalizedDescriptionKey: "The CRAM's read groups (@RG) are not the BAM's"])
                }
                let check = CRAMCheck(cram: output)
                FileResults.write("cramcheck", try JSONEncoder().encode(check), for: bam)
                context.log("The CRAM holds the same reads as the BAM: every record's eleven fields and read group compared, the counts the same")
                // A CRAM that holds exactly the lab's reads is the lab's original in another format: kept with the CRAM.
                if labOriginal {
                    let copy = LabCopy(bam: bam.lastPathComponent, bamSize: InputScanner.size(bam), checkedAt: .now)
                    FileResults.write("labcopy", try JSONEncoder().encode(copy), for: output)
                    context.log("Marked as the lab’s original: the same reads as \(bam.lastPathComponent) (each record's eleven fields and read group; other tags not compared)")
                }
            }, weight: 0),
        ]
    }

    /// Checks an existing CRAM against its BAM, without making the CRAM again (an interrupted check starts here).
    public static func checkCRAM(bam: URL, cram: URL, reference: ReferenceStatus, folders: RunFolders,
                                 plan: ResourcePlan, tools: ToolSet, labOriginal: Bool = false, runID: UUID = UUID()) -> PipelinePlan {
        let work = workFolder(folders, runID)
        let log = logURL(folders, .cram, runID)
        let gb = gigabytes(InputScanner.size(bam))
        let steps: [PipelineStep] = [createFolders(folders, work: work)] + referenceSteps(reference, tools: tools, engine: nil)
            + cramCheckSteps(bam: bam, output: cram, reference: reference, threads: String(plan.threads), gb: gb, work: work, tools: tools,
                             labOriginal: labOriginal)
            + [cleanup(work)]
        var plan = PipelinePlan(kind: .cram, title: "Check CRAM against BAM", steps: steps, outputs: [],
                                environment: tools.environment, workingDirectory: folders.results, logURL: log)
        plan.gigabases = gb
        plan.reference = reference.fasta.lastPathComponent   // its build by the FASTA's name (GRCh38…, chm13…)
        return plan
    }

    /// The build's CRAM archive from its finished, indexed BAM, in stretches of the genome side by side (B1, 21 December 2026:
    /// with duplicates marked per bin there is no single markdup to write it with `--rs-also-output`). Each piece is a
    /// run of whole contigs in the header's order (a read belongs to one contig, so none is written twice), the reads placed
    /// nowhere last; the pieces are joined by `samtools cat` (their containers, the records the same as one CRAM of them all;
    /// the stock samtools, `SamtoolsRS.runnable`) and the CRAM indexed. `pieces` about twice the side-by-side count.
    /// The BAM is finished before this step, so a CRAM that fails (a full disk) never costs the build: the log says why, what
    /// was written goes, and `finalizeBAM` keeps the BAM. A cancel, a stop from outside, or a folder gone still ends the run.
    public static func cramByContigs(bam: URL, output: URL, reference: URL, tools: ToolSet, work: URL, parallel: Int,
                                     weight: Double) -> PipelineStep {
        PipelineStep("Write the CRAM archive", .task { context in
            let folder = work.appending(path: "cram-pieces", directoryHint: .isDirectory)
            do {
                try await writeCRAM(context, bam: bam, output: output, reference: reference, tools: tools, folder: folder, parallel: parallel)
            } catch let error as PipelineError where error.endsTheRun {
                throw error
            } catch {
                context.log("The CRAM archive failed: \(error.localizedDescription)")
                for url in [output, URL(fileURLWithPath: output.path + ".crai")] { try? FileManager.default.removeItem(at: url) }
            }
            try? FileManager.default.removeItem(at: folder)
        }, weight: weight)
    }

    private static func writeCRAM(_ context: StepContext, bam: URL, output: URL, reference: URL, tools: ToolSet, folder: URL,
                                  parallel: Int) async throws {
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let header = ForensicsReader.output(tools.samtools, ["view", "-H", bam.path], environment: tools.environment, limit: 64 << 20)
        guard header.status == 0 else { throw PipelineError.message("The BAM's header could not be read for its CRAM.") }
        let contigs: [(name: String, length: Int)] = header.text.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("@SQ") else { return nil }
            let fields = line.split(separator: "\t")
            guard let sn = fields.first(where: { $0.hasPrefix("SN:") }), let ln = fields.first(where: { $0.hasPrefix("LN:") }),
                  let length = Int(ln.dropFirst(3)) else { return nil }
            return (String(sn.dropFirst(3)), length)
        }
        guard !contigs.isEmpty else { throw PipelineError.message("The BAM names no contigs.") }
        let groups = cramGroups(contigs.map(\.length), pieces: max(2, parallel * 2))
        let each = "2"
        var chains: [CommandChain] = []
        var pieces: [URL] = []
        func piece(_ regions: [String]) {
            let file = folder.appending(path: String(format: "p%04d.cram", pieces.count))
            pieces.append(file)
            chains.append(CommandChain([ToolCommand(tools.samtools, ["view", "-@", each, "-O", "cram,version=3.1", "-T", reference.path,
                "--output-fmt-option", "embed_ref=1", "-o", file.path, bam.path] + regions)]))
        }
        for group in groups { piece(group.map { contigs[$0].name }) }
        piece(["*"])
        let total = chains.count
        try await context.run(chains, parallel: parallel, onEach: { done in
            context.progress(Double(done) / Double(total + 1), "\(done) of \(total) stretches written")
        })
        try? fm.removeItem(at: output)
        try await context.run([CommandChain([ToolCommand(tools.samtools, ["cat", "-o", output.path] + pieces.map(\.path))])], parallel: 1)
        try await context.run([CommandChain([ToolCommand(tools.samtools, ["index", "-@", String(max(2, parallel)), output.path])])], parallel: 1)
    }

    /// Contigs (by index, in header order) cut into about `pieces` runs of similar length; each run is contiguous, so the
    /// joined pieces keep the header's order.
    public static func cramGroups(_ lengths: [Int], pieces: Int) -> [[Int]] {
        let total = max(1, lengths.reduce(0, +))
        let target = max(1, total / max(1, pieces))
        var groups: [[Int]] = [], current: [Int] = [], size = 0
        for (i, length) in lengths.enumerated() {
            if !current.isEmpty && size + length > target { groups.append(current); current = []; size = 0 }
            current.append(i); size += length
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    public static func cram(bam: URL, size: Int64, assembly: String, coverage: Double?, reference: ReferenceStatus, kit: KitIdentity,
                            folders: RunFolders, plan: ResourcePlan, tools: ToolSet, headerLines: [String] = [], labOriginal: Bool = false,
                            runID: UUID = UUID()) -> PipelinePlan {
        let threads = String(plan.threads)
        let log = logURL(folders, .cram, runID)
        let work = workFolder(folders, runID)
        let named = folders.file(.cram, ArtifactNaming.fileName(kit: kit, assembly: assembly, coverage: coverage, ext: "cram"))
        let output = labOriginal ? named : besideLabCopy(named)
        let gb = gigabytes(size)
        let header = work.appending(path: "header.sam")
        let toCRAM = ToolCommand(tools.samtools, ["view", "-@", threads, "-O", "cram,version=3.1", "-T", reference.fasta.path,
                                                  "--output-fmt-option", "embed_ref=1", "-o", output.path, "-"])
        var convert: [PipelineStep] = []
        if headerLines.isEmpty {
            convert.append(.run("Convert to CRAM with the reference embedded", ToolCommand(tools.samtools, [
                "view", "-@", threads, "-O", "cram,version=3.1", "-T", reference.fasta.path, "--output-fmt-option", "embed_ref=1",
                "-o", output.path, bam.path]), weight: Cost.cramPerGB * gb))
        } else {
            // The kit card goes into the header: samtools reheader streams the BAM with a new header, no re-encoding.
            convert.append(PipelineStep("Add the kit card to the header", .task { context in
                let current = ForensicsReader.output(tools.samtools, ["view", "-H", bam.path], environment: tools.environment, limit: 64 << 20).text
                // The card and its Fact lines are written anew, not doubled (the M1's CRAM carried every Fact twice,
                // 26 November 2026); the lab's own header lines stay unless new ones come.
                let newLab = headerLines.contains(where: LabProvenance.isCarried)
                let kept = current.split(separator: "\n").map(String.init).filter { line in
                    !KitCard.isCardLine(line) && !line.hasPrefix("@CO\t" + LabProvenance.factPrefix)
                        && !(newLab && LabProvenance.isCarried(line))
                }
                // Each comment once: a BAM merged from lanes or parts carried the lab's lines once per lane.
                try (LabProvenance.uniqueComments(kept + headerLines).joined(separator: "\n") + "\n").write(to: header, atomically: true, encoding: .utf8)
            }, weight: 0))
            convert.append(PipelineStep("Convert to CRAM with the reference embedded", .chains([CommandChain([
                ToolCommand(tools.samtools, ["reheader", header.path, bam.path]), toCRAM])], parallel: 1), weight: Cost.cramPerGB * gb))
        }
        // samtools prints nothing while it converts: the step says how far through the BAM it has read.
        if let last = convert.indices.last {
            let total = max(1, InputScanner.size(bam))
            convert[last].probe = { pids in
                let read = OpenFiles.readPosition(of: bam.path, in: pids) ?? 0
                let written = InputScanner.size(output)
                let fraction = min(0.99, Double(read) / Double(total))
                return RunProgress(fraction: fraction, detail: read > 0
                    ? "\(read.formatted(.byteCount(style: .file))) of \(total.formatted(.byteCount(style: .file))) read, \(written.formatted(.byteCount(style: .file))) written"
                    : "starting")
            }
        }
        let verify = cramCheckSteps(bam: bam, output: output, reference: reference, threads: threads, gb: gb, work: work, tools: tools,
                                    labOriginal: labOriginal)

        let steps: [PipelineStep] = [
            createFolders(folders, work: work),
        ] + referenceSteps(reference, tools: tools, engine: nil) + convert + [
            .run("Index the CRAM (.crai)", ToolCommand(tools.samtools, ["index", "-@", threads, output.path]), weight: Cost.indexPerGB * gb),
            .run("Check the CRAM", ToolCommand(tools.samtools, ["quickcheck", "-v", output.path]), weight: 1),
            PipelineStep("Record the CRAM", .task { context in
                let ratio = Double(InputScanner.size(output)) / Double(max(1, InputScanner.size(bam)))
                context.log("CRAM is \(ratio.formatted(.percent.precision(.fractionLength(0)))) of the BAM")
                try record(ProducedArtifact(stage: .cram, assembly: assembly, path: output.path,
                                            companions: [output.path + ".crai"], coverage: coverage), log: log)
            }, weight: 0),
        ] + verify + [
            cleanup(work),
        ]
        var plan = PipelinePlan(kind: .cram, title: "Archive as CRAM", steps: steps, outputs: [],
                                environment: tools.environment, workingDirectory: folders.results, logURL: log)
        plan.gigabases = gb
        plan.partials = [output]
        plan.checksWhatItRecorded = true
        // Its build, for what is said of it (the phone's "GenACGT makes a CRAM on 38", Active's colour).
        plan.reference = assembly
        return plan
    }
}
