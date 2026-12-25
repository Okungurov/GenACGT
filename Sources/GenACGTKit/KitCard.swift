import Foundation

/// Everything known about a kit: who sequenced it, when, on what, and how deep.
/// Collected from lane files, FASTQ read names, BAM/CRAM headers, and folder names;
/// written into every BAM GenACGT makes (@CO GenACGT-KitCard:{json}) and read back from
/// any BAM that carries it, so the facts travel with the data.
public struct KitCard: Sendable, Equatable, Codable {
    public struct Fact: Sendable, Equatable, Codable, Identifiable {
        public var key: Key
        public var value: String
        /// Where it came from, for people: "@RG CN", "read names", "YFull tree v14.06.0 on x.bam", "typed".
        public var source: String
        /// What kind of source it is, for the code: decisions read this, never the words of `source`.
        public var origin: Origin
        /// The file a haplogroup (or its build) was read from, and the YFull tree's version it was placed on.
        public var file: String?
        public var tree: String?
        public var id: String { key.rawValue }

        public init(key: Key, value: String, source: String, origin: Origin? = nil, file: String? = nil, tree: String? = nil) {
            self.key = key
            self.value = value
            self.source = source
            self.origin = origin ?? Origin(source: source)
            let parsed = file != nil && tree != nil ? (file: file, tree: tree) : Self.parse(source)
            self.file = file ?? parsed.file
            self.tree = tree ?? parsed.tree
        }

        private enum CodingKeys: String, CodingKey { case key, value, source, origin, file, tree }

        /// A card stored before origins were kept (or a BAM header's) takes its origin, file, and tree from its source.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decode(Key.self, forKey: .key)
            value = try c.decode(String.self, forKey: .value)
            source = try c.decode(String.self, forKey: .source)
            let stored = try? c.decodeIfPresent(Origin.self, forKey: .origin)
            // A conclusion of GenACGT's stored as the lab's before `.inferred` existed is read as GenACGT's.
            let fromSource = Origin(source: source)
            origin = stored == .file && fromSource == .inferred ? .inferred : stored ?? fromSource
            let storedFile = try? c.decodeIfPresent(String.self, forKey: .file)
            let storedTree = try? c.decodeIfPresent(String.self, forKey: .tree)
            let parsed = storedFile != nil && storedTree != nil ? (file: storedFile, tree: storedTree) : Self.parse(source)
            file = storedFile ?? parsed.file
            tree = storedTree ?? parsed.tree
        }

        /// The file and tree in the words GenACGT wrote them in: "YFull tree v14.06.0 on x.bam", "YFull MTree v1.02…, 46
        /// mutations on the path; haplogrep (PhyloTree) H1 on x.bam: quality …", "the build of x.bam", "… split from x.bam".
        /// Most sources ("typed", "@RG CN") name neither: a plain look for the words comes first, since every fact made or
        /// decoded asks and a Swift regex is slow (a sixth of the main thread's work at launch, 16 December 2026).
        static func parse(_ source: String) -> (file: String?, tree: String?) {
            var tree: String?
            if source.hasPrefix("YFull "), let m = source.firstMatch(of: /^YFull (?:M)?[Tt]ree v([^ ,]+)/) { tree = String(m.1) }
            var file: String?
            if source.contains(" on ") || source.contains(" split from ") || source.contains("the build of "),
               let m = source.firstMatch(of: /(?: on | split from |the build of )([^ :;()]+\.(?:bam|cram|txt|csv|vcf|vcf\.gz|zip))/) {
                file = String(m.1)
            }
            return (file, tree)
        }
    }

    /// The kinds of source a fact has.
    public enum Origin: String, Sendable, Codable {
        /// Typed in the header or a Previous Kits row, or the session's own fields.
        case typed, session
        /// A lab file's header (@RG, @SQ, @PG), its name, its reads, its size.
        case file
        /// Statistics measured on a file: coverage, sex, Y depth, Source Health.
        case statistics
        /// A haplogroup call on a whole file (and the build and file it was read from).
        case haplogroup
        /// A mixed sample taken apart: man 1's Y, the mtDNA given to him by share.
        case split
        /// A chip's raw data.
        case chip
        /// Worked out by GenACGT from what the lab wrote, not written by the lab itself: a lab from a kit ID's pattern
        /// or from Ultima's read names.
        case inferred
        /// Anything else (a reference's publisher).
        case other

        /// For facts written before origins were kept: the words their sources were written in.
        public init(source: String) {
            switch source {
            case "typed": self = .typed
            case "session": self = .session
            case _ where source.contains("mixed sample"): self = .split
            case _ where source.contains("(chip") || source == "the chip's build" || source.hasSuffix("'s Y SNPs"):
                self = .chip
            case _ where ["YFull tree v", "YFull MTree v", "haplogrep", "yleaf", "the build of", "YFull"].contains(where: source.hasPrefix):
                self = .haplogroup
            case _ where ["Full Statistics", "statistics", "measured", "chrY read at", "Source Quality of", "Source Health of", "a Y-only file", "reads × length"]
                .contains(where: source.hasPrefix):
                self = .statistics
            case _ where source.hasPrefix("chip") || source.contains("raw data") || source == "the chip's build": self = .chip
            // GenACGT's own conclusions from the lab's file, not the lab's words: a guessed lab, a test told by its reads,
            // a sequencer told by its read names, a day taken from the file's date.
            case _ where ["a guess", "kit ID pattern", "@RG SM pattern", "a BAM of Y", "a Y-only BAM", "read names (Ultima", "file date"]
                .contains(where: source.hasPrefix): self = .inferred
            case _ where ["@", "file", "read names", "reads", "input files", "kit ID pattern", "folder or file name", "flow cell",
                          "Biocampus", "the lab", "a BAM of Y", "idxstats"].contains(where: source.hasPrefix):
                self = .file
            default: self = .other
            }
        }
    }

    public enum Key: String, Sendable, Codable, CaseIterable {
        case person, lab, kitID, sample, testDate, instrument, instrumentID, runNumber, flowcells, runs, lanes, platform,
             library, readLength, readPairs, q30, coverage, sex, yCoverage, yHaplogroup, yChip, mtHaplogroup, mtChip, haploBuild, indexSequence, sourceFormat, sourceBuild, labAligner, realignedBy, reference, size, testType, health, haploFrom, cutOut, labReport, material, extraction, libraryKit, captureKit, mtBuild

        public var title: String {
            switch self {
            case .person: "Person"
            case .lab: "Lab"
            case .kitID: "Kit ID"
            case .sample: "Sample"
            case .testDate: "Sequenced"
            case .instrument: "Sequencer"
            case .instrumentID: "Instrument ID"
            case .runNumber: "Run"
            case .flowcells: "Flow cells"
            case .runs: "Sequencing runs"
            case .q30: "Q30"
            case .lanes: "Lanes"
            case .platform: "Platform"
            case .library: "Library"
            case .readLength: "Read length"
            case .readPairs: "Read pairs"
            case .coverage: "Coverage"
            case .sex: "Sex"
            case .yCoverage: "Y coverage"
            case .yHaplogroup: "Y haplogroup"
            case .yChip: "Y haplogroup on a chip"
            case .mtHaplogroup: "mtDNA haplogroup"
            case .mtChip: "mtDNA haplogroup on a chip"
            case .haploBuild: "Haplogroups read on"
            case .indexSequence: "Index"
            case .sourceFormat: "Lab sent"
            case .sourceBuild: "Lab's build"
            case .labAligner: "Lab's aligner"
            case .realignedBy: "Realigned before"
            case .reference: "Reference"
            case .size: "Size"
            case .testType: "Test"
            case .health: "Quality"
            case .haploFrom: "Haplogroups read from"
            case .cutOut: "Cut out"
            case .labReport: "Lab’s report"
            case .material: "Material"
            case .extraction: "Extraction"
            case .libraryKit: "Library prep"
            case .captureKit: "Capture kit"
            case .mtBuild: "mtDNA read on"
            }
        }
    }

    public var facts: [Fact] = []

    public init(facts: [Fact] = []) { self.facts = facts }

    public subscript(_ key: Key) -> String? { facts.first { $0.key == key }?.value }

    /// A haplogroup as the kit shows it: what a chip test reports, then the deepest branch, "E-V13>E-Y328283";
    /// the deepest alone when the chip reaches it too, or when no chip's name is kept. The Y only: mtDNA shows its deepest branch alone
    /// (22 December 2026, the person's choice: one name on every kit).
    public func haplogroupShown(_ key: Key) -> String? {
        guard let deepest = self[key] else { return nil }
        return key == .mtHaplogroup ? deepest : Self.chipAndDeepest(chip: self[.yChip], deepest: deepest)
    }

    /// "chip>deepest", or the deepest alone when the chip's branch is the same: unsure ("H26a1?") or its paragroup ("H26a1*") too.
    public static func chipAndDeepest(chip: String?, deepest: String) -> String {
        let level = deepest.trimmingCharacters(in: CharacterSet(charactersIn: "?*"))
        guard let chip, !chip.isEmpty, chip != deepest, chip != level else { return deepest }
        return "\(chip)>\(deepest)"
    }
    /// A genome read under this mean depth is a low-pass genome (MyHeritage's WGS: about 2x).
    public static let lowPassCoverage = 5.0
    /// Derived markers on the Y's path (a confident call) that make a Y and MT cut a man's when its Y is read under 1x.
    public static let cutMaleDerivedMarkers = 100
    public static let lowPassTest = "Whole genome · low pass"
    /// Reads enriched by hybridisation capture (an ancient-DNA lab's 1240K panel, plus the Y and the mitochondrion): they sit on
    /// chosen sites, so a mean depth over the whole genome says nothing and a capture is never "low pass".
    public static let captureTest = "Capture"
    public var isCapture: Bool { self[.testType]?.hasPrefix(Self.captureTest) == true }

    /// A library enriched for the Y (Genopoisk's Strelka, 9 December 2026): chrY read deep, the rest of the genome thinly by
    /// off-target reads, so it is a Y test like Big Y-700, never a low-pass genome; its genome depth says nothing.
    public static let yCaptureTest = "Y capture"
    public var isYCapture: Bool { self[.testType]?.hasPrefix(Self.yCaptureTest) == true }
    /// chrY read at this many times the genome's mean depth or more is a Y capture: a man's genome reads Y at about 0.4 of it
    /// (one copy, its repeats unmapped); Strelka reads it at about 18 times (50x against 2.8x).
    public static let yCaptureRatio = 4.0
    /// "Y capture · Strelka" for a lab whose Y capture the catalog names, else "Y capture".
    public static func yCaptureTest(lab: String?) -> String {
        LabCatalog.shared.yCaptureName(lab: lab).map { "\(yCaptureTest) · \($0)" } ?? yCaptureTest
    }
    /// A test of the Y: Big Y, or a Y capture. No genome coverage or health report from it.
    public var isYTest: Bool { self[.testType]?.hasPrefix("Big Y") == true || isYCapture }

    /// What a lab's own report says (`LabReport`), as the lab's words: the Test (a capture), the exact read pairs, and the report's line.
    public mutating func take(report: LabReport) {
        if let test = report.testType { add(.testType, test, source: "the lab’s report (\(report.file))") }
        if let pairs = report.pairsBeforeTrimming { replace(.readPairs, pairs.formatted(), source: "the lab’s report (\(report.file)), before trimming") }
        add(.labReport, report.summary, source: report.file)
        let source = "the lab’s report (\(report.file))"
        add(.material, report.material, source: source)
        add(.extraction, report.extraction, source: source)
        add(.libraryKit, report.libraryKit, source: source)
        add(.captureKit, report.captureKit, source: source)
    }

    /// The Coverage fact as a number ("about 27.5x" is 27.5), for file names.
    public var coverage: Double? {
        self[.coverage].flatMap { Double($0.replacingOccurrences(of: "about ", with: "").replacingOccurrences(of: "x", with: "")) }
    }

    /// Sets a fact, replacing what is known: a measurement over an estimate.
    public mutating func replace(_ key: Key, _ value: String, source: String, origin: Origin? = nil, file: String? = nil, tree: String? = nil) {
        facts.removeAll { $0.key == key }
        facts.append(Fact(key: key, value: value, source: source, origin: origin, file: file, tree: tree))
    }

    /// A known fact.
    public func fact(_ key: Key) -> Fact? { facts.first { $0.key == key } }

    /// The origin of a known fact.
    public func origin(_ key: Key) -> Origin? { facts.first { $0.key == key }?.origin }

    /// A woman's kit: no Y is searched, kept, or shown for it.
    public var isFemale: Bool { self[.sex] == ChromosomalSex.female.title }

    /// The lab's genome file holds no read on Y (and on MT): cut out, so no haplogroup is read from it (`AlignmentStats.cutOut`).
    /// A chip test whose Y haplogroup is not in the card: the file holds no Y SNPs to read it from.
    public var isChipWithoutY: Bool { self[.testType]?.hasPrefix("Microarray") == true && !isFemale && self[.yHaplogroup] == nil }
    public var yIsCutOut: Bool { self[.cutOut]?.split(separator: " ").contains("Y") == true }
    public var mtIsCutOut: Bool { self[.cutOut]?.split(separator: " ").contains("MT") == true }
    /// The Cut out fact's value: "Y and MT", "Y", "MT".
    public static func cutOutText(_ parts: [String]) -> String { parts.joined(separator: " and ") }

    /// The Y is man 1's of a mixed sample taken apart: the whole file's Y (both men at once) never replaces it.
    public var yIsFromSplit: Bool { origin(.yHaplogroup) == .split }
    /// A mixed sample's mtDNA: the biggest profile, given to man 1 (`takeHaplogroups`).
    public var mtIsFromSplit: Bool { origin(.mtHaplogroup) == .split }

    /// "Lab": what GenACGT writes as @RG CN and into file names when the lab is not known. It is no lab.
    public static let placeholderLab = "Lab"

    /// The lab, when one is known.
    public var knownLab: String? { self[.lab].flatMap { $0 == Self.placeholderLab ? nil : $0 } }

    /// Adds a fact unless one with the same key is known already (earlier sources win).
    public mutating func add(_ key: Key, _ value: String?, source: String, origin: Origin? = nil) {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty, self[key] == nil else { return }
        facts.append(Fact(key: key, value: value, source: source, origin: origin))
    }

    /// A chip's name goes only with the call it was read with: this card's call from another file, or another branch, leaves
    /// it behind (H2a1c of an earlier CRAM stood before the new file's H2a1ah, a sibling branch).
    public mutating func merge(_ other: KitCard) {
        let own = self
        for fact in other.facts where own[fact.key] == nil {
            if let deepest = [Key.mtChip: Key.mtHaplogroup, .yChip: .yHaplogroup][fact.key], let call = own.fact(deepest),
               call.origin == .haplogroup, call.value != other[deepest] || (fact.file != nil && fact.file != call.file) { continue }
            if self[fact.key] == nil { facts.append(fact) }
        }
    }

    /// A kit's haplogroups from one file's calls, the same on the open page and in a background recheck: a mixed sample
    /// taken apart is man 1's (his Y, the mtDNA given to him by share); otherwise YFull's branch,
    /// the chip's level, and the mtDNA on YFull's MTree (haplogrep's without it). `name` is what people read
    /// ("x.bam (kept; the file is gone)"), `file` the file itself.
    public mutating func takeHaplogroups(_ found: HaplogroupResults, file: String, name: String? = nil, build: String?,
                                         split: PersonSplit.Result?, splitFile: String? = nil) {
        let shown = name ?? file
        if let man = split?.men.first {
            let from = splitFile ?? file
            replace(.yHaplogroup, man.branch, source: "\(man.label) of a mixed sample, split from \(from)", origin: .split, file: from,
                    tree: man.yfull?.treeVersion)
            facts.removeAll { $0.key == .yChip }
        } else if let yfull = found.yfull {
            replace(.yHaplogroup, yfull.branch + (yfull.isConfident ? "" : "?"), source: "YFull tree v\(yfull.treeVersion) on \(shown)",
                    origin: .haplogroup, file: file, tree: yfull.treeVersion)
        }
        // What a chip test (23andMe v5) would report: shown before the deepest branch, "E-V13>E-Y328283".
        if split == nil, let chip = found.yChip {
            replace(.yChip, chip.branch, source: "YFull tree on \(found.chip ?? "a chip")’s Y SNPs only", origin: .haplogroup, file: file)
        }
        if let build { replace(.haploBuild, build, source: "the build of \(shown)", origin: .haplogroup, file: file) }
        if let man = split?.men.first, let mt = man.mt {
            replace(.mtHaplogroup, mt + "?", source: "the biggest mtDNA profile of the mixed sample, given to \(man.label) by share",
                    origin: .split, file: splitFile ?? file)
            facts.removeAll { $0.key == .mtChip }
        } else {
            takeMT(found, file: file, name: name, build: build)
        }
    }

    /// The mtDNA call of `file`, which may be another file than the Y's (9 December 2026: mtDNA from GRCh38 first, the Y from
    /// T2T): its build is kept as mtBuild only when it differs from the Y's (`haploBuild`).
    public mutating func takeMT(_ found: HaplogroupResults, file: String, name: String? = nil, build: String?) {
        let shown = name ?? file
        if let build, build != self[.haploBuild] {
            replace(.mtBuild, build, source: "the build of \(shown)", origin: .haplogroup, file: file)
        } else {
            facts.removeAll { $0.key == .mtBuild }
        }
        if let mt = found.mt {
            // YFull's MTree name when it is placed (deeper than PhyloTree's), haplogrep's otherwise.
            let haplogrep = mt.isClassified ? String(format: "haplogrep (PhyloTree) %@ on %@: quality %.2f, %d variants", mt.haplogroup, shown, mt.quality, mt.variants)
                                            : "\(mt.variants) variants on \(shown)"
            // Without haplogrep and off the MTree there is no name to show.
            guard mt.isClassified || found.mtYFull != nil else { return }
            replace(.mtHaplogroup, (found.mtYFull?.branch ?? mt.haplogroup) + (mt.isSure ? "" : "?"),
                    source: found.mtYFull.map { "YFull MTree v\($0.treeVersion), \($0.derived) mutations on the path; " + haplogrep } ?? haplogrep,
                    origin: .haplogroup, file: file, tree: found.mtYFull?.treeVersion)
            takeMTChip(found, file: file)
        }
    }

    /// What a chip test (23andMe v5) would report for the mitochondrion, on PhyloTree 17, from the call kept
    /// with `file` (`HaplogroupResults.mtChipOnPath`); a fact of the card, not part of the name shown.
    public mutating func takeMTChip(_ found: HaplogroupResults, file: String) {
        if let chip = found.mtChipOnPath, let quality = found.mtChip?.quality {
            replace(.mtChip, chip, source: String(format: "PhyloTree 17 on %@’s MT positions only, quality %.2f", found.chip ?? "a chip", quality),
                    origin: .haplogroup, file: file)
        } else {
            facts.removeAll { $0.key == .mtChip }
        }
    }

    public var sorted: [Fact] {
        facts.sorted { (Key.allCases.firstIndex(of: $0.key) ?? 0) < (Key.allCases.firstIndex(of: $1.key) ?? 0) }
    }

    // MARK: In BAM headers

    public static let headerPrefix = "GenACGT-KitCard:"

    /// A header comment (without its @CO) that holds a kit card, under either name.
    public static func isCardComment(_ comment: String) -> Bool { comment.hasPrefix(headerPrefix) }

    /// What WGS Extract writes in a read group of its own realign: no sample's or library's name.
    public static let wgsExtractPlaceholders: Set<String> = ["WGSE", "lb"]

    /// This card with the lab's own kit ID in @RG SM in place of a kit ID a file carries with source "session": that is the
    /// identity GenACGT wrote, the folder's name when nothing better was known (1 December 2026: "personu" stood above Dante's
    /// GFX0000001, and the session was renamed back and forth between the two at every refresh). A typed kit ID is not touched.
    public func preferringLabKitID() -> KitCard {
        guard fact(.kitID)?.source == "session", let sample = self[.sample], Self.lab(forKitID: sample) != nil, sample != self[.kitID] else { return self }
        var card = self
        card.facts.removeAll { $0.key == .kitID }
        card.add(.kitID, sample, source: "@RG SM (a known lab's kit ID)")
        return card
    }

    /// A read-group value that names nothing: WGS Extract's own (`wgsExtractPlaceholders`), or the tag's name and a number,
    /// which DRAGEN writes when the lab gave none (Dante's GRCh37 BAM: LB:LB0, PL:PL0, PU:PU0, 1 December 2026; they read
    /// "library = LB0 · from the lab's file" in every file built from it).
    public static func isPlaceholder(_ value: String, tag: String) -> Bool {
        if wgsExtractPlaceholders.contains(value) { return true }
        guard value.count > tag.count, value.uppercased().hasPrefix(tag.uppercased()) else { return false }
        return value.dropFirst(tag.count).allSatisfy(\.isNumber)
    }

    /// A header line that holds a kit card, under either name: the one a new card replaces.
    public static func isCardLine<S: StringProtocol>(_ line: S) -> Bool {
        line.hasPrefix("@CO\t" + headerPrefix)
    }

    /// "@CO\tGenACGT-KitCard:{…}" (single line, no tabs).
    public var headerLine: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let card = forFiles
        guard !card.facts.isEmpty, let data = try? encoder.encode(card) else { return nil }
        return "@CO\t" + Self.headerPrefix + String(decoding: data, as: UTF8.self)
    }

    /// A FASTQ GenACGT made keeps its card in the database (file_results kind kitcard), never as a kitcard.json beside it;
    /// what is kept is `forFiles` (no person).
    public static let keptKind = "kitcard"

    public func keep(with fastq: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(forFiles) { FileResults.write(Self.keptKind, data, for: fastq) }
    }

    public static func kept(with fastq: URL) -> KitCard? {
        FileResults.read(keptKind, for: fastq).flatMap { try? JSONDecoder().decode(KitCard.self, from: $0) }
    }

    /// What goes into files (BAM/CRAM headers, a FASTQ's kept card), which travel: everything but the person, who stays on this Mac.
    public var forFiles: KitCard { KitCard(facts: facts.filter { $0.key != .person }) }

    /// Who the kit belongs to, from a folder or file name around the kit ID: "PersonA-GFX0000001" -> "PersonA",
    /// "OK_NG00000001-T2T.cram" -> "OK". Words like fastq, reads, wgs, or a build are not a person.
    public static func person(around kitID: String, in names: [String]) -> String? {
        let noise: Set<String> = ["fastq", "fastqs", "fq", "reads", "raw", "data", "wgs", "wes", "bam", "cram", "t2t", "hg19", "hg38",
                                  "grch37", "grch38", "chm13", "kit", "kits", "genome", "dna", "r1", "r2", "lab", "results",
                                  "gz", "bz2", "ora", "bai", "crai", "csi", "json", "txt", "csv", "vcf", "zip", "lanes", "lane", "sample",
                                  // A pipeline's steps in a file name ("ULMEDCB00001.md.cram": duplicates marked), no person.
                                  "md", "dedup", "markdup", "rmdup", "sorted", "sort", "recal", "bqsr", "final", "realigned", "aligned",
                                  "filtered", "merged", "b37", "hs37d5", "primary", "analysis", "partial",
                                  // A lab's name in its file names ("…-WGS-Sequencing_com-11-07-26.1.fq.gz").
                                  "sequencing", "com", "sequencingcom",
                                  // An aligner in a file name (YSEQ's "00000_bwa-mem_hg38_sorted.bam").
                                  "bwa", "mem", "mem4", "minibwa",
                                  // A library barcode in MGI's file names ("…_L01_UDB-401_1.fq.gz": Universal Dual Barcode 401).
                                  "udb", "udi", "dnb"]
        for name in names {
            guard let range = name.range(of: kitID, options: .caseInsensitive) else { continue }
            let rest = (name[..<range.lowerBound] + " " + name[range.upperBound...])
                .split(whereSeparator: { "-_. ".contains($0) })
                .map(String.init)
                .filter { !noise.contains($0.lowercased()) && $0.contains(where: \.isLetter) && !$0.contains(where: \.isNumber) }
            if let first = rest.first, first.count >= 2 { return rest.joined(separator: " ") }
        }
        return nil
    }

    /// The lab from the shape of a kit ID: Nebula "NG" + 8, Dante "DN" + 6 digits, GFX0000003, GFXC000001, or TSAD0001.
    /// A kit ID read from a sample name that is no kit ID: a placeholder like WGS Extract's "WGSE" (no digits, no lab).
    public static func isPlaceholderKitID(_ fact: Fact) -> Bool {
        fact.key == .kitID && fact.source == "@RG SM" && !(fact.value.contains(where: \.isNumber) || lab(forKitID: fact.value) != nil)
    }

    /// This card without the facts that only fill a gap or that earlier rules got wrong (a kit ID that is a sample number
    /// and a flow cell, a library barcode taken for a person): what a stored card is read as, so a card kept by an
    /// older version never puts them back.
    public var withoutPlaceholders: KitCard { KitCard(facts: facts.filter { !Self.isPlaceholder($0) }) }

    /// A card a file carries (in its header, or kept with a FASTQ GenACGT made) read for the facts it can be trusted for: no
    /// placeholders, and no date that was only the day the file was written, which the lab's own dates in the kit's
    /// files must be able to replace.
    public var carried: KitCard {
        KitCard(facts: withoutPlaceholders.facts.filter { !($0.key == .testDate && $0.source.hasPrefix("file date")) })
    }

    /// A fact that only fills a gap: the kit ID above, or "Lab", which GenACGT writes as @RG CN into its own builds
    /// when the lab is not known, and which is no lab.
    public static func isPlaceholder(_ fact: Fact) -> Bool {
        isPlaceholderKitID(fact) || (fact.key == .lab && fact.value == placeholderLab)
            || (fact.key == .kitID && fact.source == "file name" && isChipFileWord(fact.value))
            // A sample name the lab's pipeline wrote twice, and a pipeline step taken for a person ("md").
            || (fact.key == .kitID && fact.source == "@RG SM" && repeatedOnce(fact.value) != nil)
            || (fact.key == .kitID && fact.source == "@RG SM" && fact.value.contains("_MH-"))
            // The padded sample and the flow cell joined, as the file name was cut before Biocampus's names were known.
            || (fact.key == .kitID && fact.source == "file name" && fact.value.wholeMatch(of: /\d{12}-[A-Z0-9]+/) != nil)
            || (fact.key == .person && fact.source.hasPrefix("folder or file name") && person(around: "\u{1}", in: ["\u{1}." + fact.value]) == nil)
            // A person read from a build's half-written file (x_GRCh38_partial.bam in Source, 15 December 2026).
            || (fact.key == .person && fact.source.hasPrefix("folder or file name") && fact.value.split(separator: " ").contains("partial"))
            // A read group's empty value (DRAGEN's PL0, LB0, PU0) kept on a card made before it was told apart.
            || (fact.key == .platform && isPlaceholder(fact.value, tag: "PL"))
            || (fact.key == .library && isPlaceholder(fact.value, tag: "LB"))
            || (fact.key == .flowcells && fact.value.split(separator: ",").allSatisfy { isPlaceholder($0.trimmingCharacters(in: .whitespaces), tag: "PU") })
            || ([.sample, .kitID].contains(fact.key) && fact.source.hasPrefix("@RG SM") && isPlaceholder(fact.value, tag: "SM"))
    }

    /// A fact read from a lab file's header or statistics (it follows the files; haplogroups are kept apart).
    public static func isFromFiles(_ fact: Fact) -> Bool {
        guard ![.yHaplogroup, .yChip, .mtHaplogroup, .mtChip, .haploBuild, .mtBuild, .haploFrom, .person].contains(fact.key) else { return false }
        return fact.origin == .file || fact.origin == .statistics || fact.origin == .inferred
    }

    /// The first word of a chip export's name that is no kit ID: "MyHeritage_raw_dna_data.csv", "AncestryDNA.txt",
    /// "genome_Name_v5_Full….txt" (23andMe).
    public static func isChipFileWord(_ word: String) -> Bool {
        ["myheritage", "ancestrydna", "ancestry", "23andme", "genome", "raw", "dna", "data", "ftdna", "familytreedna", "livingdna"]
            .contains(word.lowercased())
    }

    /// "ULMEDCB00001_ULMEDCB00001" → "ULMEDCB00001": a name made of one part repeated (by "_", "-", or "."); nil otherwise.
    public static func repeatedOnce(_ sample: String) -> String? {
        for separator in ["_", "-", "."] {
            let parts = sample.components(separatedBy: separator)
            if parts.count >= 2, let first = parts.first, first.count >= 3, parts.allSatisfy({ $0 == first }) { return first }
        }
        return nil
    }

    /// MyHeritage's WGS (Ultima Genomics, low pass): the sample name is the kit, then its pilot and run tags
    /// ("GRC999000001_MH-LCG-PILOT-fastqRND_TwiP1-1_TRi250818a-C05_UGp1-C05", LB "GRC999000001"): the part before the
    /// first "_" when it is the library's name too, or when MyHeritage's tag ("_MH-") follows it.
    public static func sampleKit(sample: String, library: String?) -> String? {
        guard let first = sample.split(separator: "_").first.map(String.init), first.count >= 5, first != sample,
              first.contains(where: \.isNumber) else { return nil }
        if first == library || sample.contains("_MH-") { return first }
        return nil
    }

    /// The lab a sample name's tag names: "_MH-" is MyHeritage's.
    public static func lab(forSample sample: String) -> String? {
        sample.contains("_MH-") ? "MyHeritage" : nil
    }

    /// Biocampus's kit number inside its sample name: "000001234560" -> "123456", "000001111110" -> "111111".
    public static func biocampusKit(sample: String) -> String? {
        guard sample.count == 12, let match = sample.wholeMatch(of: /0+([1-9][0-9]{5})0/) else { return nil }
        return String(match.1)
    }

    /// Sequencing.com's file names: "<kit><kit>-<KIT>-30x-WGS-Sequencing_com-MM-DD-YY.1.fq.gz" -> "SQWN0001"; nil for any other name.
    public static func sequencingComKit(fileName: String) -> String? {
        guard fileName.range(of: "sequencing_com", options: .caseInsensitive) != nil
                || fileName.range(of: "sequencing.com", options: .caseInsensitive) != nil else { return nil }
        return fileName.split(whereSeparator: { "-_.".contains($0) }).map(String.init)
            .first { lab(forKitID: $0) == "Sequencing" || $0.wholeMatch(of: /[A-Z]{2,6}\d{3,8}/) != nil }
    }

    /// "…-Sequencing_com-11-07-26.1.fq.gz" -> "2026-11-07": month, day, year, the day Sequencing made the test.
    public static func sequencingComDate(fileName: String) -> String? {
        guard sequencingComKit(fileName: fileName) != nil,
              let m = fileName.firstMatch(of: /[Ss]equencing[_.]com-(\d{2})-(\d{2})-(\d{2})/),
              let month = Int(m.1), (1...12).contains(month), let day = Int(m.2), (1...31).contains(day) else { return nil }
        return "20\(m.3)-\(m.1)-\(m.2)"
    }

    /// YSEQ's genomes: "00000_bwa-mem_hg38_sorted.bam" (and its "_chrY.bam"), aligned on YSEQ's server (bwa mem -M against
    /// /genomes/0/refseq/hg38/hg38.fa, sorted in /usr/local/geospiza/var/tmp), with no @RG. 00000 is the customer's number:
    /// the kit is WGS00000. nil for any other file.
    public static func yseqKit(fileName: String, commandLines: [String]) -> String? {
        let byPipeline = commandLines.contains { $0.contains("/usr/local/geospiza/") || $0.contains("/genomes/0/refseq/") }
        guard let match = fileName.firstMatch(of: /^(\d{4,7})_bwa-mem_/), byPipeline || fileName.contains("_bwa-mem_hg") else { return nil }
        return "WGS" + match.1
    }

    public static func lab(forKitID kit: String, inName: Bool = false) -> String? {
        // The labs and their kit-ID patterns are in BundledResources/labs/catalog.json (`LabCatalog`).
        if let lab = LabCatalog.shared.lab(forKitID: kit, inName: inName) { return lab }
        // Biocampus's padded sample number as a kit ID: 000006543210 is kit 654321.
        if biocampusKit(sample: kit) != nil { return "Biocampus" }
        return nil
    }

    /// Biocampus's FASTQ names its files "<sample>-<flow cell>_<lane>_<barcode>_<mate>.fq.gz": 000006543210-E250000001_L01_UDB-401_1.fq.gz.
    /// The padded sample number (zeros, the kit, a 0) is the kit and tells the lab; nil for any other name.
    public static func biocampusSample(fileName: String) -> String? {
        fileName.firstMatch(of: /^(\d{12})-[A-Z0-9]+_L\d+/).map { String($0.1) }.flatMap { biocampusKit(sample: $0) != nil ? $0 : nil }
    }

    /// The day a Biocampus lane was read, from the lane's own file beside its folder: "E250000001_L01/x.fq.gz" has
    /// "E250000001_L01.txt" in the folder above ("R2100000000001<TAB>E250000001<TAB>L01<TAB>000006543210<TAB>…<TAB>2024-11-13_01:30:10<TAB>…").
    public static func laneFileDate(for fastq: URL) -> (date: String, file: String)? {
        let lane = fastq.deletingLastPathComponent()
        let file = lane.deletingLastPathComponent().appending(path: lane.lastPathComponent + ".txt")
        guard let handle = try? FileHandle(forReadingFrom: file), let data = try? handle.read(upToCount: 4096) else { return nil }
        try? handle.close()
        guard let line = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).first,
              let match = line.firstMatch(of: /(20\d{2}-\d{2}-\d{2})_\d{2}:\d{2}:\d{2}/) else { return nil }
        return (String(match.1), file.lastPathComponent)
    }

    /// The card a BAM carries in its @CO lines, if any.
    public static func fromHeader(comments: [String]) -> KitCard? {
        for comment in comments {
            guard comment.hasPrefix(headerPrefix) else { continue }
            let prefix = headerPrefix
            if var card = try? JSONDecoder().decode(KitCard.self, from: Data(comment.dropFirst(prefix.count).utf8)) {
                // Written before the lab was known: its placeholders are no facts.
                card.facts.removeAll(where: isPlaceholder)
                return card
            }
        }
        return nil
    }

    // MARK: Collecting

    /// Human genome length used for coverage from read counts.
    public static let genomeLength = 3.1e9

    /// Facts from FASTQ lanes: read names, file and folder names, read counts.
    /// `deliveries`: what the sequencing centre's own files say about each lane (`SequencingDelivery`): exact read counts, the
    /// day each run began, the machines, the library barcodes, and the quality.
    public static func fromFASTQ(_ lanes: [(input: SequencingInput, forensics: FASTQForensics?, reads: Int?)], deliveries: [LaneRecord] = []) -> KitCard {
        var card = KitCard()
        guard !lanes.isEmpty else { return card }
        card.add(.sourceFormat, lanes.count > 1 ? "FASTQ, \(lanes.count) lanes" : "FASTQ", source: "files")
        let instruments = lanes.compactMap { $0.forensics?.reads.instrument }
        if let first = instruments.first {
            card.add(.instrument, first.title, source: "read names")
            card.add(.instrumentID, first.instrumentID, source: "read names")
            card.add(.runNumber, first.runNumber, source: "read names")
            card.add(.platform, first.vendor == "MGI" ? "DNBSEQ" : first.vendor == "Illumina" ? "ILLUMINA" : first.vendor, source: "read names")
        }
        // Every run and flow cell seen in the sampled reads (a kit is often sequenced over several runs).
        let runs = Array(Set(lanes.flatMap { $0.forensics?.reads.runs ?? [] } + instruments.compactMap(\.runNumber)))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if runs.count > 1 { card.replace(.runNumber, runs.joined(separator: ", "), source: "read names") }
        let flowcells = Array(Set(instruments.compactMap(\.flowcell) + lanes.flatMap { $0.forensics?.reads.flowcells ?? [] })).sorted()
        if !flowcells.isEmpty { card.add(.flowcells, flowcells.joined(separator: ", "), source: "read names") }
        var lanesSeen: [String] = []
        for lane in lanes {
            for l in lane.forensics?.lanes ?? [lane.input.lane].compactMap({ $0 }) where !lanesSeen.contains(l) { lanesSeen.append(l) }
        }
        if !lanesSeen.isEmpty { card.add(.lanes, lanesSeen.sorted().joined(separator: ", "), source: "read names") }
        if let length = lanes.compactMap({ $0.forensics?.reads.maxLength }).max() {
            card.add(.readLength, "\(length) bp", source: "reads")
            let records = lanes.compactMap(\.reads).reduce(0, +)
            if records > 0 {
                card.add(.readPairs, "about \((records / 2).formatted())", source: "file sizes")
                card.add(.coverage, String(format: "about %.1fx", Double(records) * Double(length) / genomeLength), source: "reads × length ÷ 3.1 Gb")
            }
        }
        card.add(.indexSequence, lanes.lazy.compactMap { $0.forensics?.indexSequence }.first, source: "read names")
        // Sequencing (Sequencing.com) names its files "sqwn0001sqwn0001-SQWN0001-30x-WGS-Sequencing_com-11-07-26.1.fq.gz": the kit is the
        // part in capitals, and 11-07-26 is the day the lab made the test, month first (7 November 2026).
        if let file = lanes.first?.input.files.first, let kit = sequencingComKit(fileName: file.lastPathComponent) {
            card.add(.kitID, kit, source: "file name")
            card.add(.lab, "Sequencing", source: "file name")
            card.add(.testDate, sequencingComDate(fileName: file.lastPathComponent), source: "the lab’s date in the file name")
        }
        card.take(deliveries: deliveries, of: lanes.count)
        // Biocampus's lanes say when each was read: the earliest day, and how many runs there were (a top-up comes later).
        let laneDays = lanes.compactMap { laneFileDate(for: $0.input.files[0]) }
        if let first = laneDays.map(\.date).min() {
            let runs = Set(laneDays.map(\.date)).count
            card.add(.testDate, first, source: "the lab’s lane file \(laneDays.first { $0.date == first }?.file ?? "")" + (runs > 1 ? " (the earliest of \(runs) days read)" : ""))
        }
        for lane in lanes {
            if let date = runDate(in: lane.input.files[0]) {
                card.add(.testDate, date.value, source: date.source)
                break
            }
        }
        // Kit from the file name, without the mate marker: "DN000001_L001_R1_001.fastq.gz" -> "DN000001", "GFX0000001-R1.fastq.gz" -> "GFX0000001".
        if let file = lanes.first?.input.files.first {
            let stem = URL(fileURLWithPath: InputScanner.mateKey(file).0).lastPathComponent
            if let sample = biocampusSample(fileName: stem), let kit = biocampusKit(sample: sample) {
                card.add(.kitID, kit, source: "Biocampus’s sample number \(sample) in the file name (zeros, the kit, a 0)")
                card.add(.lab, "Biocampus", source: "sample number in the file name")
                card.add(.sample, sample, source: "file name")
            } else if let kit = stem.components(separatedBy: CharacterSet(charactersIn: "_.")).first, kit.count >= 3 {
                card.add(.kitID, kit, source: "file name")
                card.add(.lab, lab(forKitID: kit, inName: true), source: "kit ID pattern")
            }
            // The file says only the lab's sample name (brg3_L00_R1.fq.gz): the kit's folder, or the one above, may hold its ID.
            if card[.lab] == nil, let folder = folderKit(of: file) {
                card.replace(.kitID, folder.kit, source: "folder name (\(folder.name))")
                card.add(.lab, lab(forKitID: folder.kit, inName: true), source: "kit ID pattern")
                if let sample = stem.components(separatedBy: CharacterSet(charactersIn: "_.")).first, sample != folder.kit {
                    card.add(.sample, sample, source: "file name")
                }
            }
        }
        return card
    }

    /// A kit ID with a known lab in the names of the folders a file lies in (two levels up): "@X000001/X000001/brg3_L00_R1.fq.gz"
    /// gives X000001. A "@" (a forum handle in front of a folder's name) is left off.
    static func folderKit(of file: URL) -> (kit: String, name: String)? {
        var folder = file.deletingLastPathComponent()
        for _ in 0..<2 {
            let name = folder.lastPathComponent
            let bare = name.hasPrefix("@") ? String(name.dropFirst()) : name
            if lab(forKitID: bare, inName: true) != nil { return (bare, name) }
            if let part = bare.split(whereSeparator: { "-_.".contains($0) }).map(String.init).first(where: { lab(forKitID: $0, inName: true) != nil }) {
                return (part, name)
            }
            folder = folder.deletingLastPathComponent()
        }
        return nil
    }

    /// The facts the sequencing centre's own lane files give (`LaneRecord`), for the kit's FASTQ lanes: exact counts in place of
    /// the estimates made from file sizes, and the runs, machines, libraries, and quality the reads do not say.
    public mutating func take(deliveries: [LaneRecord], of laneCount: Int) {
        guard !deliveries.isEmpty else { return }
        let n = deliveries.count
        let whole = n == laneCount
        let flowcells = deliveries.map(\.flowCell).sorted()
        replace(.flowcells, flowcells.joined(separator: ", "), source: "the lab's lane files")
        let machines = Array(Set(deliveries.compactMap(\.machineID))).sorted()
        if !machines.isEmpty { replace(.instrumentID, machines.joined(separator: ", "), source: "the lab's run table (Machine ID)") }
        let libraries = Array(Set(deliveries.compactMap(\.library))).sorted()
        if !libraries.isEmpty { add(.library, libraries.joined(separator: ", "), source: "the lab's file names") }
        // The runs: lanes read on the same day, in order.
        let runs = Dictionary(grouping: deliveries.filter { $0.runDay != nil }, by: { $0.runDay! }).sorted { $0.key < $1.key }
        if !runs.isEmpty {
            let text = runs.map { day, lanes in "\(Self.shortDate(day)) (\(lanes.count) \(lanes.count == 1 ? "lane" : "lanes"))" }.joined(separator: ", ")
            replace(.runs, "\(runs.count) \(runs.count == 1 ? "run" : "runs"): " + text, source: "the sequencer's run table in the lab's reports")
            if let first = runs.first, let lane = first.value.first {
                add(.testDate, first.key, source: "the sequencer's run table (\(lane.id))" + (runs.count > 1 ? ", the earliest of \(runs.count) runs" : ""))
            }
        }
        // Quality: the share of bases at Q30 over the reads, and by run when there are several.
        func q30(_ lanes: [LaneRecord]) -> Double? {
            let weighted = lanes.compactMap { lane in lane.q30Percent.flatMap { q in lane.reads.map { (q, Double($0)) } } }
            let total = weighted.map(\.1).reduce(0, +)
            return total > 0 ? weighted.map { $0.0 * $0.1 }.reduce(0, +) / total : nil
        }
        if let all = q30(deliveries) {
            let byRun = runs.compactMap { q30($0.value) }.map { String(format: "%.1f%%", $0) }
            replace(.q30, String(format: "%.1f%%", all) + (byRun.count > 1 ? " (" + byRun.joined(separator: ", ") + " by run)" : ""), source: "the lab's read statistics")
        }
        // Exact counts, when every lane has them: reads in each mate's file are the pairs.
        let reads = deliveries.compactMap(\.reads).reduce(0, +)
        if whole, deliveries.allSatisfy({ $0.reads != nil }), reads > 0 {
            replace(.readPairs, reads.formatted(), source: "the lab's read statistics (\(n) \(n == 1 ? "lane" : "lanes"))")
            if let length = deliveries.compactMap(\.readLength).max() {
                replace(.readLength, "\(length) bp", source: "the lab's read statistics")
                replace(.coverage, String(format: "about %.1fx", Double(reads) * 2 * Double(length) / Self.genomeLength), source: "the lab's exact read counts × length ÷ 3.1 Gb")
            }
        }
    }

    /// "2024-11-11" -> "11 Nov 2024".
    static func shortDate(_ day: String) -> String {
        let parts = day.split(separator: "-")
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        guard parts.count == 3, let month = Int(parts[1]), (1...12).contains(month), let d = Int(parts[2]) else { return day }
        return "\(d) \(months[month - 1]) \(parts[0])"
    }

    /// Facts from a BAM/CRAM header: a GenACGT card first, then @RG, @PG, and @SQ.
    /// The labs GenACGT knows, for the Lab field's list when the files don't say; any other name can be typed.
    public static var knownLabs: [String] { LabCatalog.shared.labs.map(\.name) }

    /// What a kit's files say about where they came from, as text a person can send when GenACGT did not name the lab:
    /// the file names, each read group, the programs with their commands (one of each), and the sequencer. No genotype,
    /// no read: only what the lab's pipeline wrote about itself. It names the kit ID, so sending it is the person's choice.
    public static func labClues(files: [String], bam: BAMForensics?, fastq: [FASTQForensics], typedLab: String?) -> String {
        var lines = ["GenACGT did not recognize this kit's lab." + (typedLab.map { " Typed by hand: \($0)." } ?? ""), "", "Files:"]
        lines += files.map { "  " + $0 }
        if let bam {
            lines += ["", "Read groups (@RG):"]
            for group in bam.readGroups.prefix(4) {
                let fields: [(String, String?)] = [("ID", group.id), ("SM", group.sample), ("LB", group.library), ("CN", group.center),
                                                   ("PL", group.platform), ("PM", group.platformModel), ("PU", group.platformUnit), ("DT", group.date)]
                lines.append("  " + fields.compactMap { name, value in value.map { "\(name):\($0)" } }.joined(separator: "  "))
            }
            if bam.readGroups.count > 4 { lines.append("  … \(bam.readGroups.count) in all") }
            lines += ["", "Programs (@PG):"]
            var seen = Set<String>()
            for program in bam.programs where seen.insert(program.name).inserted {
                lines.append("  \(program.label)")
                if let command = program.commandLine { lines.append("    " + String(command.prefix(600))) }
            }
            if let path = bam.referencePath { lines += ["", "Reference: \(path)"] }
            if let instrument = bam.reads?.instrument { lines += ["", "Sequencer (read names): \(instrument.title)"] }
            if let name = bam.reads?.firstName { lines.append("First read: \(name)") }
        }
        for sample in fastq.prefix(2) {
            if let instrument = sample.reads.instrument { lines += ["", "Sequencer (FASTQ read names): \(instrument.title)"] }
            if let name = sample.reads.firstName { lines.append("First read: \(name)") }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// tellmeGen's alignments: bwa-mem2 against a reference in the lab's own bucket.
    public static func isTellmeGenPipeline(_ commandLines: [String]) -> Bool {
        commandLines.contains { $0.contains("bioinformatica-wgs-utils") }
    }

    /// FTDNA's Big Y BAM names its own storage in the reheader step's @PG
    /// (`samtools reheader /mnt/vault01/ftdna_customer_files/temp/GRC999000026/…`), and nothing else in the header says FTDNA:
    /// no CN, and SM is the lab's sample-sheet name ("GRC999000026_S245_L00"), not the customer's kit number.
    public static func isFTDNAPipeline(_ commandLines: [String]) -> Bool {
        commandLines.contains { $0.contains("ftdna_customer_files") }
    }

    public static func fromBAM(_ forensics: BAMForensics, input: SequencingInput) -> KitCard {
        var card = fromHeader(comments: forensics.comments) ?? KitCard()
        let groups = forensics.readGroups
        card.add(.lab, groups.lazy.compactMap(\.center).first { $0 != placeholderLab }, source: "@RG CN")
        if let kit = yseqKit(fileName: input.files[0].lastPathComponent, commandLines: forensics.programs.compactMap(\.commandLine)) {
            card.add(.kitID, kit, source: "YSEQ's file name (the customer's number)")
            card.add(.lab, "YSEQ", source: "YSEQ's file name and pipeline (@PG)")
        }
        // tellmeGen's pipeline names its own storage in every alignment command (the reference in
        // gs://bioinformatica-wgs-utils): the lab's own mark, whatever form the kit ID takes.
        if isTellmeGenPipeline(forensics.programs.compactMap(\.commandLine)) {
            card.add(.lab, "tellmeGen", source: "its pipeline’s storage in @PG (bioinformatica-wgs-utils)")
        }
        let ftdna = isFTDNAPipeline(forensics.programs.compactMap(\.commandLine))
        if ftdna { card.add(.lab, "FTDNA", source: "its storage in @PG (ftdna_customer_files)") }
        // A sample name like "WGSE" (WGS Extract’s) is no kit ID; a Nebula or Dante kit ID in the file name comes first ("OK_NG00000001-T2T.cram").
        if let kit = input.files[0].lastPathComponent.split(whereSeparator: { "-_.".contains($0) }).map(String.init).first(where: { lab(forKitID: $0, inName: true) != nil }) {
            card.add(.kitID, kit, source: "file name")
            card.add(.lab, lab(forKitID: kit, inName: true), source: "kit ID pattern")
        }

        // Biocampus (MGI DNBSEQ) pads its kit number to 12 digits with a 0 after it: SM "000001234560" is kit 123456.
        // The lab's own number stays as Sample (and goes into the journal).
        if let sample = groups.lazy.compactMap(\.sample).first, let kit = biocampusKit(sample: sample) {
            card.add(.kitID, kit, source: "Biocampus's sample number \(sample) (zeros, the kit, a 0)")
            card.add(.lab, "Biocampus", source: "@RG SM pattern")
        }
        // A kit followed by its lab's tags (MyHeritage's "GRC999000001_MH-LCG-PILOT-…"): the kit alone.
        if let sample = groups.lazy.compactMap(\.sample).first,
           let kit = sampleKit(sample: sample, library: groups.lazy.compactMap(\.library).first) {
            card.add(.kitID, kit, source: "@RG SM (the kit before its tags: \(sample))")
            card.add(.lab, lab(forSample: sample) ?? lab(forKitID: kit), source: "@RG SM pattern")
        }
        // A lab pipeline that wrote the sample twice ("ULMEDCB00001_ULMEDCB00001"): once is the kit ID.
        if let sample = groups.lazy.compactMap(\.sample).first, let once = repeatedOnce(sample) {
            card.add(.kitID, once, source: "@RG SM (written twice: \(sample))")
            card.add(.lab, lab(forKitID: once), source: "kit ID pattern")
        }
        // The sample name is a kit ID when it has digits (Dante's "GFX0000001"); a name without
        // them is a placeholder (WGS Extract writes the session's name, "WGSE"), which is no kit ID.
        // FTDNA's SM is its sample sheet's name, not the customer's kit number, which the file does not hold.
        if !ftdna, let sample = groups.lazy.compactMap(\.sample).first, sample.contains(where: \.isNumber) || lab(forKitID: sample) != nil {
            card.add(.kitID, sample, source: "@RG SM")
            if let lab = lab(forKitID: sample) { card.add(.lab, lab, source: "kit ID pattern") }
        }
        // WGS Extract's own placeholders (SM WGSE, LB lb, in a realign of its own) name no sample or library: a person's
        // CRAM made there read "sample = WGSE · from the lab's file" in every file built from it (26 November 2026).
        card.add(.sample, groups.lazy.compactMap(\.sample).first { !Self.isPlaceholder($0, tag: "SM") }, source: "@RG SM")
        card.add(.testDate, groups.lazy.compactMap(\.date).first.map { String($0.prefix(10)) }, source: "@RG DT")
        card.add(.platform, groups.lazy.compactMap(\.platform).first { !Self.isPlaceholder($0, tag: "PL") }, source: "@RG PL")
        // Ultima Genomics (MyHeritage's genomes): one sequencer model, the UG 100; PM names the machine ("V145") and PU starts
        // with the run ("427049_1.20250828.<barcode>": run 427049, its part 1), not a flow cell.
        let ultima = groups.contains { $0.platform?.uppercased() == "ULTIMA" } || forensics.reads?.instrument?.vendor == "Ultima"
        if ultima, !groups.contains(where: { $0.platform?.uppercased() == "ULTIMA" }) {
            // The read group was rewritten (WGS Extract's SM WGSE, no PL): Ultima's read names still tell the sequencer, and
            // the one lab selling Ultima genomes to the public is MyHeritage. A guess, said as one; a lab typed or read wins.
            card.add(.instrument, "Ultima UG 100", source: "read names (Ultima's run_part-number form)")
            card.add(.runNumber, forensics.reads?.runs.joined(separator: ", "), source: "read names (Ultima's run)")
            card.add(.lab, "MyHeritage", source: "a guess from Ultima's read names: MyHeritage sells the Ultima genomes")
        }
        if ultima {
            card.add(.instrument, "Ultima UG 100", source: "@RG PL ULTIMA (Ultima Genomics' one sequencer)")
            card.add(.instrumentID, groups.lazy.compactMap(\.platformModel).first, source: "@RG PM (the machine)")
            let runs = Set(groups.compactMap { $0.platformUnit?.split(whereSeparator: { "._".contains($0) }).first.map(String.init) }).sorted()
            card.add(.runNumber, runs.joined(separator: ", "), source: "@RG PU (Ultima's run)")
        }
        card.add(.instrument, groups.lazy.compactMap(\.platformModel).first ?? forensics.reads?.instrument?.title, source: "@RG PM / read names")
        card.add(.library, groups.lazy.compactMap(\.library).first { !Self.isPlaceholder($0, tag: "LB") }, source: "@RG LB")
        // PU: "HXX.1.SAMPLE" (Illumina) or "E150023941_L01" (MGI): flow cell, then lane.
        let units = groups.compactMap(\.platformUnit).filter { !Self.isPlaceholder($0, tag: "PU") }.map { $0.split(whereSeparator: { $0 == "." || $0 == "_" }).map(String.init) }
        let flowcells = Array(Set(units.compactMap(\.first))).sorted()
        let lanes = Array(Set(units.compactMap { $0.count > 1 ? $0[1] : nil })).sorted()
        if !groups.isEmpty, !ultima {
            card.add(.lanes, flowcells.count > 1 ? "\(groups.count) read groups on \(flowcells.count) flow cells (\(lanes.joined(separator: ", ")))"
                                                 : "\(groups.count) read groups", source: "@RG")
        }
        if !ultima { card.add(.flowcells, flowcells.count > 4 ? "\(flowcells.prefix(3).joined(separator: ", ")) and \(flowcells.count - 3) more"
                                                 : flowcells.joined(separator: ", "), source: "@RG PU") }
        // No PU (Genopoisk's BAMs: the read group restamped by the person's pipeline): the read names' machine and flow cells.
        if flowcells.isEmpty, !ultima, let reads = forensics.reads, reads.instrument != nil {
            card.add(.instrumentID, reads.instrument?.instrumentID, source: "read names")
            card.add(.flowcells, reads.flowcells.joined(separator: ", "), source: "read names")
        }
        if let first = flowcells.first, let model = InstrumentDetector.mgiModel(flowcell: first) {
            card.add(.instrument, "MGI \(model)", source: "flow cell \(first)")
        }
        card.add(.sourceFormat, input.kind == .cram ? "CRAM" : "BAM", source: "file")
        card.add(.sourceBuild, forensics.identity.isHg19 ? "hg19" : forensics.identity.build?.rawValue, source: "@SQ lengths")
        card.add(.labAligner, forensics.aligner?.label, source: "@PG")
        if let reads = forensics.reads { card.add(.readLength, "\(reads.maxLength) bp", source: "reads") }
        if let date = runDate(in: input.files[0]) { card.add(.testDate, date.value, source: date.source) }
        takeEarlierHands(forensics.labHeader, into: &card)
        return card
    }

    /// What a tool between the lab and GenACGT did, said as its own (22 December 2026, the person: a Wegen kit realigned
    /// by WGS Extract showed WGS Extract's bwa mem as "the lab's aligner" and the session's name as its kit ID, while the
    /// lab's FASTQ names, in WGS Extract's command, held the kit's number): the earlier aligner goes into Realigned before,
    /// not Lab's aligner, and the lab's FASTQ names give the kit ID in place of a name GenACGT took from the session.
    public static func takeEarlierHands(_ carried: [String], into card: inout KitCard) {
        guard let earlier = LabProvenance.earlierAligner(carried) else { return }
        card.facts.removeAll { $0.key == .labAligner && earlier.label.contains($0.value) }
        card.add(.realignedBy, earlier.label, source: "\(earlier.hand.rawValue)'s @PG, carried in the file's header", origin: .other)
        guard let kit = LabProvenance.kitID(fromFASTQNames: earlier.fastq) else { return }
        // A kit ID that is only the session's name (no digit, from GenACGT's own fields) yields to the lab's number.
        card.facts.removeAll { $0.key == .kitID && $0.origin == .session && !$0.value.contains(where: \.isNumber) }
        card.add(.kitID, kit, source: "the lab's FASTQ names in \(earlier.hand.rawValue)'s @PG (\(earlier.fastq.joined(separator: ", ")))")
        card.add(.lab, lab(forKitID: kit), source: "kit ID pattern")
    }

    /// A sequencing date from an Illumina run folder (230512_A00123_0456_BHXXXXXX), a date in a
    /// path component (2023-05-12, 20230512), or, last, the file's modification date.
    public static func runDate(in file: URL) -> (value: String, source: String)? {
        for component in file.pathComponents.reversed() {
            if let m = component.firstMatch(of: /^(\d{2})(\d{2})(\d{2})_[A-Z]+\d+_\d+_/), let month = Int(m.2), (1...12).contains(month) {
                return ("20\(m.1)-\(m.2)-\(m.3)", "run folder name")
            }
            if let m = component.firstMatch(of: /(20\d{2})[-_]?(\d{2})[-_]?(\d{2})/), let month = Int(m.2), (1...12).contains(month),
               let day = Int(m.3), (1...31).contains(day) {
                return ("\(m.1)-\(m.2)-\(m.3)", "date in a name")
            }
        }
        if let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
            return (date.formatted(.iso8601.year().month().day()), "file date (may be the download date)")
        }
        return nil
    }
}
