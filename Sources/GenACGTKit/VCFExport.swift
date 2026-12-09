import Foundation

// VCF output for two uses: a panel file in Genotek's style (the chip's positions plus every Y and mitochondrial site,
// so the haplogroups reach as deep as the markers allow), and the whole genome's variants for health reports
// (Gene2Rx, GenVue take GRCh37 or GRCh38). GenACGT writes the calls it already read (bcftools' genotype per site);
// nothing here reads a file.

/// One site a VCF lists: where it is, its alleles, and the call there (nil: no call, written as ./.).
public struct VCFRecord: Sendable, Equatable {
    public var chrom: String
    public var position: Int
    public var rsid: String?
    public var ref: String
    /// Comma-separated, as VCF has them; "." for none.
    public var alt: String
    /// The genotype as VCF writes it: "0/1", "1/1", "0/0", or nil for no call.
    public var genotype: String?
    public var depth: Int?

    public init(chrom: String, position: Int, rsid: String?, ref: String, alt: String, genotype: String?, depth: Int?) {
        self.chrom = chrom
        self.position = position
        self.rsid = rsid
        self.ref = ref
        self.alt = alt
        self.genotype = genotype
        self.depth = depth
    }
}

public enum VCFExport {
    /// The header lines: format, reference, one contig line per chromosome written, the sample, and what GenACGT made.
    /// `sites` says whose list the positions come from (the panel VCF's chip, Y, and MT sites), credited in the file.
    public static func header(sample: String, build: String, contigs: [(name: String, length: Int)], source: String,
                              date: Date = .now, kind: String, sites: String? = nil) -> String {
        var lines = [
            "##fileformat=VCFv4.2",
            "##fileDate=\(date.formatted(.iso8601.year().month().day()))",
            "##source=GenACGT \(kind)",
            "##reference=\(build)",
            "##GenACGT_source=\(source)",
        ]
        if let sites { lines.append("##GenACGT_sites=\(sites)") }
        lines += [
            "##FORMAT=<ID=GT,Number=1,Type=String,Description=\"Genotype\">",
            "##FORMAT=<ID=DP,Number=1,Type=Integer,Description=\"Read depth\">",
        ]
        for contig in contigs {
            lines.append("##contig=<ID=\(contig.name),length=\(contig.length)>")
        }
        lines.append("#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\tFORMAT\t\(sample)")
        return lines.joined(separator: "\n") + "\n"
    }

    /// The records in genome order (chromosomes as the header lists them, then position).
    /// Only the records on `order`'s contigs, the ones the header declares: a chip position lifted onto an unplaced contig
    /// (chr1_KI270706v1_random, 164 of PersonC's 1,068,521 on GRCh38) is no line of a file whose header does not name it.
    public static func body(_ records: [VCFRecord], order: [String]) -> String {
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        let sorted = records.filter { rank[$0.chrom] != nil }.sorted { a, b in
            let ra = rank[a.chrom] ?? Int.max, rb = rank[b.chrom] ?? Int.max
            return ra != rb ? ra < rb : a.position < b.position
        }
        var lines: [String] = []
        lines.reserveCapacity(sorted.count)
        for r in sorted {
            let gt = r.genotype ?? "./."
            let dp = r.depth.map(String.init) ?? "."
            lines.append([r.chrom, String(r.position), r.rsid ?? ".", r.ref, r.alt, ".", "PASS", ".", "GT:DP", "\(gt):\(dp)"]
                .joined(separator: "\t"))
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    /// The panel VCF's records from bcftools query output: each site once (its first record), the chip's rsID where it has
    /// one, no call below `minDepth` reads (as the microarray tables write "--").
    public static func panelRecords(query: String, manifest: MicroarrayManifest, minDepth: Int) -> [VCFRecord] {
        var rsids: [String: String] = [:]
        for site in manifest.sites where site.rsid != "." { rsids["\(BuildDetector.canonical(site.chrom)):\(site.position)"] = site.rsid }
        var seen = Set<String>()
        var records: [VCFRecord] = []
        for var record in parseQuery(query) {
            let key = "\(record.chrom):\(record.position)"
            guard seen.insert(key).inserted else { continue }
            record.rsid = rsids[key]
            if (record.depth ?? 0) < minDepth { record.genotype = nil }
            records.append(record)
        }
        return records
    }

    /// The main chromosomes' header lines (canonical names, as the records have them), in the file's order.
    public static func mainContigs(_ contigs: [Contig]) -> [(name: String, length: Int)] {
        let main = Set((1...22).map(String.init) + ["X", "Y", "MT"])
        return contigs.map { (BuildDetector.canonical($0.name), $0.length) }.filter { main.contains($0.0) }.map { (name: $0.0, length: $0.1) }
    }

    /// bcftools' GT ("0/1", "1", "0|0") as the VCF genotype with its separator kept, or nil when no call.
    public static func genotype(_ gt: String) -> String? {
        let parts = gt.split(whereSeparator: { $0 == "/" || $0 == "|" })
        guard !parts.isEmpty, parts.allSatisfy({ Int($0) != nil }) else { return nil }
        let separator: Character = gt.contains("|") ? "|" : "/"
        return parts.map(String.init).joined(separator: String(separator))
    }

    /// Reads bcftools query output (`%CHROM\t%POS\t%REF\t%ALT\t[%GT]\t[%DP]`) into records.
    public static func parseQuery(_ text: String) -> [VCFRecord] {
        var records: [VCFRecord] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 5, let position = Int(f[1]) else { continue }
            records.append(VCFRecord(chrom: BuildDetector.canonical(f[0]), position: position, rsid: nil, ref: f[2], alt: f[3],
                                     genotype: genotype(f[4]), depth: f.count >= 6 ? Int(f[5]) : nil))
        }
        return records
    }
}

/// The sites a panel VCF reads beyond the chip's SNPs (23andMe v5, GRCh37): every Y marker (yleaf's, and YFull's lifted from
/// hg38 to GRCh37 by the chain), and the whole mitochondrion. Positions only; the alleles come from the reads.
public enum VCFPanel {
    public static let mitochondrionLength = 16_569

    /// The panel VCF's sites beyond the chip's, in a GRCh37 or GRCh38 file's coordinates: yleaf's Y markers, YFull's
    /// (hg38, lifted to GRCh37 by `chainHg38ToHg19`), and the whole mitochondrion (rCRS, 16,569 bases) when the file's
    /// MT is rCRS. Empty for other builds (T2T's chrM is rotated; hg18 has no marker list).
    public static func extraSites(build: GenomeBuild?, mitochondrionLength: Int?, yleaf: [YMarker], yfull: [YFullMarker],
                                  chainHg38ToHg19: ChainFile?) -> [(chrom: String, position: Int)] {
        extraSites(build: build, mitochondrionLength: mitochondrionLength, yleafPositions: yleaf.map(\.position),
                   yfullPositions: yfull.map(\.position), chainHg38ToHg19: chainHg38ToHg19)
    }

    /// The same from the markers' positions alone (hg38 for YFull's): what the export needs, without a record per marker
    /// (YFull's 415,000 with their names, read before every export).
    public static func extraSites(build: GenomeBuild?, mitochondrionLength: Int?, yleafPositions: [Int], yfullPositions: [Int],
                                  chainHg38ToHg19: ChainFile?) -> [(chrom: String, position: Int)] {
        guard build == .grch37 || build == .grch38 else { return [] }
        var set = Set<Int>()
        for position in yleafPositions where position > 0 { set.insert(position) }
        if build == .grch38 {
            for position in yfullPositions where position > 0 { set.insert(position) }
        } else if let chain = chainHg38ToHg19 {
            // As `lifted(with:)` places a marker: onto Y only.
            for position in yfullPositions {
                guard let lifted = chain.lift(chrom: "chrY", position: position), BuildDetector.canonical(lifted.chrom) == "Y",
                      lifted.position > 0 else { continue }
                set.insert(lifted.position)
            }
        }
        var sites = set.sorted().map { (chrom: "Y", position: $0) }
        if mitochondrionLength == Self.mitochondrionLength {
            sites += (1...Self.mitochondrionLength).map { (chrom: "MT", position: $0) }
        }
        return sites
    }
}
