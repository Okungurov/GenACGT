import Foundation

// MARK: SAM/BAM header

/// One header line: its record type ("RG") and tag values ("ID" -> "L1").
public struct HeaderRecord: Sendable, Equatable {
    public var type: String
    public var tags: [String: String]
    public subscript(_ tag: String) -> String? { tags[tag] }
}

/// A program from an @PG line, classified.
public struct ProgramRecord: Sendable, Equatable {
    public enum Role: String, Sendable {
        case aligner, duplicateMarking, recalibration, sorting, conversion, other
    }
    public var id: String
    public var name: String
    public var version: String?
    public var commandLine: String?
    public var previous: String?
    public var role: Role
    /// "BWA-MEM 0.7.17", "samtools markdup", "DRAGEN".
    public var label: String
}

/// A read group from an @RG line.
public struct ReadGroup: Sendable, Equatable {
    public var id: String
    public var sample: String?
    public var library: String?
    public var platform: String?
    public var platformUnit: String?
    public var platformModel: String?
    public var center: String?
    public var date: String?
}

/// Everything a BAM header says about how the file was made.
public struct BAMForensics: Sendable, Equatable {
    public var formatVersion: String?
    public var sortOrder: String
    public var contigs: [Contig]
    public var identity: BuildIdentity
    public var readGroups: [ReadGroup]
    /// @PG lines from first to last program.
    public var programs: [ProgramRecord]
    /// Reference file named in @SQ UR or an aligner's command line.
    public var referencePath: String?
    public var hasMD5: Bool
    public var comments: [String]
    /// From the first reads, when they were read.
    public var reads: ReadSample?
    /// Read from a CRAM: its reads are decoded against the reference's own sequence, so only a FASTA with every one of its
    /// contigs reads it (`ReferenceGuardian.reference(matching:among:)`).
    public var isCRAM = false
    /// Each contig's sequence MD5 as the header gives it (@SQ M5; a CRAM's almost always does): what tells apart references
    /// whose contigs have the same names and lengths (T2T-CHM13 v2.0 and its Y-masked copies).
    public var contigMD5: [String: String] = [:]
    /// The lab's @RG, @PG, @CO lines as `@CO GenACGT-LabHeader:` lines (`LabProvenance.labHeaderLines`; a file GenACGT made:
    /// the lines it carries), read with the header so the app can keep them for the kit when it opens.
    public var labHeader: [String] = []
    /// Made by this app, under any name it has had (`LabProvenance.isAppBuild`): never the lab's file.
    public var isAppBuild = false
    /// The known reference the file was aligned to, by its @SQ lines (`KnownReferences.identify`: "GRCh37 (hs37d5)"), told
    /// once with the header (off the main thread: it hashes every contig line).
    public var knownReference: String?

    public var samples: [String] {
        var seen = Set<String>()
        return readGroups.compactMap(\.sample).filter { seen.insert($0).inserted }
    }
    public var aligner: ProgramRecord? { programs.last { $0.role == .aligner } }
    public var duplicatesMarked: Bool { programs.contains { $0.role == .duplicateMarking } }
    public var isCoordinateSorted: Bool { sortOrder == "coordinate" }

    /// Made by the person, not delivered by a lab: GenACGT's kit card is in the header, or the
    /// @PG command lines ran on a Mac (/Users/…, Homebrew, WGS Extract). Lab pipelines run on Linux servers.
    /// No @SQ lines: reads with no alignment (FASTQ packed as an unaligned CRAM or BAM).
    public var isUnaligned: Bool { contigs.isEmpty }

    public var isPersonalBuild: Bool {
        if isAppBuild || comments.contains(where: KitCard.isCardComment) { return true }
        let marks = ["/Users/", "/opt/homebrew/", "/Applications/", "/Volumes/", "WGSExtract"]
        return programs.contains { record in
            guard let line = record.commandLine, record.role == .aligner || record.name == "samtools" || record.name == "bwa" else { return false }
            return marks.contains { line.contains($0) }
        }
    }
}

public enum SAMHeaderParser {
    public static func records(_ text: String) -> [HeaderRecord] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard line.hasPrefix("@"), line.count >= 3 else { return nil }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            let type = String(fields[0].dropFirst())
            if type == "CO" {
                return HeaderRecord(type: type, tags: ["CO": fields.dropFirst().joined(separator: "\t")])
            }
            var tags: [String: String] = [:]
            for field in fields.dropFirst() where field.count >= 3 && field.dropFirst(2).first == ":" {
                tags[String(field.prefix(2))] = String(field.dropFirst(3))
            }
            return HeaderRecord(type: type, tags: tags)
        }
    }

    /// The contigs a header's @SQ lines name, with their lengths, in header order.
    public static func contigs(_ header: String) -> [Contig] {
        contigs(records(header).filter { $0.type == "SQ" })
    }

    static func contigs(_ sq: [HeaderRecord]) -> [Contig] {
        sq.compactMap { record -> Contig? in
            guard let name = record["SN"], let length = record["LN"].flatMap(Int.init) else { return nil }
            return Contig(name: name, length: length)
        }
    }

    public static func forensics(header: String, reads: ReadSample? = nil) -> BAMForensics {
        let records = records(header)
        let hd = records.first { $0.type == "HD" }
        let sq = records.filter { $0.type == "SQ" }
        let contigs = contigs(sq)
        let readGroups = records.filter { $0.type == "RG" }.map { record in
            ReadGroup(id: record["ID"] ?? "?", sample: record["SM"], library: record["LB"], platform: record["PL"],
                      platformUnit: record["PU"], platformModel: record["PM"], center: record["CN"], date: record["DT"])
        }
        let programs = orderPrograms(records.filter { $0.type == "PG" }.map(classify))
        let reference = sq.lazy.compactMap { $0["UR"] }.first.map { $0.replacingOccurrences(of: "file:", with: "") }
            ?? programs.lazy.compactMap { referenceInCommand($0.commandLine) }.first

        var forensics = BAMForensics(
            formatVersion: hd?["VN"],
            sortOrder: hd?["SO"] ?? "unknown",
            contigs: contigs,
            identity: BuildDetector.identify(contigs),
            readGroups: readGroups,
            programs: programs,
            referencePath: reference,
            hasMD5: sq.contains { $0["M5"] != nil },
            comments: records.filter { $0.type == "CO" }.compactMap { $0["CO"] },
            reads: reads
        )
        for record in sq { if let name = record["SN"], let m5 = record["M5"] { forensics.contigMD5[name] = m5.lowercased() } }
        return forensics
    }

    /// Follows PP links so the chain reads from first program to last.
    static func orderPrograms(_ programs: [ProgramRecord]) -> [ProgramRecord] {
        let byID = Dictionary(programs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let referenced = Set(programs.compactMap(\.previous))
        // The last program is one nothing points back to.
        guard let last = programs.first(where: { !referenced.contains($0.id) }), programs.count > 1 else { return programs }
        var chain: [ProgramRecord] = []
        var current: ProgramRecord? = last
        var seen = Set<String>()
        while let program = current, seen.insert(program.id).inserted {
            chain.insert(program, at: 0)
            current = program.previous.flatMap { byID[$0] }
        }
        // Programs outside the chain keep their file order, before it.
        let rest = programs.filter { !seen.contains($0.id) }
        return rest + chain
    }

    static func classify(_ record: HeaderRecord) -> ProgramRecord {
        let id = record["ID"] ?? "?"
        let name = record["PN"] ?? id
        let command = record["CL"]
        let text = "\(name) \(id) \(command ?? "")".lowercased()
        let version = record["VN"]

        let role: ProgramRecord.Role
        let label: String
        func versioned(_ title: String) -> String { version.map { "\(title) \($0)" } ?? title }

        if text.contains("minibwa") {
            role = .aligner; label = versioned("minibwa")
        } else if text.contains("bwa-mem2") || text.contains("bwa-mem2 mem") {
            role = .aligner; label = versioned("BWA-MEM2")
        } else if text.contains("bwa-mem4") {
            role = .aligner; label = versioned("BWA-MEM4")
        } else if name.lowercased() == "bwa" || text.contains("bwa mem") || text.hasPrefix("bwa") {
            role = .aligner; label = versioned(text.contains("aln") ? "BWA-ALN" : "BWA-MEM")
        } else if text.contains("minimap2") {
            role = .aligner; label = versioned("minimap2")
        } else if text.contains("dragen") {
            role = .aligner; label = versioned("Illumina DRAGEN")
        } else if text.contains("bowtie2") {
            role = .aligner; label = versioned("Bowtie2")
        } else if text.contains("isaac") {
            role = .aligner; label = versioned("Illumina Isaac")
        } else if text.contains("novoalign") {
            role = .aligner; label = versioned("Novoalign")
        } else if text.contains("sentieon") && text.contains("bwa") {
            role = .aligner; label = versioned("Sentieon BWA")
        } else if text.contains("markduplicates") || text.contains("markdup") || text.contains("biobambam") || text.contains("bammarkduplicates") {
            role = .duplicateMarking
            label = versioned(text.contains("samtools") ? "samtools markdup"
                : text.contains("sambamba") ? "sambamba markdup"
                : text.contains("biobambam") || text.contains("bammarkduplicates") ? "biobambam"
                : "Picard MarkDuplicates")
        } else if text.contains("applybqsr") || text.contains("printreads") || text.contains("baserecalibrator") {
            role = .recalibration; label = versioned("GATK base recalibration")
        } else if text.contains("sort") {
            role = .sorting; label = versioned(name)
        } else if text.contains("view") || text.contains("import") || text.contains("fastqtosam") || text.contains("revert") {
            role = .conversion; label = versioned(name)
        } else {
            role = .other; label = versioned(name)
        }
        return ProgramRecord(id: id, name: name, version: version, commandLine: command,
                             previous: record["PP"], role: role, label: label)
    }

    /// The FASTA an aligner ran against: the first argument ending in .fa/.fasta/.fna(.gz).
    static func referenceInCommand(_ command: String?) -> String? {
        guard let command else { return nil }
        return command.split(separator: " ").map(String.init).first { word in
            let lower = word.lowercased()
            return [".fa", ".fasta", ".fna", ".fa.gz", ".fasta.gz", ".fna.gz"].contains { lower.hasSuffix($0) }
        }
    }
}

// MARK: Reads and instruments

/// What the first reads of a file show.
public struct ReadSample: Sendable, Equatable {
    public var count: Int
    public var minLength: Int
    public var maxLength: Int
    public var instrument: Instrument?
    public var firstName: String?
    /// Every run number and flow cell in the sample.
    public var runs: [String] = []
    public var flowcells: [String] = []

    public var lengthText: String {
        minLength == maxLength ? "\(maxLength) bp" : "\(minLength)–\(maxLength) bp"
    }
}

/// A sequencer, guessed from read names.
public struct Instrument: Sendable, Equatable {
    public var vendor: String
    public var model: String?
    public var instrumentID: String?
    public var runNumber: String?
    public var flowcell: String?
    public var lane: String?

    public var title: String { [vendor, model].compactMap { $0 }.joined(separator: " ") }
}

public enum InstrumentDetector {
    /// MGI flow cell prefixes: E1/E2 (DNBSEQ-T7), V3 (DNBSEQ-G400), FP (DNBSEQ-G99), CL1 (BGISEQ-500).
    public static func mgiModel(flowcell: String) -> String? {
        if flowcell.hasPrefix("E1") || flowcell.hasPrefix("E2") { return "DNBSEQ-T7" }
        if flowcell.hasPrefix("V3") { return "DNBSEQ-G400" }
        if flowcell.hasPrefix("FP") { return "DNBSEQ-G99" }
        if flowcell.hasPrefix("CL1") { return "BGISEQ-500" }
        return nil
    }

    /// Illumina instrument ID prefixes and their models.
    static let illumina: [(prefix: String, model: String)] = [
        ("LH", "NovaSeq X"), ("VH", "NextSeq 2000"), ("VL", "NextSeq 1000"), ("FS", "iSeq 100"),
        ("MN", "MiniSeq"), ("NB", "NextSeq 500/550"), ("NS", "NextSeq 500/550"), ("SH", "MiSeq i100"),
        ("A", "NovaSeq 6000"), ("E", "HiSeq X"), ("K", "HiSeq 3000/4000"), ("J", "HiSeq 3000"),
        ("D", "HiSeq 2000/2500"), ("C", "HiSeq 1500/2500"), ("M", "MiSeq"), ("HWI", "HiSeq/GA II"),
        ("HWUSI", "Genome Analyzer"),
    ]

    /// Reads a read name (without "@" and comment).
    public static func detect(readName raw: String) -> Instrument? {
        let name = raw.split(separator: " ").first.map(String.init) ?? raw
        let trimmed = name.hasPrefix("@") ? String(name.dropFirst()) : name

        // MGI / DNBSEQ: V300012345L1C001R0010000001/1, E100001234L2C..., CL100012345L1C...
        if let match = trimmed.wholeMatch(of: /(?<fc>(?:V3|E1|E2|CL1|FP1|DP8|R1|[A-Z]{1,3})\d{6,10})L(?<lane>\d)C\d{3}R\d{3}\d+(?:\/[12])?/) {
            let flowcell = String(match.fc)
            let model = flowcell.hasPrefix("E") ? "DNBSEQ-T7" : flowcell.hasPrefix("V3") ? "DNBSEQ-G400" : flowcell.hasPrefix("FP") ? "DNBSEQ-G99" : nil
            return Instrument(vendor: "MGI", model: model, flowcell: flowcell, lane: String(match.lane))
        }

        let parts = trimmed.split(separator: ":").map(String.init)
        // GeneMind SURFSeq 5000 (Genopoisk's kits): instrument:9:flowcell:L00:R005C024:0121:4416, the flow cell 21 characters
        // (4P 260523 158 US 293239 S2: model, a date, batch, origin, serial, slot), the field a row and column, not a tile.
        // A pipeline that renamed the reads may put the flow cell first ("4P…D2:9:strelka:L00:…"). The 9 is the same on
        // every run, so it is no run number.
        if parts.count >= 7, parts[3].wholeMatch(of: /L\d{2}/) != nil, parts[4].wholeMatch(of: /R\d{3}C\d{3}/) != nil,
           let flowcell = [parts[2], parts[0]].first(where: { $0.wholeMatch(of: /[0-9A-Z]{2}\d{9}[0-9A-Z]{2}\d{6}[0-9A-Z]{2}/) != nil }) {
            let instrument = parts[0] == flowcell ? nil : parts[0]
            return Instrument(vendor: "GeneMind", model: "SURFSeq 5000", instrumentID: instrument, flowcell: flowcell,
                              lane: String(parts[3].dropFirst()))
        }
        // Illumina Casava 1.8+: instrument:run:flowcell:lane:tile:x:y
        if parts.count >= 7, Int(parts[1]) != nil, Int(parts[3]) != nil {
            let id = parts[0]
            let model = illumina.first { id.hasPrefix($0.prefix) && id.dropFirst($0.prefix.count).first?.isNumber == true }?.model
            return Instrument(vendor: "Illumina", model: model, instrumentID: id, runNumber: parts[1],
                              flowcell: parts[2], lane: parts[3])
        }
        // Older Illumina: HWUSI-EAS100R:6:73:941:1973#0/1
        if parts.count == 5, Int(parts[1]) != nil {
            let id = parts[0]
            let model = illumina.first { id.hasPrefix($0.prefix) }?.model
            return Instrument(vendor: "Illumina", model: model, instrumentID: id, lane: parts[1])
        }
        // Ultima Genomics (MyHeritage's genomes): run_part-number, "608473_1-0135324775". Kept in a file whose @RG lost
        // PL ULTIMA (WGS Extract writes its own read group), so the names alone tell the sequencer.
        if let match = trimmed.wholeMatch(of: /(?<run>\d{5,7})_(?<part>\d{1,2})-\d{8,12}/) {
            return Instrument(vendor: "Ultima", model: "UG 100", runNumber: String(match.run), lane: String(match.part))
        }
        // SRA re-headed reads: SRR1234567.1
        if trimmed.wholeMatch(of: /[SED]RR\d+(\.\d+)*/) != nil {
            return Instrument(vendor: "SRA archive", model: "original names removed")
        }
        return nil
    }

    /// Summarizes read names and sequence lengths.
    public static func sample(names: [String], lengths: [Int]) -> ReadSample? {
        guard !lengths.isEmpty else { return nil }
        let instruments = names.compactMap { detect(readName: $0) }
        return ReadSample(count: lengths.count, minLength: lengths.min() ?? 0, maxLength: lengths.max() ?? 0,
                          instrument: instruments.first, firstName: names.first,
                          runs: Array(Set(instruments.compactMap(\.runNumber))).sorted(),
                          flowcells: Array(Set(instruments.compactMap(\.flowcell))).sorted())
    }

    /// Reads `samtools view` output lines (QNAME is column 1, SEQ column 10).
    public static func sample(samLines: String) -> ReadSample? {
        var names: [String] = []
        var lengths: [Int] = []
        for line in samLines.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", maxSplits: 10, omittingEmptySubsequences: false)
            guard fields.count >= 10 else { continue }
            names.append(String(fields[0]))
            if fields[9] != "*" { lengths.append(fields[9].count) }
        }
        return sample(names: names, lengths: lengths)
    }
}

// MARK: FASTQ

/// What the first records of a FASTQ file show.
public struct FASTQForensics: Sendable, Equatable {
    public enum QualityEncoding: String, Sendable {
        case phred33 = "Phred+33 (Sanger, Illumina 1.8+)"
        case phred64 = "Phred+64 (Illumina 1.3–1.7)"
        case unknown = "Unknown"
    }

    public var reads: ReadSample
    public var quality: QualityEncoding
    /// Index (barcode) sequence from the comment: "1:N:0:ATCACG".
    public var indexSequence: String?
    /// Read number from the comment or "/1".
    public var mate: Int?
    public var lanes: [String]
    public var problems: [String]
    /// The sequencer's comment after the read name ("1:N:0:ATCACG"): a FASTQ straight from the sequencer has it.
    public var sequencerComment = false

    /// Illumina read names without the sequencer's comment: these reads were written back out of a BAM or CRAM
    /// (samtools fastq, WGS Extract), not delivered as the sequencer made them. MGI/BGI names never carry a comment.
    public var unpackedFromAlignment: Bool {
        guard !sequencerComment, let name = reads.firstName else { return false }
        return name.split(separator: ":").count >= 7
    }
}

/// Checks that the two files of a FASTQ pair are mates: not one file twice (a copy, or R1 renamed to R2).
public enum FASTQPairCheck {
    /// In the message of a pair whose mates are out of step: Fix Pair can put them in step again.
    public static let outOfStep = "out of step"

    /// "R2 is a copy of R1…"; empty when the pair looks right.
    public static func problems(r1: URL, r2: URL, r1Text: String, r2Text: String) -> [String] {
        let fileManager = FileManager.default
        let n1 = (try? fileManager.attributesOfItem(atPath: r1.path))?[.systemFileNumber] as? Int
        let n2 = (try? fileManager.attributesOfItem(atPath: r2.path))?[.systemFileNumber] as? Int
        if r1.standardizedFileURL.resolvingSymlinksInPath() == r2.standardizedFileURL.resolvingSymlinksInPath() || (n1 != nil && n1 == n2) {
            return ["\(r1.lastPathComponent) and \(r2.lastPathComponent) are the same file. Put the real R2 next to R1."]
        }
        let a = records(r1Text), b = records(r2Text)
        guard !a.isEmpty, !b.isEmpty else { return [] }
        let count = min(a.count, b.count, 50)
        if a.prefix(count).map(\.sequence) == b.prefix(count).map(\.sequence) {
            return ["\(r2.lastPathComponent) holds the same reads as \(r1.lastPathComponent): it is a copy of R1, not its mate (a file renamed by mistake?). Aligning it would give wrong results."]
        }
        var problems: [String] = []
        let m1 = FASTQParser.forensics(r1Text)?.mate, m2 = FASTQParser.forensics(r2Text)?.mate
        if let m1, let m2, m1 == m2 {
            problems.append("Both files say they hold read \(m1) (\(r1.lastPathComponent), \(r2.lastPathComponent)): one of them is misnamed.")
        } else if m1 == 2, m2 == 1 {
            problems.append("\(r1.lastPathComponent) holds read 2 and \(r2.lastPathComponent) read 1: R1 and R2 are swapped.")
        }
        // Mates sit at the same place in both files. Out of step, an aligner pairs the wrong reads (bwa stops: "paired reads have different names").
        let inStep = zip(a.prefix(count), b.prefix(count)).filter { $0.name == $1.name }.count
        if inStep < count {
            let shared = Set(a.prefix(count).map(\.name)).intersection(b.prefix(count).map(\.name)).count
            problems.append(inStep == 0 && shared == 0
                ? "\(r1.lastPathComponent) and \(r2.lastPathComponent) don’t start with the same reads (\(a[0].name) and \(b[0].name)): they may be from different kits or runs."
                : "\(r1.lastPathComponent) and \(r2.lastPathComponent) are \(outOfStep): only \(inStep) of the first \(count) reads sit at the same place in both files, so mates can’t be paired. Run › Fix FASTQ Pair writes a new pair in step (the lab’s files stay as they are).")
        }
        return problems
    }

    /// Name (without /1, /2 and the comment) and sequence of each record.
    static func records(_ text: String) -> [(name: String, sequence: Substring)] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var result: [(String, Substring)] = []
        var i = 0
        while i + 3 < lines.count, lines[i].hasPrefix("@"), lines[i + 2].hasPrefix("+") {
            var name = String(lines[i].dropFirst().split(separator: " ", maxSplits: 1).first ?? "")
            if name.hasSuffix("/1") || name.hasSuffix("/2") { name.removeLast(2) }
            result.append((name, lines[i + 1]))
            i += 4
        }
        // The last record may be cut off by the byte limit.
        if result.count > 1 { result.removeLast() }
        return result
    }
}

public enum FASTQParser {
    public static func forensics(_ text: String) -> FASTQForensics? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .init(charactersIn: "\r")) }
        var names: [String] = []
        var lengths: [Int] = []
        var minQuality = UInt8.max
        var maxQuality = UInt8.min
        var index: String?
        var mate: Int?
        var problems: [String] = []
        var lanes: [String] = []

        var sequencerComment = false
        var i = 0
        while i + 3 < lines.count {
            let header = lines[i], sequence = lines[i + 1], plus = lines[i + 2], quality = lines[i + 3]
            guard header.hasPrefix("@"), plus.hasPrefix("+") else {
                if names.isEmpty { problems.append("Not a FASTQ file: records do not start with @ and +.") }
                break
            }
            if sequence.count != quality.count, problems.isEmpty {
                problems.append("A record has \(sequence.count) bases but \(quality.count) quality values.")
            }
            let name = String(header.dropFirst())
            names.append(name)
            lengths.append(sequence.count)
            for byte in quality.utf8 {
                minQuality = min(minQuality, byte)
                maxQuality = max(maxQuality, byte)
            }
            let fields = name.split(separator: " ", maxSplits: 1)
            if fields.count == 2 {
                let comment = fields[1].split(separator: ":")
                if comment.count >= 4 {
                    sequencerComment = true
                    mate = mate ?? Int(comment[0])
                    let barcode = String(comment[3])
                    if index == nil, !barcode.isEmpty, barcode.allSatisfy({ "ACGTN+".contains($0) }) { index = barcode }
                }
            } else if name.hasSuffix("/1") || name.hasSuffix("/2") {
                mate = mate ?? Int(String(name.last!))
            }
            if let lane = InstrumentDetector.detect(readName: name)?.lane, !lanes.contains(lane) { lanes.append(lane) }
            i += 4
        }
        guard let reads = InstrumentDetector.sample(names: names, lengths: lengths) else { return nil }
        // Phred+64 data spans '@'…'h'; binned NovaSeq data can be all 'F' (Q37 in Phred+33),
        // which in Phred+64 would mean Q6 everywhere: read that as Phred+33.
        let quality: FASTQForensics.QualityEncoding =
            minQuality == UInt8.max ? .unknown : (minQuality >= 64 && maxQuality > 75 ? .phred64 : .phred33)
        return FASTQForensics(reads: reads, quality: quality, indexSequence: index, mate: mate,
                              lanes: lanes.sorted(), problems: problems, sequencerComment: sequencerComment)
    }
}
