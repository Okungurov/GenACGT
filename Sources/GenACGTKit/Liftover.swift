import Foundation

/// A UCSC chain file (liftOver): maps positions of one assembly onto another.
///   chain score tName tSize tStrand tStart tEnd qName qSize qStrand qStart qEnd id
///   size dt dq   (aligned block, then gaps in source and target)
///   size         (last block)
/// "t" is the source assembly (hg19 in hg19ToHg38), "q" the target.
public struct ChainFile: Sendable {
    struct Chain: Sendable {
        var score: Int64
        var sourceStart: Int
        var sourceEnd: Int
        var target: String
        var targetSize: Int
        var reverse: Bool
        /// Aligned blocks: source start, target start (0-based, target strand), length.
        var blocks: [(source: Int, target: Int, size: Int)]
    }

    /// Chains per canonical source contig ("1", "X", "MT"), best score first.
    private var chains: [String: [Chain]] = [:]
    public private(set) var chainCount = 0

    /// `only`: the canonical source contigs to keep ("Y"); the other chains' blocks are skipped as they are read
    /// (9 December 2026: a Y search lifts chrY's markers only, and the whole GRCh38 → T2T chain held 69 MB; two loads of
    /// it in one search, six kits opened one after another, and GenACGT reached 552 MB).
    public init(text: String, only: Set<String>? = nil) {
        var current: Chain?
        var sourceCursor = 0
        var targetCursor = 0
        var sourceName = ""
        var skipping = false
        func finish() {
            if let chain = current { chains[sourceName, default: []].append(chain) }
            current = nil
        }
        // Line by line, with no array of every line (a chain file has about a million).
        var rest = Substring(text)
        while !rest.isEmpty {
            let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
            let line = rest[rest.startIndex..<end]
            rest = end == rest.endIndex ? "" : rest[rest.index(after: end)...]
            if line.isEmpty { continue }
            if line.hasPrefix("chain") {
                finish()
                skipping = false
                // UCSC separates the header with spaces; some chains (WGS Extract's CHM13 ones) use tabs.
                let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                guard f.count >= 12, let score = Int64(f[1]), let tStart = Int(f[5]), let tEnd = Int(f[6]),
                      let qSize = Int(f[8]), let qStart = Int(f[10]) else { continue }
                sourceName = BuildDetector.canonical(String(f[2]))
                if let only, !only.contains(sourceName) {
                    skipping = true
                    continue
                }
                current = Chain(score: score, sourceStart: tStart, sourceEnd: tEnd,
                                target: BuildDetector.canonical(String(f[7])), targetSize: qSize,
                                reverse: f[9] == "-", blocks: [])
                sourceCursor = tStart
                targetCursor = qStart
                chainCount += 1
            } else if current != nil, !skipping {
                let f = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
                guard let size = Int(f[0]) else { continue }
                current!.blocks.append((sourceCursor, targetCursor, size))
                sourceCursor += size
                targetCursor += size
                if f.count >= 3, let dt = Int(f[1]), let dq = Int(f[2]) {
                    sourceCursor += dt
                    targetCursor += dq
                }
            }
        }
        finish()
        for key in chains.keys { chains[key]!.sort { $0.score > $1.score } }
    }

    /// Reads a .chain or .chain.gz file; `only`, the chains of those canonical source contigs alone.
    public static func load(_ url: URL, only: Set<String>? = nil) -> ChainFile? {
        guard let text = url.pathExtension == "gz" ? Gzip.text(of: url) : try? String(contentsOf: url, encoding: .utf8),
              !text.isEmpty else { return nil }
        let chain = ChainFile(text: text, only: only)
        return chain.chainCount > 0 ? chain : nil
    }

    public struct Lifted: Sendable, Equatable {
        /// Canonical contig ("1", "X", "MT").
        public var chrom: String
        /// 1-based position.
        public var position: Int
        /// The target is on the other strand: alleles must be complemented.
        public var reverse: Bool
    }

    /// Lifts a 1-based position; nil when no chain covers it.
    public func lift(chrom: String, position: Int) -> Lifted? {
        let zero = position - 1
        guard let candidates = chains[BuildDetector.canonical(chrom)] else { return nil }
        for chain in candidates where zero >= chain.sourceStart && zero < chain.sourceEnd {
            // Binary search: last block starting at or before the position.
            var low = 0, high = chain.blocks.count - 1, found = -1
            while low <= high {
                let mid = (low + high) / 2
                if chain.blocks[mid].source <= zero { found = mid; low = mid + 1 } else { high = mid - 1 }
            }
            guard found >= 0 else { continue }
            let block = chain.blocks[found]
            guard zero < block.source + block.size else { continue }
            let onTargetStrand = block.target + (zero - block.source)
            let targetZero = chain.reverse ? chain.targetSize - 1 - onTargetStrand : onTargetStrand
            return Lifted(chrom: chain.target, position: targetZero + 1, reverse: chain.reverse)
        }
        return nil
    }
}

/// A whole .gz file's text, inflated in the app by libdeflate (`Deflate.gunzip`: BGZF block by block, a plain gzip member
/// by member; /usr/bin/gzip -dc until 5 December 2026): nil when it can't be read, is not gzip, or is cut.
public enum Gzip {
    public static func text(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return Deflate.gunzip(data).map { String(decoding: $0, as: UTF8.self) }
    }
}

/// A tool of macOS's own (gzip, unzip, zipinfo) run to its end: what it wrote, when it ended well. Not in Activity,
/// which lists the bundled tools a kit's work starts.
public enum SystemTool {
    public static func output(_ path: String, _ arguments: [String]) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }
}

// MARK: Built-in manifests and raw data files

/// A SNP list shipped with the app or imported from a raw data file:
/// "rsid<TAB>chromosome<TAB>position" in GRCh37, chromosomes 1–22, X, Y, MT.
public struct SNPPanel: Sendable, Equatable {
    public struct SNP: Sendable, Equatable {
        public var rsid: String
        public var chrom: String
        public var position: Int
    }

    public var name: String
    public var build: GenomeBuild
    public var snps: [SNP]

    /// Parses the panel TSV (comments with "#", optional "# build=GRCh37").
    public static func parse(_ text: String, name: String) -> SNPPanel {
        var build: GenomeBuild = .grch37
        var snps: [SNP] = []
        snps.reserveCapacity(700_000)
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("#") {
                if let b = MicroarrayManifest.build(named: String(line)), line.lowercased().contains("build") { build = b }
                continue
            }
            let f = line.split(separator: "\t")
            guard f.count >= 3, let position = Int(f[2]) else { continue }
            snps.append(SNP(rsid: String(f[0]), chrom: BuildDetector.canonical(String(f[1])), position: position))
        }
        return SNPPanel(name: name, build: build, snps: snps)
    }

    /// Reads a raw data file from 23andMe, AncestryDNA, MyHeritage, or FamilyTreeDNA
    /// and keeps rsID, chromosome, and position. Genotypes are dropped.
    public static func fromRawData(_ text: String, name: String) -> SNPPanel {
        var build: GenomeBuild = .grch37
        var snps: [SNP] = []
        var seen = Set<String>()
        snps.reserveCapacity(700_000)
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                let lower = line.lowercased()
                if lower.contains("build 38") || lower.contains("grch38") { build = .grch38 }
                if lower.contains("build 37") || lower.contains("grch37") { build = .grch37 }
                continue
            }
            let fields = line.contains("\t")
                ? line.split(separator: "\t").map(String.init)
                : line.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) }
            guard fields.count >= 3, let position = Int(fields[2]), position > 0 else { continue }
            let rsid = fields[0]
            guard rsid.hasPrefix("rs") || rsid.hasPrefix("i"), seen.insert(rsid).inserted else { continue }
            // AncestryDNA numbers X, Y, PAR, and MT as 23, 24, 25, 26.
            let chrom: String = switch fields[1].uppercased() {
            case "23": "X"
            case "24": "Y"
            case "25", "XY": "X"
            case "26", "M": "MT"
            default: BuildDetector.canonical(fields[1].uppercased())
            }
            guard BuildDetector.primary.contains(chrom) else { continue }
            snps.append(SNP(rsid: rsid, chrom: chrom, position: position))
        }
        return SNPPanel(name: name, build: build, snps: snps)
    }

    public var tsv: String {
        "# GenACGT SNP panel: \(name)\n# build=\(build.rawValue)\n" + snps.map { "\($0.rsid)\t\($0.chrom)\t\($0.position)" }.joined(separator: "\n") + "\n"
    }

    /// The panel as an export manifest for an input of `inputBuild`.
    /// Output positions stay in the panel's build; query positions are lifted
    /// when the input is another build. SNPs that do not lift stay in the file as "--".
    public func manifest(for inputBuild: GenomeBuild?, chain: ChainFile?) -> (manifest: MicroarrayManifest, unlifted: Int)? {
        let needsLift = inputBuild != nil && inputBuild != build
        if needsLift && chain == nil { return nil }
        var unlifted = 0
        let sites = snps.map { snp -> ManifestSite in
            var site = ManifestSite(rsid: snp.rsid, chrom: snp.chrom, position: snp.position,
                                    outputChrom: snp.chrom, outputPosition: snp.position)
            // The mitochondrion is not lifted: the 23andMe panel names its positions on rCRS, which is GRCh38's chrM and
            // hs37d5's too, while UCSC's hg19ToHg38 chain starts from hg19's own chrM (shifted from about position 310).
            // Lifted, 71% of the mitochondrion's genotypes read the wrong base on PersonI's GRCh38 genome.
            if needsLift, BuildDetector.canonical(snp.chrom) == "MT" { return site }
            if needsLift, let chain {
                if let lifted = chain.lift(chrom: snp.chrom, position: snp.position) {
                    site.chrom = lifted.chrom
                    site.position = lifted.position
                    site.reverseStrand = lifted.reverse
                } else {
                    site.chrom = ""  // no contig matches: written as "--"
                    unlifted += 1
                }
            }
            return site
        }
        let manifest = MicroarrayManifest(sites: sites, build: needsLift ? inputBuild : build, outputBuild: build,
                                          hasOutputPositions: needsLift, skippedLines: 0)
        return (manifest, unlifted)
    }
}

/// Built-in panels in the app bundle (BundledResources/manifests) and panels
/// the person imported (Application Support/GenACGT/manifests).
public enum PanelLibrary {
    public struct Entry: Sendable, Equatable, Identifiable {
        public var url: URL
        public var title: String
        public var isBuiltIn: Bool
        public var id: String { url.path }

        public init(url: URL, title: String, isBuiltIn: Bool) {
            self.url = url
            self.title = title
            self.isBuiltIn = isBuiltIn
        }
    }

    public static func entries(bundled: URL?, imported: URL) -> [Entry] {
        func list(_ folder: URL?, builtIn: Bool) -> [Entry] {
            guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
            return files.filter { $0.lastPathComponent.hasSuffix(".tsv.gz") || $0.lastPathComponent.hasSuffix(".tsv") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                .map { Entry(url: $0, title: title(for: $0), isBuiltIn: builtIn) }
        }
        return list(bundled, builtIn: true) + list(imported, builtIn: false)
    }

    /// "23andMe_v5_GRCh37.tsv.gz" -> "23andMe v5 GRCh37"
    static func title(for url: URL) -> String {
        var name = url.lastPathComponent
        for suffix in [".tsv.gz", ".tsv"] where name.hasSuffix(suffix) { name = String(name.dropLast(suffix.count)) }
        return name.replacingOccurrences(of: "_", with: " ")
    }

    public static func load(_ entry: Entry) -> SNPPanel? {
        let text = entry.url.pathExtension == "gz" ? Gzip.text(of: entry.url) : try? String(contentsOf: entry.url, encoding: .utf8)
        guard let text else { return nil }
        let panel = SNPPanel.parse(text, name: entry.title)
        return panel.snps.isEmpty ? nil : panel
    }

    /// Saves a panel as gzip TSV into `folder`; returns its URL.
    public static func save(_ panel: SNPPanel, to folder: URL, fileName: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // One gzip member made by libdeflate at level 9, as gzip -9 made it before.
        let saved = folder.appending(path: fileName + ".tsv.gz")
        guard let packed = Deflate.gzip(Data(panel.tsv.utf8)) else { throw CocoaError(.fileWriteUnknown) }
        try packed.write(to: saved, options: .atomic)
        return saved
    }
}
