import Foundation

/// Measured build times, so estimates come from real runs instead of a guess.
///   - The app ships a book of verified runs (BundledResources/speedbook/speedbook.json): a Mac with
///     the same chip gets those times from its first run.
///   - Every finished build on this Mac is added to a local book, which weighs more: the time
///     depends on this Mac and on the test (gigabases, FASTQ or BAM/CRAM, GRCh37 or T2T).
/// Nothing leaves the Mac. "Export Speed Book…" writes the local book for the bundled one.
public struct SpeedRun: Codable, Sendable, Equatable {
    public var chip: String
    public var totalCores: Int
    public var memoryGB: Int
    public var engine: AlignerEngine
    /// "GRCh37" (fast builds: hg19, GRCh37, GRCh38) or "T2T".
    public var target: String
    /// "fastq", "bam", or "cram".
    public var source: String
    public var threads: Int
    public var gigabases: Double
    public var seconds: Double
    public var date: Date
    /// Each step's own time, from runs that timed them (nil in books written before).
    public var steps: [StepTime]?
    /// What was built from (nil in books written before): the reads' size, lab, and where the work went.
    public var facts: Facts?

    /// The build's input and conditions, so a later estimate can weigh runs like the one it estimates.
    /// No kit ID or person: a bundled book ships with the app.
    public struct Facts: Codable, Sendable, Equatable {
        /// The lab whose reads these were (Nebula, Dante, MyHeritage…); "Lab" or nil when unknown.
        public var lab: String?
        /// The source file(s) on disk, bytes.
        public var sourceBytes: Int64?
        /// The build the source was aligned to (a realign): GRCh37, GRCh38, T2T.
        public var sourceBuild: String?
        /// Reads in the source and their mean length (from its statistics or the FASTQ).
        public var reads: Int?
        public var readLength: Double?
        /// Paired-end reads (false: Ultima's single-end).
        public var paired: Bool?
        /// Mean depth of the source over the genome.
        public var coverage: Double?
        /// The build made: GRCh37, GRCh38, T2T (target groups GRCh37 and GRCh38 as one).
        public var builtOn: String?
        /// Whether the source and Temp sat on the Mac's internal disk.
        public var sourceInternal: Bool?
        public var tempInternal: Bool?
        /// The aligner's version, for a book that lasts across updates.
        public var alignerVersion: String?
        public var note: String?
        /// What produced this time (19 December 2026, the person's rule: every speed says where, on what and when it was
        /// measured; November's C-tools builds mixed with samtools-rs ones made a 40 min build say 73 at its start).
        /// `generation`: the tools and pipeline (`SpeedBook.generation`); estimates use runs of the same generation first.
        public var generation: String?
        /// GenACGT's version and build ("26.4.2 (202612191400)"), the Mac's name, and whether a test copy made it
        /// (GENACGT_DATABASE). The Mac's name stays on this Mac: no book that ships holds one.
        public var appVersion: String?
        public var mac: String?
        public var testCopy: Bool?

        public init(lab: String? = nil, sourceBytes: Int64? = nil, sourceBuild: String? = nil, reads: Int? = nil,
                    readLength: Double? = nil, paired: Bool? = nil, coverage: Double? = nil, builtOn: String? = nil,
                    sourceInternal: Bool? = nil, tempInternal: Bool? = nil, alignerVersion: String? = nil, note: String? = nil) {
            self.lab = lab; self.sourceBytes = sourceBytes; self.sourceBuild = sourceBuild; self.reads = reads
            self.readLength = readLength; self.paired = paired; self.coverage = coverage; self.builtOn = builtOn
            self.sourceInternal = sourceInternal; self.tempInternal = tempInternal; self.alignerVersion = alignerVersion; self.note = note
        }

        /// On the Mac's internal disk (nil when the volume can't be read).
        public static func isInternal(_ url: URL) -> Bool? {
            var folder = url.standardizedFileURL
            while !FileManager.default.fileExists(atPath: folder.path), folder.pathComponents.count > 1 { folder.deleteLastPathComponent() }
            return (try? folder.resourceValues(forKeys: [.volumeIsInternalKey]))?.volumeIsInternal
        }
    }

    /// One step of a build: its title, its weight in the plan, and the seconds it took.
    public struct StepTime: Codable, Sendable, Equatable {
        public var title: String
        public var weight: Double
        public var seconds: Double
        public init(title: String, weight: Double, seconds: Double) {
            self.title = title
            self.weight = weight
            self.seconds = seconds
        }
    }

    /// The steps' times as lines at the end of a run's log, so each step's time is kept whatever the log file held
    /// (1 December 2026: a GRCh38 build's stored log ended at its aligner's first line, and its steps' times were gone).
    public static func summary(_ steps: [StepTime]) -> String {
        guard !steps.isEmpty else { return "" }
        func time(_ seconds: Double) -> String {
            let s = Int(seconds.rounded()), h = s / 3600, m = s % 3600 / 60, r = s % 60
            return h > 0 ? "\(h)h \(m)m \(r)s" : m > 0 ? "\(m)m \(r)s" : "\(r)s"
        }
        return (["# Step times"] + steps.map { "#   \($0.title): \(time($0.seconds))" }).joined(separator: "\n") + "\n"
    }

    public init(chip: String, totalCores: Int, memoryGB: Int, engine: AlignerEngine, target: String, source: String,
                threads: Int, gigabases: Double, seconds: Double, date: Date = .now, steps: [StepTime]? = nil, facts: Facts? = nil) {
        self.steps = steps
        self.facts = facts
        self.chip = chip
        self.totalCores = totalCores
        self.memoryGB = memoryGB
        self.engine = engine
        self.target = target
        self.source = source
        self.threads = threads
        self.gigabases = gigabases
        self.seconds = seconds
        self.date = date
    }
}

public enum SpeedBook {
    /// What an estimate rests on.
    public enum Basis: Equatable, Sendable {
        /// Runs on this Mac.
        case thisMac(runs: Int)
        /// Verified runs on a Mac with the same chip, shipped with the app.
        case sameChip(chip: String, runs: Int)
        /// Runs of other Macs (or other builds of this one), carried here by their chips' speed and the work's kind;
        /// `calibrated`: this Mac's own runs that set how far it runs from that.
        case otherMacs(runs: Int, calibrated: Int)
        /// No measurement yet: the aligner's published speed.
        case rough
    }

    public struct Estimate: Equatable, Sendable {
        public var seconds: Double
        public var basis: Basis
    }

    /// Thread-seconds per gigabase before any measurement (alignment plus sort, duplicates, index), for paired 150 bp
    /// reads from FASTQ. Measured on an M5 Pro (24 GB, 17 threads), a 30x Nebula kit realigned from its CRAM to GRCh38
    /// (111 Gbp): minibwa 94 minutes (600 after the CRAM's 1.25), bwa mem 3 h 52 min (1,480). Rounded up: the
    /// minibwa run waited on collate, and other Macs and reads differ; MyHeritage's long single-end Ultima reads took
    /// bwa mem about 5,000 on T2T.
    public static let defaults: [AlignerEngine: Double] = [.bwaMem: 1_600, .minibwa: 650]
    /// Extra work before the aligner: name-collating a BAM, and decoding a CRAM.
    static let sourceFactor: [String: Double] = ["fastq": 1, "bam": 1.15, "cram": 1.25]
    /// T2T-CHM13 is a little larger and has more repeats than GRCh37.
    static let targetFactor: [String: Double] = ["GRCh37": 1, "T2T": 1.1]

    /// Runs smaller than this say little about real speed (start-up and index loading dominate).
    public static let minimumGigabases = 0.5
    public static let minimumSeconds = 60.0

    /// "Core work" that `threads` threads get done, fastest cluster first: the fastest cluster counts 1,
    /// the next 0.8 (M5 Pro: Performance after Super), an Efficiency cluster 0.35.
    public static func effectiveCores(_ threads: Int, profile: HardwareProfile) -> Double {
        var left = max(1, threads), total = 0.0
        for (index, cluster) in profile.clusters.enumerated() where left > 0 {
            let weight = cluster.isEfficiency ? 0.35 : (index == 0 ? 1 : 0.8)
            let used = min(left, cluster.cores)
            total += Double(used) * weight
            left -= used
        }
        return total + Double(left) * 0.35
    }

    /// The tools and pipeline a build runs with, as one word a speed is kept under: minibwa C or samtools-rs' port, samtools
    /// C or samtools-rs, the sort in bins or not. Runs of another generation are another machine as far as speed goes.
    public static func generation(tools: ToolSet, engine: AlignerEngine = .minibwa) -> String {
        let mapper = engine == .bwaMem ? BWAMem4.toolName : tools.useMinibwaRS && tools.minibwaRS != nil ? "minibwa-rs" : "minibwa"
        let samtools = tools.port != nil ? "samtools-rs" : "samtools"
        return [mapper, samtools, tools.bins != nil ? "bins" : "sort"].joined(separator: "+")
    }

    /// Runs of `generation` when there are any, else all of them (a book written before generations were kept).
    static func sameGeneration(_ runs: [SpeedRun], _ generation: String?) -> [SpeedRun] {
        guard let generation else { return runs }
        let same = runs.filter { $0.facts?.generation == generation }
        return same.isEmpty ? runs : same
    }

    /// Time for a build: from this Mac's runs, else the bundled runs of the same chip, else the defaults.
    /// Runs on the same target count; the same source and bigger, newer runs weigh more.
    public static func estimate(gigabases: Double, engine: AlignerEngine, target: String, source: String, threads: Int,
                                profile: HardwareProfile, local: [SpeedRun], bundled: [SpeedRun], generation: String? = nil) -> Estimate {
        // bwa-mem4's time is told from minibwa's (`mem4Factor`): the book's bwa mem builds are of bwa itself, three times slower.
        if engine == .bwaMem {
            var told = estimate(gigabases: gigabases, engine: .minibwa, target: target, source: source, threads: threads,
                                profile: profile, local: local, bundled: bundled, generation: generation)
            told.seconds *= mem4Factor
            return told
        }
        let local = local.filter { $0.facts?.generation?.hasPrefix(BWAMem4.toolName) != true }
        let effective = effectiveCores(threads, profile: profile)
        // Shipped builds of the generation asked for tell minibwa's time, and with them this Mac's own of it alone: after an
        // update its older ones (twice as long) would tell the first build's. bwa mem's time, and any other generation's, comes
        // from the shipped builds before generations were kept, which `engineFactor` was measured on.
        func isAsked(_ run: SpeedRun) -> Bool { run.facts?.generation == generation }
        let told = engine == .minibwa && generation != nil && bundled.contains(where: isAsked)
        let shipped = bundled.filter { told ? isAsked($0) : $0.facts?.generation == nil }
        let own = told ? local.filter(isAsked) : local
        func rate(_ runs: [SpeedRun]) -> Double? {
            let matching = sameGeneration(runs.filter { $0.engine == engine && $0.target == target && $0.chip == profile.chip }, generation)
            guard !matching.isEmpty else { return nil }
            var sum = 0.0, weights = 0.0
            for run in matching {
                // Core-seconds per gigabase, corrected for this source.
                let perGbp = run.seconds * effectiveCores(run.threads, profile: profile) / run.gigabases
                    / (sourceFactor[run.source] ?? 1) * (sourceFactor[source] ?? 1)
                let age = max(0, Date.now.timeIntervalSince(run.date)) / 86_400
                let weight = (run.source == source ? 2 : 1) * log2(1 + run.gigabases) / (1 + age / 90)
                sum += perGbp * weight
                weights += weight
            }
            return sum / weights
        }
        if let rate = rate(own) {
            let runs = sameGeneration(own.filter { $0.engine == engine && $0.target == target && $0.chip == profile.chip }, generation).count
            return Estimate(seconds: rate * gigabases / effective, basis: .thisMac(runs: runs))
        }
        if let rate = rate(shipped) {
            let runs = sameGeneration(shipped.filter { $0.engine == engine && $0.target == target && $0.chip == profile.chip }, generation).count
            return Estimate(seconds: rate * gigabases / effective, basis: .sameChip(chip: profile.chip, runs: runs))
        }
        // Nothing of this kind on this chip: every run there is, of any Mac and kind, carried here; then how far this Mac
        // ran from such a carry on its own runs (its memory, disks, and reads say what no table does).
        // The shipped runs of this chip's other kinds count most (`carry` weighs the same chip three times), other chips' after.
        let factor = macFactor(local: own, others: shipped, profile: profile)
        if let carried = carry(shipped, engine: engine, target: target, source: source, threads: threads, profile: profile) {
            return Estimate(seconds: carried.seconds * gigabases * (factor?.value ?? 1),
                            basis: .otherMacs(runs: carried.runs, calibrated: factor?.runs ?? 0))
        }
        // No other Mac's runs: this Mac's builds of other kinds, carried to this one (they are this Mac already).
        if let carried = carry(local.filter { $0.chip == profile.chip }, engine: engine, target: target, source: source, threads: threads, profile: profile) {
            return Estimate(seconds: carried.seconds * gigabases, basis: .otherMacs(runs: carried.runs, calibrated: carried.runs))
        }
        let perThread = (defaults[engine] ?? 4_700) * (sourceFactor[source] ?? 1) * (targetFactor[target] ?? 1)
            * ChipSpeed.factor(defaultsChip) / ChipSpeed.factor(profile.chip)
        return Estimate(seconds: perThread * gigabases / effective * (factor?.value ?? 1), basis: .rough)
    }

    /// The chip the defaults were measured on.
    static let defaultsChip = "Apple M5 Pro"
    /// bwa-mem4's time against minibwa's: 1,339 s against 1,231 (30x on the M5 Pro, 24 December 2026).
    static let mem4Factor = 1.1
    /// bwa's own work against minibwa's, for the book's builds from before 25 December 2026 (a 30x kit on an M5 Pro: 3 h 52 min against 94 min).
    static let engineFactor: [AlignerEngine: Double] = [.minibwa: 1, .bwaMem: defaults[.bwaMem]! / defaults[.minibwa]!]

    /// Cores a run used, counted as this Mac counts its own when it was this Mac's chip, else its threads at a mix of fast
    /// and efficiency cores.
    static func cores(of run: SpeedRun, profile: HardwareProfile) -> Double {
        run.chip == profile.chip ? effectiveCores(run.threads, profile: profile) : Double(min(run.threads, run.totalCores)) * 0.87
    }

    /// Seconds per gigabase for the work asked, carried from runs of any chip and kind: each run's core-seconds per
    /// gigabase in M1 cores, its source, build, and aligner taken out, then this request's put in. Runs of the same aligner
    /// and build weigh most, then the same chip, then bigger and newer ones.
    static func carry(_ runs: [SpeedRun], engine: AlignerEngine, target: String, source: String, threads: Int,
                      profile: HardwareProfile) -> (seconds: Double, runs: Int)? {
        let usable = runs.filter { $0.gigabases >= minimumGigabases && $0.seconds >= minimumSeconds }
        guard !usable.isEmpty else { return nil }
        var sum = 0.0, weights = 0.0
        for run in usable {
            let work = run.seconds * cores(of: run, profile: profile) * ChipSpeed.factor(run.chip) / run.gigabases
                / (sourceFactor[run.source] ?? 1) / (targetFactor[run.target] ?? 1) / (engineFactor[run.engine] ?? 1)
            let age = max(0, Date.now.timeIntervalSince(run.date)) / 86_400
            let kind: Double = run.engine == engine && run.target == target ? 4 : run.engine == engine ? 2 : 1
            let chip: Double = run.chip == profile.chip ? 3 : ChipSpeed.generation(run.chip) == ChipSpeed.generation(profile.chip) ? 2 : 1
            let weight = kind * chip * log2(1 + run.gigabases) / (1 + age / 90)
            sum += work * weight
            weights += weight
        }
        let work = sum / weights * (sourceFactor[source] ?? 1) * (targetFactor[target] ?? 1) * (engineFactor[engine] ?? 1)
        return (work / effectiveCores(threads, profile: profile) / ChipSpeed.factor(profile.chip), usable.count)
    }

    /// How much slower (above 1) or faster this Mac ran its own builds than other Macs' runs carried to it predicted: the
    /// median over its runs, so every build here corrects the next estimate of any kind. Nil before this Mac has one.
    static func macFactor(local: [SpeedRun], others: [SpeedRun], profile: HardwareProfile) -> (value: Double, runs: Int)? {
        let ratios = local.filter { $0.chip == profile.chip && $0.gigabases >= minimumGigabases && $0.seconds >= minimumSeconds }.compactMap { run -> Double? in
            guard let carried = carry(others, engine: run.engine, target: run.target, source: run.source, threads: run.threads, profile: profile) else { return nil }
            return run.seconds / (carried.seconds * run.gigabases)
        }.sorted()
        guard !ratios.isEmpty else { return nil }
        return (ratios[ratios.count / 2], ratios.count)
    }

    /// Seconds per weight unit for each step title, the median over this Mac's runs of the same target and source
    /// (the same step in the same plan order), nil where no run timed it.
    public static func learnedRates(_ runs: [SpeedRun], titles: [String], target: String, source: String) -> [Double?] {
        let matching = runs.filter { $0.target == target && $0.source == source }
        let timed: [SpeedRun.StepTime] = matching.flatMap { $0.steps ?? [] }
        return titles.map { (title: String) -> Double? in
            var rates: [Double] = []
            for step in timed where step.title == title && step.weight > 0 && step.seconds > 0 {
                rates.append(step.seconds / step.weight)
            }
            guard !rates.isEmpty else { return nil }
            rates.sort()
            return rates[rates.count / 2]
        }
    }

    /// "GRCh37" for the fast builds, "T2T" for T2T-CHM13.
    public static func target(_ build: GenomeBuild?) -> String { build == .t2t ? "T2T" : "GRCh37" }

    // MARK: Files

    public static func read(_ url: URL) -> [SpeedRun] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return ((try? decoder.decode([SpeedRun].self, from: data)) ?? []).map(\.withoutOnceSteps)
    }

    /// A step a build runs once per reference, not per kit: the aligner's index, the FASTA's .fai. Its time is no build's.
    public static func isOnceStep(_ title: String) -> Bool {
        title.hasPrefix("Build the minibwa index") || title.hasPrefix("Build the BWA index") || title.hasPrefix("Index the reference")
    }

    public static func write(_ runs: [SpeedRun], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(runs).write(to: url, options: .atomic)
    }

    /// Adds a finished build to a book, when it is big enough to say something.
    public static func record(_ run: SpeedRun, in url: URL) {
        let run = run.withoutOnceSteps
        guard run.gigabases >= minimumGigabases, run.seconds >= minimumSeconds else { return }
        try? write(read(url) + [run], to: url)
    }
}

extension SpeedRun {
    /// The build without the steps it ran once per reference (`SpeedBook.isOnceStep`): an M1's first build held the 41
    /// minutes of minibwa's index, and its next build was told 3 h 6 min for 1 h 52 min (15 December 2026).
    public var withoutOnceSteps: SpeedRun {
        guard let steps, steps.contains(where: { SpeedBook.isOnceStep($0.title) }) else { return self }
        var run = self
        let once = steps.filter { SpeedBook.isOnceStep($0.title) }
        run.seconds = max(0, seconds - once.map(\.seconds).reduce(0, +))
        run.steps = steps.filter { !SpeedBook.isOnceStep($0.title) }
        return run
    }
}
