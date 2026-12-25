import Foundation

/// A reference genome FASTA and what is next to it.
public struct ReferenceStatus: Sendable, Equatable {
    public enum Compression: String, Sendable { case none, bgzip, gzip }

    public var fasta: URL
    public var compression: Compression
    public var contigs: [Contig]?
    public var identity: BuildIdentity?
    public var hasFAI: Bool
    /// bwa-mem4's index (`BWAMem4.indexSuffixes`).
    public var hasMem4Index: Bool
    public var hasDict: Bool
    /// The sequence MD5s of the contigs that tell it from a reference with the same contigs (`KnownReferences.tellingContigs`:
    /// T2T-CHM13's chrY and chrM), read when it is inspected; empty for any other.
    public var contigMD5: [String: String] = [:]

    public init(fasta: URL, compression: Compression, contigs: [Contig]?, identity: BuildIdentity?, hasFAI: Bool,
                hasMem4Index: Bool, hasDict: Bool) {
        self.fasta = fasta
        self.compression = compression
        self.contigs = contigs
        self.identity = identity
        self.hasFAI = hasFAI
        self.hasMem4Index = hasMem4Index
        self.hasDict = hasDict
    }

    /// minibwa index (.mbw and .l2b next to the FASTA, prefix = FASTA path).
    /// A FASTA gzipped with plain gzip: samtools can't index it, it has to be unpacked (bgzip'd ones can be).
    public var isPlainGzip: Bool {
        guard fasta.pathExtension.lowercased() == "gz", let handle = try? FileHandle(forReadingFrom: fasta) else { return false }
        defer { try? handle.close() }
        let head = [UInt8]((try? handle.read(upToCount: 18)) ?? Data())
        // BGZF: gzip with the FEXTRA flag and a "BC" subfield.
        let bgzf = head.count >= 14 && head[0] == 0x1f && head[1] == 0x8b && head[3] & 4 != 0 && head[12] == 0x42 && head[13] == 0x43
        return !bgzf
    }

    public var hasMinibwaIndex: Bool {
        [".mbw", ".l2b"].allSatisfy { FileManager.default.fileExists(atPath: fasta.path + $0) }
    }
    /// ALT contigs (minibwa does not handle them).
    public var hasALTContigs: Bool { identity?.extras.contains("ALT contigs") ?? false }
    /// The files of one index next to the FASTA, those that exist. engine nil: the .fai (and a bgzip .gzi).
    public func indexFiles(_ engine: AlignerEngine?) -> [URL] {
        let suffixes: [String] = switch engine {
        case nil: [".fai", ".gzi"]
        case .minibwa: [".mbw", ".l2b"]
        case .bwaMem: BWAMem4.indexSuffixes + BWAMem4.sideSuffixes
        }
        return suffixes.map { URL(fileURLWithPath: fasta.path + $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The FASTA, every index, and its sequence dictionary (x.dict or x.fa.dict).
    public var allFiles: [URL] {
        let indexes = ([nil, .minibwa, .bwaMem] as [AlignerEngine?]).flatMap(indexFiles)
        let dicts = [fasta.deletingPathExtension().path + ".dict", fasta.path + ".dict"].map { URL(fileURLWithPath: $0) }
        return Array(Set([fasta] + indexes + dicts.filter { FileManager.default.fileExists(atPath: $0.path) }))
            .sorted { $0.path < $1.path }
    }

    /// The build from contig lengths, else from the file name ("chm13v2.0.fa", "hs37d5.fa").
    public var assembly: GenomeBuild? {
        identity?.build ?? MicroarrayManifest.build(named: fasta.lastPathComponent)
    }

}

/// One finding of the Reference Guardian.
public struct GuardianFinding: Sendable, Equatable, Identifiable {
    public enum Level: Int, Sendable, Comparable {
        case ok, note, fixable, blocking
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }
    public var level: Level
    public var title: String
    public var detail: String
    public var id: String { title }

    public init(level: Level, title: String, detail: String) {
        self.level = level
        self.title = title
        self.detail = detail
    }
}

/// What a run needs from the reference and its inputs.
public enum RunKind: String, Sendable, Codable, CaseIterable {
    case align, prepare, export, extract, alignT2T, cram, merge, unalign, yfull, reheader, repair, index, health, pack

    /// Runs that need a reference genome.
    var needsReference: Bool { self != .prepare && self != .merge && self != .unalign && self != .yfull && self != .reheader && self != .repair && self != .index && self != .pack }
    var aligns: Bool { self == .align || self == .alignT2T || self == .extract }
}

/// Checks that the reference, the input, and the manifest belong together,
/// and says what to do when they do not.
public enum ReferenceGuardian {
    /// The FASTA files in a folder and its subfolders, largest first.
    /// One Reference folder can hold GRCh37 and T2T-CHM13 side by side.
    public static func fastaFiles(in folder: URL) -> [URL] {
        let suffixes = FolderInspector.referenceExtensions
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey],
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            if enumerator.level > 2 { enumerator.skipDescendants(); continue }
            if suffixes.contains(where: { url.lastPathComponent.lowercased().hasSuffix("." + $0) }) { files.append(url) }
        }
        return files.sorted { InputScanner.size($0) > InputScanner.size($1) }
    }

    /// The FASTA a BAM or CRAM was made with: the file its @SQ UR names, else one with the same
    /// contigs (names and lengths), else any of the same build.
    public static func reference(matching input: BAMForensics, among all: [ReferenceStatus]) -> ReferenceStatus? {
        // A FASTA whose known contig MD5s differ from the file's (a plain T2T for a Y-masked T2T's CRAM, by name or path
        // too) is never its reference.
        let references = all.filter { !KnownReferences.conflict(input.contigMD5, $0.contigMD5) }
        if let path = input.referencePath.map({ $0.replacingOccurrences(of: "file://", with: "") }) {
            let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
            // The FASTA the header names counts only when it holds every contig of the file: a FASTA of that name with other
            // contigs decodes none of the file's slices (the test in CRAMReferenceMatchTests).
            let holdsAll: (ReferenceStatus) -> Bool = { ref in ref.contigs.map { Set($0).isSuperset(of: input.contigs) } ?? true }
            if let exact = references.first(where: { $0.fasta.standardizedFileURL.path == standardized && holdsAll($0) }) { return exact }
            if let sameName = references.first(where: { $0.fasta.lastPathComponent == URL(fileURLWithPath: path).lastPathComponent && holdsAll($0) }) { return sameName }
        }
        let wanted = Set(input.contigs)
        // The same contigs, and no telling contig of another sequence (a Y-masked T2T's CRAM against the plain T2T).
        if let same = references.first(where: { $0.contigs.map(Set.init) == wanted }) { return same }
        // One holding every contig of the file, of the same sequence (not UCSC's hg38 for an analysis set's file: `KnownReferences.reads`).
        if let superset = references.first(where: { ref in
            ref.contigs.map { KnownReferences.reads(file: input.contigs, with: $0, fileMD5: input.contigMD5, referenceMD5: ref.contigMD5) } ?? false
        }) { return superset }
        // A BAM is read by any FASTA of its build (its regions, a pileup); a CRAM's slices on a contig the FASTA lacks don't
        // decode (hs38DH's ALT, decoy, and HLA reads against the no-ALT set), so it waits for one that holds them all.
        if input.isCRAM { return nil }
        return input.identity.build.flatMap { reference(for: $0, among: references) }
    }

    /// The reference for a build among several. Without an exact match, the one FASTA
    /// whose build is not recognized (never one recognized as another build).
    /// Several FASTAs of the build: the one a run can use (`preference`), so a full GRCh38 with ALT contigs dropped beside
    /// the no-ALT analysis set never takes its place for minibwa because it is bigger.
    public static func reference(for build: GenomeBuild, among references: [ReferenceStatus],
                                 engine: AlignerEngine? = nil) -> ReferenceStatus? {
        let matches = references.filter { $0.assembly == build }
        if !matches.isEmpty {
            // `references` is largest first; a stable pick keeps that order among equals.
            return matches.enumerated().min { a, b in
                let pa = preference(a.element, engine: engine), pb = preference(b.element, engine: engine)
                return pa != pb ? pa.lexicographicallyPrecedes(pb) : a.offset < b.offset
            }?.element
        }
        let unknown = references.filter { $0.assembly == nil }
        return unknown.count == 1 ? unknown[0] : nil
    }

    /// Lower is better: a file samtools can read (not plain gzip), then one minibwa takes (no ALT contigs; minibwa is
    /// every whole build's aligner unless bwa-mem4 is chosen), then GenACGT's own genome of the build, then the aligner's
    /// index ready, then the .fai.
    static func preference(_ reference: ReferenceStatus, engine: AlignerEngine?) -> [Int] {
        let minibwa = (engine ?? .minibwa) == .minibwa
        let indexed = switch engine ?? .minibwa {
        case .minibwa: reference.hasMinibwaIndex
        case .bwaMem: reference.hasMem4Index
        }
        return [reference.compression == .gzip || reference.isPlainGzip ? 1 : 0,
                minibwa && reference.hasALTContigs ? 1 : 0,
                // GenACGT's own genome of the build before any other of it, so a kit's BAM and its CRAM share one reference
                // (30 November 2026: a GRCh38.d1.vd1 in the folder was larger and was built on; its CRAM then needed it too).
                // A FASTA of the person's own is built on when chosen as its own row in Build CRAM.
                ReferenceCatalog.suggested.contains(reference.fasta.lastPathComponent) ? 0 : 1,
                indexed ? 0 : 1,
                reference.hasFAI ? 0 : 1]
    }

    public static func inspect(fasta: URL) -> ReferenceStatus {
        let fm = FileManager.default
        let compression = compression(of: fasta)
        let fai = URL(fileURLWithPath: fasta.path + ".fai")
        var contigs = fm.fileExists(atPath: fai.path) ? FastaIndex.read(fai) : nil
        if contigs == nil, compression == .none { contigs = scanHeaders(fasta) }
        let dictPath = fasta.deletingPathExtension().path + ".dict"
        var status = ReferenceStatus(
            fasta: fasta,
            compression: compression,
            contigs: contigs,
            identity: contigs.map(BuildDetector.identify),
            hasFAI: fm.fileExists(atPath: fai.path),
            hasMem4Index: BWAMem4.hasIndex(fasta),
            hasDict: fm.fileExists(atPath: dictPath) || fm.fileExists(atPath: fasta.path + ".dict")
        )
        // T2T-CHM13 and its Y-masked copies have the same contigs: their chrY and chrM tell them apart (kept with the file).
        if let contigs, compression == .none, status.hasFAI, case let names = KnownReferences.tellingContigs(contigs), !names.isEmpty {
            if let kept = FileResults.read("refmd5", for: fasta), let sums = try? JSONDecoder().decode([String: String].self, from: kept) {
                status.contigMD5 = sums
            } else {
                status.contigMD5 = ContigMD5.of(names, fasta: fasta)
                if let data = try? JSONEncoder().encode(status.contigMD5) { FileResults.write("refmd5", data, for: fasta) }
            }
        }
        return status
    }

    /// gzip magic 1f 8b; bgzip adds a "BC" extra field.
    public static func compression(of file: URL) -> ReferenceStatus.Compression {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return .none }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 18), head.count >= 4 else { return .none }
        let bytes = [UInt8](head)
        guard bytes[0] == 0x1F, bytes[1] == 0x8B else { return .none }
        let hasExtra = bytes[3] & 0x04 != 0
        if hasExtra, bytes.count >= 14, bytes[12] == 0x42, bytes[13] == 0x43 { return .bgzip }
        return .gzip
    }

    /// Contig names and lengths from an uncompressed FASTA, without an index.
    static func scanHeaders(_ fasta: URL) -> [Contig]? {
        guard InputScanner.size(fasta) < 64 << 20, let text = try? String(contentsOf: fasta, encoding: .utf8) else { return nil }
        var contigs: [Contig] = []
        var name: String?
        var length = 0
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix(">") {
                if let name { contigs.append(Contig(name: name, length: length)) }
                name = line.dropFirst().split(separator: " ").first.map(String.init)
                length = 0
            } else {
                length += line.count
            }
        }
        if let name { contigs.append(Contig(name: name, length: length)) }
        return contigs
    }

    // MARK: Checks

    /// What the reference alone needs for a run of this kind; `indexComes`: the aligner's index is on GenACGT's list and is
    /// downloaded before the build.
    public static func check(reference: ReferenceStatus?, for kind: RunKind, engine: AlignerEngine = .minibwa, indexComes: Bool = false) -> [GuardianFinding] {
        guard let reference else {
            return !kind.needsReference ? [] : [GuardianFinding(level: .blocking, title: "No reference genome",
                detail: kind == .alignT2T || kind == .extract ? "Put the T2T-CHM13v2.0 FASTA (chm13v2.0.fa) into the Reference Genome folder."
                                          : "Choose the Reference Genome folder with the FASTA file the reads should be compared against.")]
        }
        var findings: [GuardianFinding] = []
        switch reference.compression {
        case .gzip:
            findings.append(GuardianFinding(level: .blocking, title: "Reference is gzip-compressed",
                detail: "samtools and bcftools need bgzip or no compression. Run: gunzip \(reference.fasta.lastPathComponent), or recompress it with bgzip."))
        case .bgzip, .none: break
        }
        if let identity = reference.identity {
            let level: GuardianFinding.Level = identity.build == nil ? .note : .ok
            findings.append(GuardianFinding(level: level, title: "Reference: \(identity.summary)",
                detail: "\(identity.totalContigs) contigs, \(identity.primaryContigs) of them chromosomes 1–22, X, Y, MT."))
        }
        if !reference.hasFAI, reference.compression != .gzip, kind.needsReference {
            findings.append(GuardianFinding(level: .fixable, title: "No FASTA index (.fai)",
                detail: "GenACGT runs samtools faidx first. This takes a few minutes."))
        }
        if kind.aligns, engine == .minibwa, reference.hasALTContigs {
            findings.append(GuardianFinding(level: .blocking, title: "Reference has ALT contigs",
                detail: "minibwa does not handle ALT contigs. Use a no-ALT reference (for GRCh38: GCA_000001405.15_GRCh38_no_alt_analysis_set; hs37d5 and hg19 are fine)."))
        }
        if kind.aligns, reference.compression != .gzip {
            switch engine {
            case .bwaMem where !reference.hasMem4Index:
                let comes = indexComes || BWAMem4.indexesHere(reference.fasta)
                findings.append(GuardianFinding(level: comes ? .fixable : .blocking, title: "No bwa-mem4 index",
                    detail: comes ? "GenACGT puts it beside the genome before the build."
                        : "GenACGT has a ready one of GRCh37, GRCh38, and T2T: Settings › Genomes downloads it. Any other genome is built with minibwa."))
            case .minibwa where !reference.hasMinibwaIndex:
                findings.append(GuardianFinding(level: .fixable, title: "No minibwa index",
                    detail: "GenACGT builds it once before the first fast build: \(IndexTime.minibwaText()) for a human genome on this Mac."))
            default: break
            }
        }
        return findings
    }

    /// Whether an aligned input and the reference describe the same genome.
    public static func compare(input: BAMForensics, reference: ReferenceStatus?, for kind: RunKind) -> [GuardianFinding] {
        var findings: [GuardianFinding] = []
        let bam = input.identity
        findings.append(GuardianFinding(level: bam.build == nil ? .note : .ok, title: "Input: \(bam.summary)",
            detail: input.referencePath.map { "Aligned against \($0)." } ?? "\(bam.totalContigs) contigs in the header."))
        guard kind == .export || kind == .align || kind == .cram, let refContigs = reference?.contigs, let refIdentity = reference?.identity else {
            return findings
        }

        if let a = bam.build, let b = refIdentity.build, a != b {
            findings.append(GuardianFinding(level: .blocking, title: "Different genome builds",
                detail: "The input is aligned to \(a.title), the reference is \(b.title). Choose a \(a.title) reference, or realign the reads."))
            return findings
        }
        if bam.isHg19 != refIdentity.isHg19, bam.build == .grch37 {
            findings.append(GuardianFinding(level: .blocking, title: "hg19 and GRCh37 differ in chrM",
                detail: "One uses the 16,571 bp Yoruba chrM, the other the 16,569 bp rCRS. Mitochondrial positions would not match."))
        }
        if bam.naming != refIdentity.naming, bam.naming != .unknown, refIdentity.naming != .unknown {
            findings.append(GuardianFinding(level: .blocking, title: "Contig names differ",
                detail: "The input names chromosomes like \(bam.naming.example), the reference like \(refIdentity.naming.example). bcftools would find no positions. Use a reference with \(bam.naming.example) names."))
        }
        // Same names, different lengths: a different assembly or patch level.
        let refByName = Dictionary(refContigs.map { ($0.name, $0.length) }, uniquingKeysWith: { a, _ in a })
        if bam.naming == .unknown, bam.primaryContigs > 0,
           !input.contigs.contains(where: { BuildDetector.primary.contains(BuildDetector.canonical($0.name)) && refByName[$0.name] != nil }) {
            let example = input.contigs.first { BuildDetector.primary.contains(BuildDetector.canonical($0.name)) }?.name ?? "other names"
            findings.append(GuardianFinding(level: .blocking, title: "Contig names differ",
                detail: "The input names its chromosomes like \(example), which this reference doesn’t. Build GRCh38 or T2T from it: a build reads the reads alone, whatever the names."))
            return findings
        }
        let mismatched = input.contigs.filter { contig in
            BuildDetector.primary.contains(BuildDetector.canonical(contig.name))
                && refByName[contig.name].map { $0 != contig.length } ?? false
        }
        if !mismatched.isEmpty {
            let names = mismatched.prefix(3).map(\.name).joined(separator: ", ")
            findings.append(GuardianFinding(level: .blocking, title: "Chromosome lengths differ",
                detail: "\(names) have different lengths in the input and the reference: they are different assemblies."))
        }
        let missing = input.contigs.filter { BuildDetector.primary.contains(BuildDetector.canonical($0.name)) && refByName[$0.name] == nil }
        if !missing.isEmpty, mismatched.isEmpty, bam.naming == refIdentity.naming {
            findings.append(GuardianFinding(level: .note, title: "\(missing.count) chromosomes missing from the reference",
                detail: "\(missing.prefix(4).map(\.name).joined(separator: ", ")) will be skipped."))
        }
        return findings
    }

    /// The manifest's declared build against the input's build.
    public static func compare(manifestBuild: GenomeBuild?, input: BuildIdentity) -> [GuardianFinding] {
        guard let manifestBuild else {
            return [GuardianFinding(level: .note, title: "Manifest build not stated",
                detail: "Add a line “# build=\(input.build?.rawValue ?? "GRCh38")” or put the build in the file name, so GenACGT can check it.")]
        }
        guard let build = input.build else { return [] }
        if manifestBuild != build {
            return [GuardianFinding(level: .blocking, title: "Manifest is for \(manifestBuild.title)",
                detail: "The input is \(build.title). Use a manifest with \(build.title) positions (columns 5–6 can carry other output positions).")]
        }
        return [GuardianFinding(level: .ok, title: "Manifest: \(manifestBuild.title)", detail: "Positions match the input.")]
    }

    public static func worst(_ findings: [GuardianFinding]) -> GuardianFinding.Level {
        findings.map(\.level).max() ?? .ok
    }
}

extension Pipelines {
    /// A reference's copy with its main chromosomes named the other way (1 → chr1, MT → chrM, or back), beside it, then
    /// its .fai: for a file whose chromosomes are named unlike the reference's (tellmeGen's CRAM says chr1 on GRCh37, the
    /// folder's hs37d5 says 1). Only the names change, and for chr names the ambiguity codes (hs37d5's M, R, … on chr3)
    /// become N as in UCSC's and GENCODE's GRCh37, which such CRAMs are written against: a CRAM slice is decoded only
    /// when its stretch of the reference has the same MD5. Other contigs (GL000192.1, decoys) keep their names.
    /// Uncompressed FASTA only.
    public static func renamedReference(_ reference: ReferenceStatus, to naming: ContigNaming, folders: RunFolders, tools: ToolSet,
                                        runID: UUID = UUID()) -> (plan: PipelinePlan, output: URL) {
        let source = reference.fasta
        let stem = source.deletingPathExtension().lastPathComponent
        let output = source.deletingLastPathComponent().appending(path: "\(stem).\(naming == .ucsc ? "chr" : "ensembl").fa")
        let size = InputScanner.size(source)
        var copy = PipelineStep("Copy \(source.lastPathComponent) with \(naming.example) names", .task { context in
            try FastaRenamer.copy(source, to: output, naming: naming)
            context.log("wrote \(output.path)")
        }, weight: Double(size) / 1e9 * 4)
        copy.probe = { _ in
            let written = InputScanner.size(output)
            return size > 0 ? RunProgress(fraction: min(1, Double(written) / Double(size)), detail: "\(output.lastPathComponent)") : nil
        }
        let index = PipelineStep.run("Index the copy (samtools faidx)", ToolCommand(tools.samtools, ["faidx", output.path]),
                                     weight: Cost.faidxHuman * Double(size) / 3.1e9)
        let plan = PipelinePlan(kind: .index, title: "Make \(output.lastPathComponent) (\(naming.example) names)", steps: [copy, index],
                                outputs: [], environment: tools.environment, workingDirectory: source.deletingLastPathComponent(),
                                logURL: logURL(folders, .index, runID))
        return (plan, output)
    }
}

/// Copies a FASTA renaming its main chromosomes' header lines; the sequence lines are copied in large blocks, as they
/// are, or for chr names with IUPAC ambiguity codes made N (`chrStyleBase`), same length, so the .fai fits either way.
public enum FastaRenamer {
    /// A sequence byte as UCSC and GENCODE write GRCh37: A, C, G, T, N kept (and their soft-masked lower case), any other
    /// letter N (n when lower case). tellmeGen's CRAM on GENCODE's GRCh37 failed to decode against hs37d5's chr3
    /// (MD5 mismatch at chr3:60804392-60836861, where hs37d5 reads M R R).
    static let chrStyleBase: [UInt8] = (0...255).map { value in
        let byte = UInt8(value)
        switch byte {
        case UInt8(ascii: "A"), UInt8(ascii: "C"), UInt8(ascii: "G"), UInt8(ascii: "T"), UInt8(ascii: "N"),
             UInt8(ascii: "a"), UInt8(ascii: "c"), UInt8(ascii: "g"), UInt8(ascii: "t"), UInt8(ascii: "n"): return byte
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): return UInt8(ascii: "N")
        case UInt8(ascii: "a")...UInt8(ascii: "z"): return UInt8(ascii: "n")
        default: return byte
        }
    }

    /// Sequence bytes into `out`: as they are, or through `chrStyleBase`.
    static func appendSequence(_ bytes: Data, to out: inout Data, ambiguityAsN: Bool) {
        guard ambiguityAsN else { out.append(bytes); return }
        var mapped = bytes
        mapped.withUnsafeMutableBytes { raw in
            chrStyleBase.withUnsafeBufferPointer { table in
                for i in raw.indices { raw[i] = table[Int(raw[i])] }
            }
        }
        out.append(mapped)
    }

    /// "1" → "chr1", "MT" → "chrM" (ucsc); "chr1" → "1", "chrM" → "MT" (ensembl); any other name stays.
    public static func renamed(_ name: Substring, to naming: ContigNaming) -> Substring {
        let main = (1...22).map(String.init) + ["X", "Y"]
        switch naming {
        case .ucsc:
            if name == "MT" { return "chrM" }
            return main.contains(String(name)) ? "chr" + name : name
        case .ensembl:
            if name == "chrM" || name == "chrMT" { return "MT" }
            if name.hasPrefix("chr"), main.contains(String(name.dropFirst(3))) { return name.dropFirst(3) }
            return name
        default:
            return name
        }
    }

    public static func copy(_ source: URL, to output: URL, naming: ContigNaming) throws {
        let part = output.appendingPathExtension("part")
        FileManager.default.createFile(atPath: part.path, contents: nil)
        let reader = try FileHandle(forReadingFrom: source)
        let writer = try FileHandle(forWritingTo: part)
        defer { try? reader.close(); try? writer.close() }
        let ambiguityAsN = naming == .ucsc
        var carry = Data()
        let newline = UInt8(ascii: "\n"), header = UInt8(ascii: ">")
        while true {
            let chunk = try reader.read(upToCount: 16 << 20) ?? Data()
            // Each block starts at index 0 (Data(…)): slices keep their parent's indices, and arithmetic on them is easy
            // to get wrong across Foundation versions.
            var block = Data(carry)
            block.append(chunk)
            carry = Data()
            if !chunk.isEmpty, let last = block.lastIndex(of: newline) {
                // Keep a partial last line for the next block, so a header is never split.
                carry = Data(block[(last + 1)...])
                block = Data(block[..<(last + 1)])
            } else if !chunk.isEmpty {
                carry = block
                continue
            }
            var out = Data()
            out.reserveCapacity(block.count + 64)
            var start = block.startIndex
            var lineStart = true
            var i = block.startIndex
            while i < block.endIndex {
                if lineStart, block[i] == header, let end = block[i...].firstIndex(of: newline) {
                    appendSequence(block[start..<i], to: &out, ambiguityAsN: ambiguityAsN)
                    let line = String(decoding: block[(i + 1)..<end], as: UTF8.self)
                    let name = line.prefix { $0 != " " && $0 != "\t" }
                    out.append(Data((">" + renamed(name, to: naming) + line.dropFirst(name.count) + "\n").utf8))
                    i = end + 1
                    start = i
                    lineStart = true
                    continue
                }
                // Jump to the next line: sequence lines hold no headers.
                if let next = block[i...].firstIndex(of: newline) { i = next + 1; lineStart = true } else { i = block.endIndex }
            }
            appendSequence(block[start..<block.endIndex], to: &out, ambiguityAsN: ambiguityAsN)
            // write(contentsOf:) throws a failed write: the older write(_:) stops the whole process instead (the GitHub
            // runner's test process died here with signal 5 and no message, 6 December 2026).
            try writer.write(contentsOf: out)
            if chunk.isEmpty { break }
        }
        if !carry.isEmpty {
            var out = Data()
            appendSequence(carry, to: &out, ambiguityAsN: ambiguityAsN)
            try writer.write(contentsOf: out)
        }
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.moveItem(at: part, to: output)
    }
}
