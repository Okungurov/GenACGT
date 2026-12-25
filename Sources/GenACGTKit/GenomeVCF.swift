import Foundation

/// A lab's whole-genome VCF read for haplogroups (22 December 2026, the person's wish: the haplogroup is known while the
/// kit's genome is still being built). A preliminary call: any BAM or CRAM of the kit takes its place.
/// A gVCF tells where the sample is like the reference (its blocks), so markers count for and against a branch. A plain VCF
/// holds the differences alone: a marker without a line is taken as not read on Y, so the Y may stop above the real branch.
public struct GenomeVCF: Sendable {
    /// A stretch read as the reference, in `depth` reads at least.
    struct Block: Sendable, Equatable { var start: Int, end: Int, depth: Int }
    /// A chrM line: REF, the allele the sample carries (nil when the line can't tell).
    struct MTSite: Sendable, Equatable { var position: Int, ref: String, allele: String? }

    var y: [Int: PileupCall] = [:]
    var yBlocks: [Block] = []
    var mt: [MTSite] = []
    var mtBlocks: [Block] = []
    /// SNPs called on X outside the regions it shares with Y.
    var xHom = 0, xHet = 0

    /// Reads the VCF's X slice tells a sex by, and the heterozygous share between a man's (errors only) and a woman's (about 60%).
    static let xSlice = 20_000_000...30_000_000
    static let minXSites = 200

    /// Nil when X holds too few SNPs to tell.
    public var sex: ChromosomalSex? {
        let sites = xHom + xHet
        guard sites >= Self.minXSites else { return nil }
        return Double(xHet) / Double(sites) < 0.25 ? .male : .female
    }

    /// A read depth where the VCF gives none: its caller passed the genotype, so the marker counts.
    static let assumedDepth = 10
    /// A block the caller itself doubts (GQ below this) is not taken as the reference.
    static let minBlockGQ = 10

    mutating func add(_ line: Substring) {
        guard !line.hasPrefix("#") else { return }
        let f = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard f.count >= 10, let position = Int(f[1]) else { return }
        let chrom = BuildDetector.canonical(String(f[0]))
        guard chrom == "Y" || chrom == "MT" || chrom == "X" && Self.xSlice.contains(position) else { return }
        let keys = f[8].split(separator: ":"), values = f[9].split(separator: ":", omittingEmptySubsequences: false)
        func value(_ key: Substring) -> Substring? { keys.firstIndex(of: key).flatMap { $0 < values.count ? values[$0] : nil } }
        func info(_ key: String) -> Int? {
            f[7].split(separator: ";").first { $0.hasPrefix(key + "=") }.flatMap { Int($0.dropFirst(key.count + 1)) }
        }
        let ref = f[3].uppercased()
        // <NON_REF>, <*> and "." stand for no allele of the sample's; their place in AD and GT is kept.
        let alts = f[4].split(separator: ",").map { $0.uppercased() }
        let isReal = { (a: String) in !a.hasPrefix("<") && a != "." && a != "*" }
        let passed = f[6] == "PASS" || f[6] == "."
        let genotype = value("GT")?.split(whereSeparator: { "/|".contains($0) }).map { Int($0) } ?? []
        let isCalled = !genotype.isEmpty && !genotype.contains(nil)

        if !alts.contains(where: isReal) {
            guard chrom != "X", isCalled, genotype.allSatisfy({ $0 == 0 }) else { return }
            let depth = info("MIN_DP") ?? value("MIN_DP").flatMap { Int($0) } ?? value("DP").flatMap { Int($0) } ?? Self.assumedDepth
            guard depth > 0, value("GQ").flatMap({ Int($0) }).map({ $0 >= Self.minBlockGQ }) ?? true else { return }
            let block = Block(start: position, end: max(position, info("END") ?? position + ref.count - 1), depth: depth)
            if chrom == "Y" { yBlocks.append(block) } else { mtBlocks.append(block) }
            return
        }
        let alleles = [ref] + alts
        let ad = value("AD")?.split(separator: ",").map { Int($0) ?? 0 }
        let depths = ad.flatMap { $0.count == alleles.count && $0.reduce(0, +) > 0 ? $0 : nil }
        let same = isCalled && Set(genotype).count == 1 ? genotype[0] : nil

        switch chrom {
        case "X":
            guard passed, isCalled, ref.count == 1, alts.allSatisfy({ !isReal($0) || $0.count == 1 }), genotype.contains(where: { $0 != 0 }) else { return }
            if same != nil { xHom += 1 } else { xHet += 1 }
        case "Y":
            guard passed, ref.count == 1, alts.allSatisfy({ !isReal($0) || $0.count == 1 }) else { return }
            var counts = [0, 0, 0, 0]
            if let depths {
                for (allele, n) in zip(alleles, depths) { if let i = Self.index(allele) { counts[i] += n } }
            } else if let same, alleles.indices.contains(same), let i = Self.index(alleles[same]) {
                counts[i] = value("DP").flatMap { Int($0) } ?? Self.assumedDepth
            }
            let depth = counts.reduce(0, +)
            if depth > 0 { y[position] = PileupCall(depth: depth, counts: counts) }
        default:
            // The allele most reads carry, as `MTAlignment.majorityVCF`. Callers' filters are made for the autosomes and drop
            // true chrM variants, so a line that failed one still counts when its reads are many and agree.
            var allele: String?
            if let depths, let best = depths.indices.max(by: { depths[$0] < depths[$1] }) {
                let total = depths.reduce(0, +), share = Double(depths[best]) / Double(total)
                if share > 0.5, passed || total >= 20 && share >= 0.7, best == 0 || isReal(alleles[best]) { allele = alleles[best] }
            } else if passed, let same, alleles.indices.contains(same), same == 0 || isReal(alleles[same]) {
                allele = alleles[same]
            }
            mt.append(MTSite(position: position, ref: ref, allele: allele))
        }
    }

    private static func index(_ allele: String) -> Int? {
        switch allele { case "A": 0; case "C": 1; case "G": 2; case "T": 3; default: nil }
    }

    /// The reads at these Y positions: the SNP lines, and in a gVCF the reference's base inside its blocks.
    func pileup(at positions: [Int], reference: (Int) -> Character?) -> [Int: PileupCall] {
        let blocks = yBlocks.sorted { $0.start < $1.start }
        var calls: [Int: PileupCall] = [:]
        for position in Set(positions) {
            if let call = y[position] { calls[position] = call; continue }
            var low = 0, high = blocks.count
            while low < high {
                let middle = (low + high) / 2
                if blocks[middle].end < position { low = middle + 1 } else { high = middle }
            }
            guard low < blocks.count, blocks[low].start <= position, let base = reference(position), let i = Self.index(String(base)) else { continue }
            var counts = [0, 0, 0, 0]
            counts[i] = blocks[low].depth
            calls[position] = PileupCall(depth: blocks[low].depth, counts: counts)
        }
        return calls
    }

    /// The sample's mitochondrion: the reference's with the VCF's alleles in it, N where a line can't tell and, in a gVCF,
    /// where nothing was read. Nil when a line's REF is not the reference's base (another chrM: hg19's Yoruba, not rCRS).
    func mitochondrion(on reference: String) -> String? {
        let bases = Array(reference.uppercased())
        var known = [Bool](repeating: mtBlocks.isEmpty, count: bases.count)
        for block in mtBlocks where block.start >= 1 && block.start <= bases.count {
            for i in (block.start - 1)..<min(block.end, bases.count) { known[i] = true }
        }
        var out = "", next = 0
        func copy(to end: Int) { while next < end { out.append(known[next] ? bases[next] : "N"); next += 1 } }
        for site in mt.sorted(by: { $0.position < $1.position }) {
            let start = site.position - 1, end = start + site.ref.count
            guard start >= 0, end <= bases.count else { return nil }
            for (a, b) in zip(site.ref, bases[start..<end]) where a != b && a != "N" && b != "N" { return nil }
            // Of two that overlap the first stays.
            guard start >= next else { continue }
            copy(to: start)
            out += site.allele ?? String(repeating: "N", count: site.ref.count)
            next = end
        }
        copy(to: bases.count)
        return out
    }

    /// Whether the file is a VCF by its name.
    public static func isVCF(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name.hasSuffix(".vcf.gz") || name.hasSuffix(".vcf")
    }

    enum Part { case y, mt }

    /// The records of Y (with X's slice, for the sex) or of the mitochondrion. An indexed VCF is read there alone; one without
    /// an index is read through. bcftools writes to a file read line by line: a gVCF's Y is over 100 MB of text.
    static func read(_ url: URL, _ part: Part, bcftools: URL, environment: [String: String]) throws -> (records: GenomeVCF, contig: Contig) {
        let contigs = LabGenomeVCF.parseContigs(ForensicsReader.head(of: url, bytes: 1 << 20))
        func contig(_ name: String) -> Contig? { contigs.first { BuildDetector.canonical($0.name) == name } }
        guard let main = contig(part == .y ? "Y" : "MT") else {
            throw HaplogroupFinder.Failure.tool("\(url.lastPathComponent) names no \(part == .y ? "Y" : "mitochondrial") chromosome: the lab’s VCF leaves it out.")
        }
        var regions = [main.name]
        if part == .y, let x = contig("X") { regions.append("\(x.name):\(xSlice.lowerBound)-\(xSlice.upperBound)") }
        let out = FileManager.default.temporaryDirectory.appending(path: "genacgt-vcf-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: out) }
        let indexed = [".tbi", ".csi"].contains { FileManager.default.fileExists(atPath: url.path + $0) }
        func run(_ option: String) -> (text: String, status: Int32) {
            ForensicsReader.output(bcftools, ["view", "-H", option, regions.joined(separator: ","), "-Ov", "-o", out.path, url.path],
                                   environment: environment, limit: 1 << 20)
        }
        // An index that no longer fits its file: read through.
        guard indexed && run("-r").status == 0 || run("-t").status == 0 else {
            throw HaplogroupFinder.Failure.tool("bcftools could not read \(url.lastPathComponent).")
        }
        let data = try Data(contentsOf: out, options: .alwaysMapped)
        var records = GenomeVCF()
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: 10) ?? data.endIndex
            records.add(Substring(decoding: data[start..<end], as: UTF8.self))
            start = end < data.endIndex ? data.index(after: end) : end
        }
        return (records, main)
    }
}

extension HaplogroupFinder {
    /// The VCF is a woman's (X's heterozygous SNPs): she has no Y to find. The card takes the sex; no failure to show.
    public struct FemaleVCF: Error {}

    /// The Y of a lab's genome VCF. `reference`: the genome it was called on, for a gVCF's blocks (without it only its SNP
    /// lines count).
    @concurrent
    public static func findY(genomeVCF url: URL, build: GenomeBuild, reference: URL?, samtools: URL, bcftools: URL,
                             environment: [String: String], data: URL, yfull: YFullData? = nil, chip: ChipPanel? = nil,
                             sexKnown: Bool = false) async throws -> (calls: YCalls, sex: ChromosomalSex?) {
        let (vcf, _) = try GenomeVCF.read(url, .y, bcftools: bcftools, environment: environment)
        if !sexKnown, vcf.sex == .female { throw FemaleVCF() }
        guard !vcf.y.isEmpty || !vcf.yBlocks.isEmpty else {
            throw Failure.tool("\(url.lastPathComponent) holds no Y calls: the lab’s VCF leaves them out. The BAM or CRAM tells the Y.")
        }
        let bases = vcf.yBlocks.isEmpty ? nil : reference.flatMap { YReferenceBases.load(fasta: $0, samtools: samtools, environment: environment) }
        let calls = try callY(build: build, data: data, yfull: yfull, chip: chip) { positions in
            vcf.pileup(at: positions) { bases?.base(at: $0) }
        }
        return (calls, vcf.sex)
    }

    /// The mtDNA of a lab's genome VCF. rCRS (16,569 bases) comes with the app; hg19's chrM needs its genome here.
    @concurrent
    public static func findMT(genomeVCF url: URL, reference: URL?, samtools: URL, bcftools: URL, environment: [String: String],
                              data: URL) async throws -> MTHaplogroup {
        guard let text = try? String(contentsOf: data.appending(path: "rCRS.fa"), encoding: .utf8) else { throw Failure.missingData("rCRS.fa") }
        let rcrs = MTAlignment.sequence(fasta: text)
        let (vcf, contig) = try GenomeVCF.read(url, .mt, bcftools: bcftools, environment: environment)
        guard !vcf.mt.isEmpty else {
            throw Failure.tool("\(url.lastPathComponent) holds no mtDNA variants: the lab’s VCF leaves them out. The BAM or CRAM tells the mtDNA.")
        }
        var sample = contig.length == rcrs.count ? vcf.mitochondrion(on: rcrs) : nil
        if sample == nil {
            guard let reference else { throw Failure.needsReference("Reading the mitochondrion of a VCF on hg19") }
            let own = ForensicsReader.output(samtools, ["faidx", reference.path, contig.name], environment: environment, limit: 1 << 20)
            if own.status == 0 { sample = vcf.mitochondrion(on: MTAlignment.sequence(fasta: own.text)) }
        }
        guard let sample, let aligned = MTAlignment.aligned(sample: sample, rcrs: rcrs) else {
            throw Failure.tool("The mitochondrion of \(url.lastPathComponent) doesn’t line up with rCRS.")
        }
        var named = MTHaplogroup(haplogroup: "", quality: 0, variants: aligned.variants.count, polymorphisms: aligned.variants)
        named.unread = aligned.unread
        return named
    }
}
