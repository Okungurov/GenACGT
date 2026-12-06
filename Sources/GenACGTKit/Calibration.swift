import Foundation
import Synchronization

/// A short test of this Mac's speed (28 November 2026, the person's idea): the bundled aligners and samtools on a small made-up
/// genome, and Temp's disk written and read past the cache. It measures what `ChipSpeed` otherwise takes from a table of chip
/// generations, which guessed an M1 Pro's T2T build 28% short. Every Mac's score sits beside the runs measured on it (the shipped
/// book holds the M5 Pro's and the M1 Pro's), so a run timed on one Mac is carried to another by the two scores.
///
/// What it does not see: a genome of 8 Mb fits in the chip's caches, so memory compression under a 7 GB T2T index on 16 GB and
/// a QLC disk that slows once its cache is full are not in it. Each Mac's own runs still correct the estimates (`macFactor`).
public struct CalibrationScore: Codable, Sendable, Equatable {
    public var chip: String
    public var cores: Int
    public var memoryGB: Int
    public var date: Date
    /// The test's version: a score of another version is not compared with this one's.
    public var version: Int
    public var threads: Int
    /// `SpeedBook.effectiveCores` for those threads on this Mac, so scores compare per core without the Mac's profile.
    public var effectiveCores: Double
    /// Megabases of reads aligned.
    public var megabases: Double
    public var minibwaSeconds: Double
    public var bwaSeconds: Double
    public var sortSeconds: Double
    /// Temp's disk, written and read past the cache; nil when it could not be measured.
    public var diskWriteMBps: Double?
    public var diskReadMBps: Double?

    /// Seconds one effective core spends on a megabase: the number the Macs are compared by.
    public var minibwaWork: Double { minibwaSeconds * effectiveCores / megabases }
    public var bwaWork: Double { bwaSeconds * effectiveCores / megabases }
}

public enum Calibration {
    public static let version = 1

    /// What the test is doing, for Active.
    public enum Stage: String, Sendable, CaseIterable {
        case genome = "Making a test genome"
        case index = "Indexing it"
        case minibwa = "Aligning with minibwa"
        case bwa = "Aligning with bwa mem"
        case sort = "Sorting"
        case disk = "Writing and reading Temp"

        /// Share of the test's time each stage takes (measured on the M5 Pro).
        var weight: Double {
            switch self {
            case .genome: 0.08
            case .index: 0.07
            case .minibwa: 0.2
            case .bwa: 0.45
            case .sort: 0.08
            case .disk: 0.12
            }
        }

        /// Share of the test done when this stage starts.
        public var start: Double {
            Stage.allCases.prefix { $0 != self }.map(\.weight).reduce(0, +)
        }
    }

    public enum Failure: Error, LocalizedError {
        case noMinibwa
        case tool(String, Int32)
        public var errorDescription: String? {
            switch self {
            case .noMinibwa: "minibwa is not in the app's bundled tools."
            case .tool(let name, let status): "\(name) ended with status \(status) during the speed test."
            }
        }
    }

    /// Runs the test in a folder of its own inside `work` (Temp), removed after, whatever happens.
    /// `pairs` is the read pairs aligned (150 bp each end); `diskMB` what is written to Temp.
    public static func run(tools: ToolSet, work: URL, profile: HardwareProfile, pairs: Int = 600_000, diskMB: Int = 1024,
                           stage: @Sendable (Stage) -> Void = { _ in }) async throws -> CalibrationScore {
        guard let minibwa = tools.minibwa else { throw Failure.noMinibwa }
        let folder = work.appending(path: "genacgt-speedtest-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let threads = max(1, profile.totalCores)
        let t = String(threads)

        stage(.genome)
        let (reference, r1, r2) = try writeTestGenome(in: folder, pairs: pairs)
        let megabases = Double(pairs * 2 * readLength) / 1_000_000

        stage(.index)
        _ = try await timed("minibwa index", tools.environment, folder, [minibwa.path, "index", reference.path, reference.path])
        _ = try await timed("bwa index", tools.environment, folder, [tools.bwa.path, "index", reference.path])

        // As the builds run them: the aligner piped into samtools writing a fast-compressed BAM.
        let group = #"@RG\tID:test\tSM:test"#
        stage(.minibwa)
        let mini = folder.appending(path: "minibwa.bam")
        let miniSeconds = try await timed("minibwa map", tools.environment, folder,
            pipe: [[minibwa.path, "map", "-t", t, "-Y", "-R", group, reference.path, r1.path, r2.path],
                   [tools.samtools.path, "view", "-b", "-1", "-o", mini.path, "-"]])
        stage(.bwa)
        let bwaOut = folder.appending(path: "bwa.bam")
        let bwaSeconds = try await timed("bwa mem", tools.environment, folder,
            pipe: [[tools.bwa.path, "mem", "-t", t, "-K", "100000000", "-Y", "-R", group, reference.path, r1.path, r2.path],
                   [tools.samtools.path, "view", "-b", "-1", "-o", bwaOut.path, "-"]])
        stage(.sort)
        let sortSeconds = try await timed("samtools sort", tools.environment, folder,
            [tools.samtools.path, "sort", "-@", t, "-m", "512M", "-l", "1", "-T", folder.appending(path: "sort").path,
             "-o", folder.appending(path: "sorted.bam").path, mini.path])
        stage(.disk)
        let disk = diskSpeed(in: folder, megabytes: diskMB)

        return CalibrationScore(chip: profile.chip, cores: profile.totalCores, memoryGB: Int(profile.physicalMemory >> 30), date: .now,
                                version: version, threads: threads, effectiveCores: SpeedBook.effectiveCores(threads, profile: profile),
                                megabases: megabases, minibwaSeconds: miniSeconds, bwaSeconds: bwaSeconds, sortSeconds: sortSeconds,
                                diskWriteMBps: disk?.write, diskReadMBps: disk?.read)
    }

    static let readLength = 150

    /// A made-up genome of `contigs` contigs of 4 Mb, too big for the chip's caches as a real genome is, with repeats as a real
    /// genome has them: a fifth of it is copies of 300 bp (an Alu's length) and 6 kb (a LINE's) of a few families, each copy
    /// 2-15% changed, so mapping qualities and second hits are worked out; read pairs from it with 0.5% wrong bases and
    /// inserts of 300-400 bp.
    static func writeTestGenome(in folder: URL, pairs: Int, contigs count: Int = 8, seed: UInt64 = 2026) throws -> (URL, URL, URL) {
        var rng = SplitMix64(seed: seed)
        let bases = Array("ACGT".utf8)
        let contigLength = 4_000_000
        var contigs: [[UInt8]] = (0..<count).map { _ in (0..<contigLength).map { _ in bases[Int(rng.next() % 4)] } }
        let families: [[UInt8]] = (0..<12).map { family in
            (0..<(family < 8 ? 300 : 6_000)).map { _ in bases[Int(rng.next() % 4)] }
        }
        var copied = 0
        while copied < count * contigLength / 5 {
            let family = families[Int(rng.next() % UInt64(families.count))]
            let to = Int(rng.next() % UInt64(count))
            let at = Int(rng.next() % UInt64(contigLength - family.count))
            let change = 2 + Int(rng.next() % 14)
            for i in 0..<family.count {
                contigs[to][at + i] = Int(rng.next() % 100) < change ? bases[Int(rng.next() % 4)] : family[i]
            }
            copied += family.count
        }
        let reference = folder.appending(path: "test.fa")
        var fasta = Data()
        for (index, contig) in contigs.enumerated() {
            fasta.append(contentsOf: Array(">t\(index + 1)\n".utf8))
            var start = 0
            while start < contig.count {
                fasta.append(contentsOf: contig[start..<min(start + 80, contig.count)])
                fasta.append(10)
                start += 80
            }
        }
        try fasta.write(to: reference)

        func complement(_ base: UInt8) -> UInt8 {
            switch base { case 65: 84; case 84: 65; case 67: 71; default: 67 }
        }
        let quality = [UInt8](repeating: 73, count: readLength)
        let r1 = folder.appending(path: "test_R1.fastq"), r2 = folder.appending(path: "test_R2.fastq")
        FileManager.default.createFile(atPath: r1.path, contents: nil)
        FileManager.default.createFile(atPath: r2.path, contents: nil)
        let out1 = try FileHandle(forWritingTo: r1), out2 = try FileHandle(forWritingTo: r2)
        defer { try? out1.close(); try? out2.close() }
        var chunk1 = Data(), chunk2 = Data()
        func makeRead(_ contig: [UInt8], at start: Int, reverse: Bool, rng: inout SplitMix64) -> [UInt8] {
            var read = Array(contig[start..<start + readLength])
            if reverse { read = read.reversed().map(complement) }
            for i in 0..<readLength where rng.next() % 200 == 0 { read[i] = bases[Int(rng.next() % 4)] }
            return read
        }
        for pair in 0..<pairs {
            let contig = contigs[Int(rng.next() % UInt64(count))]
            let insert = 300 + Int(rng.next() % 101)
            let start = Int(rng.next() % UInt64(contigLength - insert))
            let name = Array("@p\(pair)\n".utf8)
            chunk1.append(contentsOf: name)
            chunk1.append(contentsOf: makeRead(contig, at: start, reverse: false, rng: &rng))
            chunk1.append(contentsOf: Array("\n+\n".utf8)); chunk1.append(contentsOf: quality); chunk1.append(10)
            chunk2.append(contentsOf: name)
            chunk2.append(contentsOf: makeRead(contig, at: start + insert - readLength, reverse: true, rng: &rng))
            chunk2.append(contentsOf: Array("\n+\n".utf8)); chunk2.append(contentsOf: quality); chunk2.append(10)
            if chunk1.count > 8 << 20 {
                try out1.write(contentsOf: chunk1); try out2.write(contentsOf: chunk2)
                chunk1.removeAll(keepingCapacity: true); chunk2.removeAll(keepingCapacity: true)
            }
        }
        try out1.write(contentsOf: chunk1); try out2.write(contentsOf: chunk2)
        return (reference, r1, r2)
    }

    /// Runs one command, or several piped, and returns the seconds they took; a failure throws with the first failing tool.
    static func timed(_ name: String, _ environment: [String: String], _ folder: URL, _ command: [String]) async throws -> Double {
        try await timed(name, environment, folder, pipe: [command])
    }

    static func timed(_ name: String, _ environment: [String: String], _ folder: URL, pipe commands: [[String]]) async throws -> Double {
        let processes = commands.map { command -> Process in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: command[0])
            process.arguments = Array(command.dropFirst())
            process.environment = environment
            process.currentDirectoryURL = folder
            process.standardError = FileHandle.nullDevice
            return process
        }
        for i in 0..<(processes.count - 1) {
            let pipe = Pipe()
            processes[i].standardOutput = pipe
            processes[i + 1].standardInput = pipe
        }
        processes.first?.standardInput = FileHandle.nullDevice
        processes.last?.standardOutput = FileHandle.nullDevice
        try Task.checkCancellation()
        let ended = Mutex(0)
        let total = processes.count
        // A run started meanwhile cancels the test: its tools end at once, so the run has every core.
        let pids = Mutex<[Int32]>([])
        let started = Date.now
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                for process in processes {
                    process.terminationHandler = { _ in
                        let all = ended.withLock { count in count += 1; return count == total }
                        if all { continuation.resume() }
                    }
                }
                do {
                    for process in processes {
                        try process.run()
                        pids.withLock { $0.append(process.processIdentifier) }
                    }
                } catch {
                    for process in processes where process.isRunning { process.terminate() }
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            for pid in pids.withLock({ $0 }) { kill(pid, SIGTERM) }
        }
        try Task.checkCancellation()
        let seconds = Date.now.timeIntervalSince(started)
        if let failed = processes.first(where: { $0.terminationStatus != 0 }) {
            throw Failure.tool(name, failed.terminationStatus)
        }
        return seconds
    }

    /// Megabytes a second written (then synced) and read, both past the file cache (F_NOCACHE), in 8 MB blocks.
    static func diskSpeed(in folder: URL, megabytes: Int) -> (write: Double, read: Double)? {
        let path = folder.appending(path: "disk.bin").path
        let block = 8 << 20
        var buffer = [UInt8](repeating: 0, count: block)
        for i in stride(from: 0, to: block, by: 4096) { buffer[i] = UInt8(truncatingIfNeeded: i >> 12) }
        let blocks = max(1, megabytes / 8)
        let fd = Darwin.open(path, O_CREAT | O_WRONLY | O_TRUNC, 0o600)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_NOCACHE, 1)
        let writeStart = Date.now
        for _ in 0..<blocks {
            guard buffer.withUnsafeBytes({ Darwin.write(fd, $0.baseAddress, block) }) == block else { close(fd); return nil }
        }
        _ = fcntl(fd, F_FULLFSYNC)
        close(fd)
        let writeSeconds = Date.now.timeIntervalSince(writeStart)
        let rfd = Darwin.open(path, O_RDONLY)
        guard rfd >= 0 else { return nil }
        _ = fcntl(rfd, F_NOCACHE, 1)
        let readStart = Date.now
        var total = 0
        while true {
            let got = buffer.withUnsafeMutableBytes { Darwin.read(rfd, $0.baseAddress, block) }
            if got <= 0 { break }
            total += got
        }
        close(rfd)
        let readSeconds = Date.now.timeIntervalSince(readStart)
        unlink(path)
        guard writeSeconds > 0, readSeconds > 0, total > 0 else { return nil }
        let mb = Double(blocks * block) / 1_048_576
        return (mb / writeSeconds, Double(total) / 1_048_576 / readSeconds)
    }

    // MARK: The book of scores

    public static func read(_ url: URL) -> [CalibrationScore] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([CalibrationScore].self, from: data)) ?? []
    }

    public static func record(_ score: CalibrationScore, in url: URL) {
        let all = Array((read(url) + [score]).suffix(50))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        if let data = try? encoder.encode(all) { try? data.write(to: url, options: .atomic) }
    }

    /// Per-core speed against an M1's for every chip with a score, from the scores: the chip's work per megabase against an
    /// M1's (minibwa's and bwa's ratios, their geometric mean). With no first-generation chip scored, a scored chip's table
    /// factor is the anchor, so only the ratios between scored chips are measured.
    public static func factors(_ scores: [CalibrationScore]) -> [String: Double] {
        let current = scores.filter { $0.version == version && $0.megabases > 0 && $0.minibwaSeconds > 0 && $0.bwaSeconds > 0 }
        func median(_ values: [Double]) -> Double { let s = values.sorted(); return s[s.count / 2] }
        let byChip = Dictionary(grouping: current, by: \.chip).mapValues { list in
            (mini: median(list.map(\.minibwaWork)), bwa: median(list.map(\.bwaWork)))
        }
        guard let anchor = byChip.keys.sorted(by: { (ChipSpeed.generation($0) ?? 99, $0) < (ChipSpeed.generation($1) ?? 99, $1) }).first,
              let base = byChip[anchor] else { return [:] }
        let anchorFactor = ChipSpeed.tableFactor(anchor)
        return byChip.mapValues { work in
            anchorFactor * ((base.mini / work.mini) * (base.bwa / work.bwa)).squareRoot()
        }
    }
}
