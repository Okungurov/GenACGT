import Foundation

// Y and mtDNA haplogroups of a BAM or CRAM.
// Y: the reads at YFull's markers on chrY, walked down YFull's tree (YReads.swift).
// mtDNA: bcftools calls chrM against the reference; the variants from rCRS are placed on YFull's MTree in Swift (`MTNamer`).

/// What a genotyping chip reads on Y and MT (23andMe v5, or a raw data file you imported): the haplogroup
/// such a test reports is the one these SNPs alone reach.
public struct ChipPanel: Sendable {
    public var name: String
    /// GRCh37 positions on chromosome Y.
    public var y: Set<Int>
    /// rCRS positions (GRCh37's MT is rCRS).
    public var mt: Set<Int>

    public init(name: String, y: Set<Int>, mt: Set<Int>) {
        self.name = name
        self.y = y
        self.mt = mt
    }

    /// From a GRCh37 panel; other builds can't be matched by position.
    public init?(panel: SNPPanel) {
        guard panel.build == .grch37 else { return nil }
        name = panel.name
        y = Set(panel.snps.filter { BuildDetector.canonical($0.chrom) == "Y" }.map(\.position))
        mt = Set(panel.snps.filter { BuildDetector.canonical($0.chrom) == "MT" }.map(\.position))
        guard !y.isEmpty || !mt.isEmpty else { return nil }
    }

    /// From a GRCh37 panel file ("rsid<TAB>chromosome<TAB>position", gzip or plain), read a line at a time: only its
    /// Y and MT positions are kept. Parsing the whole 23andMe v5 panel for them (638,000 SNPs) took 0.4 s and about
    /// 100 MB at its peak, which malloc then kept: each haplogroup recheck at launch left the app 107 MB bigger.
    public init?(file: URL, name: String) {
        var build: GenomeBuild = .grch37
        var y = Set<Int>(), mt = Set<Int>()
        let read = GzipPrefix.forEachLine(in: file) { line in
            guard let first = line.first else { return }
            if first == UInt8(ascii: "#") {
                let text = String(decoding: line, as: UTF8.self)
                if text.lowercased().contains("build"), let named = MicroarrayManifest.build(named: text) { build = named }
                return
            }
            // The chromosome is the second field: Y, chrY, MT, chrM, or M; the position the third.
            guard let tab1 = line.firstIndex(of: 0x09) else { return }
            let rest = UnsafeBufferPointer(rebasing: line[(tab1 + 1)...])
            guard let tab2 = rest.firstIndex(of: 0x09) else { return }
            var chrom = rest[rest.startIndex..<tab2]
            if chrom.count > 3, chrom.starts(with: "chr".utf8) { chrom = chrom.dropFirst(3) }
            let isY = chrom.elementsEqual("Y".utf8)
            guard isY || chrom.elementsEqual("MT".utf8) || chrom.elementsEqual("M".utf8) else { return }
            var position = 0, digits = 0
            for byte in rest[(tab2 + 1)...] {
                guard byte >= 0x30, byte <= 0x39 else { break }
                position = position * 10 + Int(byte - 0x30)
                digits += 1
            }
            guard digits > 0 else { return }
            if isY { y.insert(position) } else { mt.insert(position) }
        }
        guard read, build == .grch37, !y.isEmpty || !mt.isEmpty else { return nil }
        self.init(name: name, y: y, mt: mt)
    }
}

/// A Y-SNP with a position and two alleles: moved between builds with a UCSC chain.
public protocol LiftableYSNP {
    var position: Int { get set }
    var ancestral: Character { get set }
    var derived: Character { get set }
    /// What makes it one marker (its name; YFull's branch and name): two markers at one position (a recurrent SNP on two
    /// branches, two names of one site) both stay when lifted.
    var liftIdentity: String { get }
}

extension Array where Element: LiftableYSNP {
    /// The markers in another build; those no chain block covers on Y are left out, and a marker that lands twice at one
    /// position is kept once (by position and identity: until 14 December 2026 by position alone, which dropped the second
    /// marker of a site).
    public func lifted(with chain: ChainFile) -> [Element] {
        var seen = Set<String>()
        return compactMap { marker in
            guard let lifted = chain.lift(chrom: "chrY", position: marker.position), BuildDetector.canonical(lifted.chrom) == "Y",
                  seen.insert("\(lifted.position)|\(marker.liftIdentity)").inserted else { return nil }
            var moved = marker
            moved.position = lifted.position
            if lifted.reverse {
                moved.ancestral = PileupCall.complement(marker.ancestral)
                moved.derived = PileupCall.complement(marker.derived)
            }
            return moved
        }
    }
}

/// An mtDNA call: the sample's variants from rCRS, which YFull's MTree names (`HaplogroupResults.mtYFull`); a name and a
/// quality only in calls haplogrep made on PhyloTree before November 2026.
public struct MTHaplogroup: Sendable, Equatable, Codable {
    public var haplogroup: String
    /// haplogrep's quality, 0 to 1 (0.9 or more a good call); 0 in a call made since.
    public var quality: Double
    public var variants: Int
    /// The sample's differences from rCRS: 73G 263G 315.1C …
    public var polymorphisms: [String] = []
    /// rCRS positions too thin to read (fewer reads than a call needs; nil in a call made before 14 December 2026): what
    /// the sample carries there is not known, so the MTree's walk neither counts them for nor against a branch.
    public var unread: [Int]? = nil
    /// The rCRS positions read, for the MTree's walk; nil when every one was (or the call is older).
    public var covered: Set<Int>? {
        guard let unread, !unread.isEmpty else { return nil }
        return Set(1...16_569).subtracting(unread)
    }
    /// haplogrep named it on PhyloTree: calls made before November 2026. Since then the name here is empty and YFull's
    /// MTree, walked in Swift from the variants, gives the haplogroup (`HaplogroupResults.mtYFull`): no Java.
    public var isClassified: Bool { !haplogroup.isEmpty }
    /// Sure enough to show without a question mark: haplogrep's 0.8, or no haplogrep at all (the MTree's walk stands).
    public var isSure: Bool { !isClassified || quality >= 0.8 }

    public init(haplogroup: String, quality: Double, variants: Int, polymorphisms: [String] = []) {
        self.haplogroup = haplogroup
        self.quality = quality
        self.variants = variants
        self.polymorphisms = polymorphisms
    }
}

/// A sample's mitochondrion against rCRS, in haplogrep's notation: 263G (substitution), 315.1C (insertion), 249d (deletion).
/// The sample's sequence may start anywhere (CHM13's chrM is rotated against rCRS) and carry indels.
public enum MTAlignment {
    /// The main mitochondrion's variants, from `bcftools view` of a pileup with allele depths (FORMAT/AD): at each site
    /// the allele most reads carry, when more than half do and 10 reads or more cover it. Fewer is the linear end of a
    /// rotated chrM (T2T's: rCRS's 574 lies there, where 4 clipped read ends said C and YFull, from a whole file, says
    /// A), not a call. bcftools' haploid caller drops
    /// a site read 63% one way (H1's 3010A in a sample with a second mitochondrion), and its 250-read cap tips others.
    /// A site of the reference's N (rCRS's 3107) is left out; of two overlapping, the first stays. A sites-only VCF.
    public static func majorityVCF(pileup: String, contig: String, length: Int) -> String {
        let minReads = minimumReads(pileup: pileup)
        var lines = ["##fileformat=VCFv4.2", "##contig=<ID=\(contig),length=\(length)>", "#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO"]
        var reached = 0
        for line in pileup.split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 10, let position = Int(f[1]) else { continue }
            let ref = String(f[3]).uppercased()
            guard !ref.contains("N"), position > reached else { continue }
            let alts = f[4].split(separator: ",").map(String.init)
            guard let ad = f[8].split(separator: ":").firstIndex(of: "AD") else { continue }
            let values = f[9].split(separator: ":")
            guard ad < values.count else { continue }
            let depths = values[ad].split(separator: ",").map { Int($0) ?? 0 }
            let total = depths.reduce(0, +)
            guard total >= minReads, depths.count == alts.count + 1,
                  let best = depths.indices.dropFirst().max(by: { depths[$0] < depths[$1] }),
                  alts[best - 1] != "<*>", Double(depths[best]) / Double(total) > 0.5 else { continue }
            lines.append([contig, String(position), ".", ref, alts[best - 1], ".", "PASS", "."].joined(separator: "\t"))
            reached = position + ref.count - 1
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// 10 reads, but fewer when the whole mitochondrion is thin: a hybridisation-capture library of ancient DNA (short reads,
    /// damaged bases, -q 20 -Q 20 and -C 50 leave 6 to 12 reads at X000001's 263G, 1438G, 3010A and 4769G, so H1j came out as N*).
    /// A quarter of the median depth, 3 at least: where the median is under 40 a site needs less than 10 reads.
    static func minimumReads(pileup: String) -> Int {
        var totals: [Int] = []
        for line in pileup.split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 10, !f[7].hasPrefix("INDEL"), let ad = f[8].split(separator: ":").firstIndex(of: "AD") else { continue }
            let values = f[9].split(separator: ":")
            guard ad < values.count else { continue }
            totals.append(values[ad].split(separator: ",").reduce(0) { $0 + (Int($1) ?? 0) })
        }
        guard totals.count >= 1000 else { return 10 }
        let median = totals.sorted()[totals.count / 2]
        return median >= 40 ? 10 : max(3, median / 4)
    }

    /// A BED of the chrM positions read by fewer reads than `minimumReads` (none at all included): masked as N in the
    /// sample's consensus. Empty when every position is read.
    static func thinRegions(pileup: String, contig: String, length: Int) -> String {
        let minReads = minimumReads(pileup: pileup)
        var read = Set<Int>()
        for line in pileup.split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 10, !f[7].hasPrefix("INDEL"), let position = Int(f[1]), let ad = f[8].split(separator: ":").firstIndex(of: "AD") else { continue }
            let values = f[9].split(separator: ":")
            guard ad < values.count, values[ad].split(separator: ",").reduce(0, { $0 + (Int($1) ?? 0) }) >= minReads else { continue }
            read.insert(position)
        }
        var lines: [String] = [], start: Int?
        for position in 1...max(1, length + 1) {
            let thin = position <= length && !read.contains(position)
            if thin, start == nil { start = position }
            if !thin, let begun = start { lines.append("\(contig)\t\(begun - 1)\t\(position - 1)"); start = nil }
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    /// FASTA text to one uppercase sequence.
    public static func sequence(fasta: String) -> String {
        fasta.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix(">") }.joined().uppercased()
    }

    /// Rotates the sample to start where rCRS does: the offset most probes along rCRS agree on.
    static func rotated(_ sample: [UInt8], to rcrs: [UInt8]) -> [UInt8]? {
        let n = sample.count
        guard n > 1000, rcrs.count > 1000 else { return nil }
        let doubled = sample + sample
        var votes: [Int: Int] = [:]
        for start in stride(from: 200, to: rcrs.count - 64, by: 997) {
            let probe = Array(rcrs[start..<(start + 32)])
            var i = 0
            while i + 32 <= doubled.count {
                if doubled[i] == probe[0], Array(doubled[i..<(i + 32)]) == probe { votes[((i - start) % n + n) % n, default: 0] += 1; break }
                i += 1
            }
        }
        guard let offset = votes.max(by: { $0.value < $1.value })?.key else { return nil }
        return Array(doubled[offset..<(offset + n)])
    }

    /// Variants of the sample against rCRS, sorted by position. Nil when the sequences don't line up.
    public static func variants(sample text: String, rcrs reference: String) -> [String]? {
        aligned(sample: text, rcrs: reference)?.variants
    }

    /// The same, and the rCRS positions where the sample is N (masked: too thin to read).
    public static func aligned(sample text: String, rcrs reference: String) -> (variants: [String], unread: [Int])? {
        let r = Array(reference.utf8), band = 128
        guard let s = rotated(Array(text.utf8), to: r), abs(s.count - r.count) < band else { return nil }
        // Banded global alignment (match +1, mismatch -1, gap -2): rows rCRS, columns sample.
        let width = 2 * band + 1, minus = Int32.min / 4
        var score = [Int32](repeating: minus, count: (r.count + 1) * width)
        var move = [UInt8](repeating: 0, count: (r.count + 1) * width)   // 1 diagonal, 2 up (deletion), 3 left (insertion)
        func idx(_ i: Int, _ j: Int) -> Int? { let k = j - i + band; return k >= 0 && k < width ? i * width + k : nil }
        score[idx(0, 0)!] = 0
        for j in 1...min(band, s.count) { score[idx(0, j)!] = Int32(-2 * j); move[idx(0, j)!] = 3 }
        for i in 1...r.count {
            for j in max(0, i - band)...min(s.count, i + band) {
                guard let here = idx(i, j) else { continue }
                var best = minus, from: UInt8 = 0
                if j > 0, let d = idx(i - 1, j - 1), score[d] > minus {
                    let n = r[i - 1] == UInt8(ascii: "N") || s[j - 1] == UInt8(ascii: "N")
                    let v = score[d] + (r[i - 1] == s[j - 1] || n ? 1 : -1)
                    if v > best { best = v; from = 1 }
                }
                if let u = idx(i - 1, j), score[u] > minus, score[u] - 2 > best { best = score[u] - 2; from = 2 }
                if j > 0, let l = idx(i, j - 1), score[l] > minus, score[l] - 2 > best { best = score[l] - 2; from = 3 }
                score[here] = best
                move[here] = from
            }
        }
        guard let end = idx(r.count, s.count), score[end] > minus else { return nil }
        // Trace back, then write rCRS-numbered variants.
        var i = r.count, j = s.count
        var found: [(position: Int, order: Int, text: String)] = []
        var unread: [Int] = []
        var insertion: [UInt8] = []
        func flush(after position: Int) {
            for (k, base) in insertion.reversed().enumerated() { found.append((position, k + 1, "\(position).\(k + 1)\(Character(UnicodeScalar(base)))")) }
            insertion = []
        }
        while i > 0 || j > 0 {
            guard let here = idx(i, j) else { return nil }
            switch move[here] {
            case 1:
                flush(after: i)
                if s[j - 1] == UInt8(ascii: "N"), r[i - 1] != UInt8(ascii: "N") { unread.append(i) }
                if r[i - 1] != s[j - 1], s[j - 1] != UInt8(ascii: "N"), "ACGT".utf8.contains(s[j - 1]) {
                    found.append((i, 0, "\(i)\(Character(UnicodeScalar(s[j - 1])))"))
                }
                i -= 1; j -= 1
            case 2:
                flush(after: i)
                found.append((i, 0, "\(i)d"))
                i -= 1
            case 3:
                insertion.append(s[j - 1])
                j -= 1
            default:
                return nil
            }
        }
        flush(after: 0)
        // Left out: the first and last two positions, where the circle was cut (a deletion at 1 and an
        // insertion at 16568 are the same base), and 3106–3107, rCRS's placeholder N that no sample carries.
        let r0 = r.count
        let variants = found.filter { $0.position > 2 && $0.position < r0 - 1 && !(3106...3107).contains($0.position) }
            .sorted { ($0.position, $0.order) < ($1.position, $1.order) }.map(\.text)
        return (variants, unread.sorted())
    }
}

/// Both calls for one file, kept in the database with the file (`FileResults`, kind haplogroups).
public struct HaplogroupResults: Sendable, Equatable, Codable {
    /// The Y on YFull's tree.
    public var yfull: YFullHaplogroup?
    public var mt: MTHaplogroup?
    /// The same mtDNA on YFull's MTree ("D4e4-a1a" where haplogrep's PhyloTree says D4e4), when it is downloaded.
    public var mtYFull: YFullMTHaplogroup?
    /// How the mitochondrion was called: 2 read every read (bcftools' 250 cap dropped real sites); 3 takes the allele
    /// most reads carry (bcftools' haploid caller dropped a site read 63% one way); 4 took it from 3 reads, which made
    /// T2T's clipped chrM end a variant; 5 wants 10 again; 6 wants a quarter of the median depth (3 to 10) when the mitochondrion is thin (ancient capture). An older mt call is made again on its own (seconds), not the Y.
    public var mtVersion: Int?
    public static let currentMTVersion = 6
    public var mtIsStale: Bool { mt != nil && mtVersion != Self.currentMTVersion }
    /// What a chip test would report: the same calls with the chip's SNPs only.
    public var chip: String?
    public var yChip: YChipLevel?
    public var yfullChip: YFullHaplogroup?
    /// The chip's mitochondrion named on PhyloTree 17 (the tree 23andMe's names follow) from the chip's MT positions alone:
    /// by haplogrep until November 2026, since then by `PhyloTree.chipName` (the same names). PhyloTree has not changed since
    /// 2016, so a name stays right; a new reading of the variants names it again.
    public var mtChip: MTHaplogroup?
    /// `mtChip`'s name when it is shown before the MTree's call, "K1c1>K1c1e2*": a sure call on that call's own path.
    /// Off the path (PhyloTree's U4d1 where YFull's MTree places the genome at U4d*) it shows only in the call's help.
    public var mtChipOnPath: String? {
        guard let chip = mtChip, chip.isClassified, chip.isSure, let call = mtYFull else { return nil }
        let name = chip.haplogroup
        return call.path.contains(name) || [name, name + "*"].contains(call.branch) ? name : nil
    }
    /// The rules the Y was read by, bumped when they change: 8 reads it on YFull's tree alone, a chip's too (24 December 2026); 7 sets aside the list's misleading markers and counts a site on 3
    /// reads or more on a Y read at depth (`YMarkerQuality`); 6 reads the chip's level off the deepest path; 5 names the chip by YFull's synonyms (Z92 for yleaf's S205); 4 places a Y read derived for part of a branch on its split
    /// part (PersonE's R-YP4649); 3 the chip reads the SNPs of its own older tree, any probe; 2 rsIDs only (it lost
    /// L1029, an i-probe); 1 every probe. A Y of older rules is found again, closed sessions' too (`retraceHaplogroups`).
    public var chipRule: Int?
    public static let currentChipRule = 8
    public var chipIsStale: Bool { (yChip != nil || yfull != nil) && chipRule != Self.currentChipRule }
    /// A Y call on a YFull tree older than `treeVersion` (nil: no tree to compare with).
    public func yIsOnOlderTree(_ treeVersion: String?) -> Bool {
        treeVersion != nil && yfull.map { $0.treeVersion != treeVersion } == true
    }
    /// A Y call to make again: on an older tree, by older rules, or made before the reads at each marker were kept.
    /// The one rule for the open session's page, the background recheck, and the list of kits to recheck.
    public func yIsStale(treeVersion: String?) -> Bool {
        yIsOnOlderTree(treeVersion) || chipIsStale || (yfull != nil && !hasPileup)
    }
    /// How a Y is read: from the file, or placed again from the reads the database kept (no file read).
    public enum YReading: Sendable, Equatable { case file, kept }
    /// How the Y would be read now, or nil when it needs nothing (on this tree and these rules, its reads kept) or nothing
    /// is here to read. The kept reads are enough with no file here, for a first call and Find Again (`force`) too (until
    /// 23 December 2026 both wanted the file, and an open kit with an empty folder could not be searched).
    public func yReading(treeVersion: String?, fileReadable: Bool, force: Bool = false) -> YReading? {
        let withoutFile: YReading? = hasPileup ? .kept : nil
        if force || yfull == nil { return fileReadable ? .file : withoutFile }
        guard yIsStale(treeVersion: treeVersion) else { return nil }
        // Only the rules changed: the kept reads place it. A new tree's SNPs want the file, when it is here.
        if !yIsOnOlderTree(treeVersion), hasPileup { return .kept }
        return fileReadable ? .file : withoutFile
    }
    /// The mitochondrion's variants are kept: it is placed on YFull's MTree from them, no file read.
    public var keepsMTVariants: Bool { mt?.polymorphisms.isEmpty == false }
    /// The build of the file the calls were read from (GenomeBuild's raw value), so the result says it when the file is gone.
    public var build: String?
    /// That build, known.
    public var genomeBuild: GenomeBuild? { build.flatMap(GenomeBuild.init(rawValue:)) }
    /// Bumped when the calls change: 2 fixed approximate branches hiding deeper ones (E-V13 read as E-L618); 3 adds the chip view;
    /// 4: files without an index get one, so a version-3 call that read only a few markers is found again.
    public var version: Int? = Self.currentVersion
    public static let currentVersion = 4
    /// The Y's derived and ancestral counts per YFull branch id (see YCalls): kept, so the Y is
    /// placed on a new YFull tree from the database when the file is gone.
    public var yStates: [String: [Int]]?
    /// The reads at every Y marker (`YPileup`): every Y rule and tree is applied again from these, no file read. Kept in the
    /// database as a row of their own, named `pileupRef` (the same reads of a BAM and its CRAM are one row); here only
    /// the reading a search has just made, which `save` puts there.
    public var yPileup: YPileup?
    public var pileupRef: String?
    /// The whole chrY of the file (`YPicture`): its row's name, and the picture just made, which `save` puts there.
    public var pictureRef: String?
    public var yPicture: YPicture?
    /// A T2T call filled in with a GRCh38 reading of the same kit (`HaplogroupFinder.mergedY`, 9 December 2026): that
    /// reading's row (`pileupRef` of the GRCh38 file's results) and the file's name. The kit's Y is then the merged call, and
    /// a new tree places it again from both rows, no file read.
    public var yFillRef: String?
    public var yFillFile: String?
    /// The GRCh38 reading's own call, alone (14 December 2026, the person's wish): the help says where the merged call and
    /// it part (`buildsNote`).
    public var yFillCall: YFullHaplogroup?
    /// The Y's reads are kept (in the database, or just made).
    public var hasPileup: Bool { yPileup != nil || pileupRef != nil }

    /// The kept picture of the whole chrY: the one just made, else the database's row by `pictureRef`.
    public func keptPicture(in vault: SessionVault? = FileResults.vault) -> YPicture? {
        if let yPicture { return yPicture }
        guard let pictureRef, let vault else { return nil }
        return YPicture.load(pictureRef, in: vault)
    }

    /// The kept reads: the ones just made, else the database's row by `pileupRef`.
    public func keptPileup(in vault: SessionVault? = FileResults.vault) -> YPileup? {
        if let yPileup { return yPileup }
        guard let pileupRef, let vault else { return nil }
        return YPileup.load(pileupRef, in: vault)
    }

    public init(yfull: YFullHaplogroup? = nil, mt: MTHaplogroup? = nil) {
        self.yfull = yfull
        self.mt = mt
    }

    // The record is JSON without the reads (a row of their own) and without `yStates` once the reads are kept (they say
    // the same, and 82% of it was the branch names, the same in every kit). Records from before keep both inside:
    // they are read as they were and moved out when saved (`SessionVault` schema 13 does it for all at once).
    private enum CodingKeys: String, CodingKey {
        case y, yfull, mt, mtYFull, mtVersion, chip, yChip, yfullChip, mtChip, chipRule, build, version, yStates, pileupRef, yPileup,
             yFillRef, yFillFile, pictureRef, yFillCall
    }

    private struct EarlierPileup: Codable { var build: String; var packed: Data }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // An earlier record with no YFull call keeps the name it had, until its Y is read again.
        yfull = try c.decodeIfPresent(YFullHaplogroup.self, forKey: .yfull) ?? c.decodeIfPresent(YFullHaplogroup.Earlier.self, forKey: .y)?.onYFull
        mt = try c.decodeIfPresent(MTHaplogroup.self, forKey: .mt)
        mtYFull = try c.decodeIfPresent(YFullMTHaplogroup.self, forKey: .mtYFull)
        mtVersion = try c.decodeIfPresent(Int.self, forKey: .mtVersion)
        chip = try c.decodeIfPresent(String.self, forKey: .chip)
        yChip = try c.decodeIfPresent(YChipLevel.self, forKey: .yChip)
        yfullChip = try c.decodeIfPresent(YFullHaplogroup.self, forKey: .yfullChip)
        mtChip = try c.decodeIfPresent(MTHaplogroup.self, forKey: .mtChip)
        chipRule = try c.decodeIfPresent(Int.self, forKey: .chipRule)
        build = try c.decodeIfPresent(String.self, forKey: .build)
        version = try c.decodeIfPresent(Int.self, forKey: .version)
        yStates = try c.decodeIfPresent([String: [Int]].self, forKey: .yStates)
        pileupRef = try c.decodeIfPresent(String.self, forKey: .pileupRef)
        yFillRef = try c.decodeIfPresent(String.self, forKey: .yFillRef)
        pictureRef = try c.decodeIfPresent(String.self, forKey: .pictureRef)
        yFillFile = try c.decodeIfPresent(String.self, forKey: .yFillFile)
        yFillCall = try c.decodeIfPresent(YFullHaplogroup.self, forKey: .yFillCall)
        if let earlier = try c.decodeIfPresent(EarlierPileup.self, forKey: .yPileup) {
            yPileup = YPileup(build: earlier.build, calls: YPileup.legacyCalls(earlier.packed))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(yfull, forKey: .yfull)
        try c.encodeIfPresent(mt, forKey: .mt)
        try c.encodeIfPresent(mtYFull, forKey: .mtYFull)
        try c.encodeIfPresent(mtVersion, forKey: .mtVersion)
        try c.encodeIfPresent(chip, forKey: .chip)
        try c.encodeIfPresent(yChip, forKey: .yChip)
        try c.encodeIfPresent(yfullChip, forKey: .yfullChip)
        try c.encodeIfPresent(mtChip, forKey: .mtChip)
        try c.encodeIfPresent(chipRule, forKey: .chipRule)
        try c.encodeIfPresent(build, forKey: .build)
        try c.encodeIfPresent(version, forKey: .version)
        if !hasPileup { try c.encodeIfPresent(yStates, forKey: .yStates) }
        try c.encodeIfPresent(pileupRef, forKey: .pileupRef)
        try c.encodeIfPresent(yFillRef, forKey: .yFillRef)
        try c.encodeIfPresent(pictureRef, forKey: .pictureRef)
        try c.encodeIfPresent(yFillFile, forKey: .yFillFile)
        try c.encodeIfPresent(yFillCall, forKey: .yFillCall)
    }

    /// Where the GRCh38 reading alone parts from the kit's merged T2T call, said for the help; nil when they agree or
    /// there was no GRCh38 reading. Above: GRCh38 read fewer of the branch's markers (a thinner file, its Y's gaps); another
    /// line: the two builds read the reads differently, worth a look at the markers where they part.
    public var buildsNote: String? {
        guard let merged = yfull, let alone = yFillCall, alone.branch != merged.branch else { return nil }
        let file = yFillFile ?? "the GRCh38 file"
        if merged.path.contains(alone.branch) {
            return "GRCh38 alone (\(file)) stops higher, at \(alone.branch): T2T reads markers below it that GRCh38 does not."
        }
        if alone.path.contains(merged.branch) {
            return "GRCh38 alone (\(file)) goes deeper, to \(alone.branch): its reads there are not on T2T's markers, or T2T reads them ancestral."
        }
        let shared = zip(merged.path, alone.path).prefix { $0 == $1 }.last.map { $0.0 } ?? "the root"
        return "GRCh38 alone (\(file)) reads \(alone.branch), another line below \(shared): the builds disagree; check the markers where they part."
    }

    /// Kept in the sessions database (FileResults), found again after a rename or a move.
    public static func cached(for file: URL) -> HaplogroupResults? {
        guard let data = FileResults.read("haplogroups", for: file) else { return nil }
        return usable(data)
    }

    /// Kept results still worth showing: the current version, or a version 3 whose reads are kept (a thin one came from a file
    /// read without its index).
    public static func usable(_ data: Data) -> HaplogroupResults? {
        guard let results = try? JSONDecoder().decode(HaplogroupResults.self, from: data) else { return nil }
        return results.version == currentVersion || (results.version == 3 && results.hasPileup) ? results : nil
    }

    public func save(for file: URL) {
        if let data = stored() { FileResults.write("haplogroups", data, for: file) }
    }

    /// The record as the database keeps it: the reads just made go into their own row and the record names it.
    func stored(in vault: SessionVault? = FileResults.vault) -> Data? {
        var record = self
        if let reads = yPileup, let vault, let name = try? reads.store(in: vault) {
            record.pileupRef = name
            record.yPileup = nil
        }
        if let picture = yPicture, let vault, let name = try? picture.store(in: vault) {
            record.pictureRef = name
            record.yPicture = nil
        }
        return try? JSONEncoder().encode(record)
    }

    /// A Y search's calls taken in (from the file or the kept reads): the chip's level stays once made by the current
    /// rules, only the deeper call follows new trees; the reads are kept when the search read them.
    public mutating func take(_ calls: HaplogroupFinder.YCalls) {
        if yChip == nil || chipIsStale { yChip = calls.chip }
        chipRule = Self.currentChipRule
        yfull = calls.yfull
        yfullChip = calls.yfullChip
        // With the reads kept, the counts per branch say nothing they don't, and held about 3 MB a kit in memory
        // (30,000 branch names and pairs; 9 December 2026): only a search without its reads keeps them.
        yStates = calls.pileup == nil ? calls.states : nil
        if let pileup = calls.pileup { yPileup = pileup; pileupRef = nil }
        if let picture = calls.picture { yPicture = picture; pictureRef = nil }
    }

    /// Another result's Y (a search that ended while the mtDNA's ran), or its mitochondrion: each kind's own fields.
    public mutating func takeY(from other: HaplogroupResults) {
        (yChip, chipRule, yfull, yfullChip, yStates, yPileup, pileupRef) =
            (other.yChip, other.chipRule, other.yfull, other.yfullChip, other.yStates, other.yPileup, other.pileupRef)
        (yFillRef, yFillFile, yFillCall) = (other.yFillRef, other.yFillFile, other.yFillCall)
        (yPicture, pictureRef) = (other.yPicture, other.pictureRef)
        build = build ?? other.build
        chip = other.chip ?? chip
    }

    public mutating func takeMT(from other: HaplogroupResults) {
        (mt, mtChip, mtYFull, mtVersion) = (other.mt, other.mtChip, other.mtYFull, other.mtVersion)
        build = build ?? other.build
        chip = other.chip ?? chip
    }

    /// A gone file's results, by its name and the path it had (`SessionVault.fileResult(_:named:path:)`: another kit's gone
    /// file may have had the same name).
    public static func kept(named name: String, path: String?, in vault: SessionVault? = FileResults.vault) -> HaplogroupResults? {
        (try? vault?.fileResult("haplogroups", named: name, path: path)).flatMap(usable)
    }

    /// Kept back into the row `kept(named:path:)` reads, never that of a file of the same name still on a disk.
    public func save(named name: String, path: String?, in vault: SessionVault? = FileResults.vault) {
        if let data = stored(in: vault) { try? vault?.replaceFileResult("haplogroups", data, named: name, path: path) }
    }
}

public enum HaplogroupFinder {
    /// Y searches take turns, app-wide: each holds YFull's tree and markers (about 120 MB) while samtools reads chrY, and
    /// six kits opened one after another ran six at once (9 December 2026).
    public static let yTurns = TurnGate()

    public enum Failure: Error, LocalizedError {
        case noIndex(String), needsReference(String), noChromosome(String), notOnMTree, missingData(String), tool(String)
        public var errorDescription: String? {
            switch self {
            case .noIndex(let name): "\(name) has no index (.bai or .crai). Index it first."
            case .needsReference(let what): "\(what) needs the file’s reference FASTA in the Reference Genome folder."
            case .noChromosome(let name): "The file has no \(name) chromosome."
            case .notOnMTree: "The mitochondrion’s variants found no branch on YFull’s MTree."
            case .missingData(let name): "The haplogroup data isn’t bundled (\(name)). Run scripts/bundle_haplogroups.sh, then build again."
            case .tool(let message): message
            }
        }
    }

    /// Contig names and lengths from the header.
    static func contigs(_ file: URL, samtools: URL, environment: [String: String]) -> [(name: String, length: Int)] {
        SAMHeaderParser.contigs(ForensicsReader.output(samtools, ["view", "-H", file.path], environment: environment, limit: 32 << 20).text)
            .map { ($0.name, $0.length) }
    }

    /// An index of the file next to it, in any name samtools reads (`AlignmentFileStatus.indexes(beside:)`): x.bai beside
    /// x.cram is x.bam's, and samtools finds no index then. Any other file (a genome VCF): x.csi.
    public static func hasIndex(_ file: URL) -> Bool {
        ["bam", "cram"].contains(file.pathExtension.lowercased()) ? indexBeside(file) != nil
            : FileManager.default.fileExists(atPath: file.path + ".csi")
    }

    /// FNV-1a of a path: the same on every launch (String.hashValue is not).
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash, radix: 36)
    }

    /// Where GenACGT keeps indexes it made for files without one (the lab's folder is never written to).
    public static var indexCache: URL {
        URL.cachesDirectory.appending(path: "com.genacgt.app/indexes", directoryHint: .isDirectory)
    }

    /// The path to give samtools and bcftools: the file itself when it has an index next to it; otherwise
    /// "file##idx##cache.bai" with an index GenACGT builds once in its cache (seconds for a Y/MT BAM, minutes for a genome).
    /// The cached index is rebuilt when the file changes (its size and date are in the index's name).
    public static func indexedPath(_ file: URL, samtools: URL, environment: [String: String]) throws -> String {
        if hasIndex(file) { return file.path }
        let values = try? file.resourceValues(forKeys: [.fileSizeKey])
        let index = cachedIndexURL(for: file)
        // A whole genome is indexed by a run the person sees (x.bam.bai next to it); only small files here, quietly.
        // The database may hold it from an earlier time (the cache was cleared, or the file came back from cold storage).
        if !FileManager.default.fileExists(atPath: index.path) { restoreIndex(for: file, to: index) }
        if !FileManager.default.fileExists(atPath: index.path), (values?.fileSize ?? 0) > 2_000_000_000 {
            throw Failure.noIndex(file.lastPathComponent)
        }
        if !FileManager.default.fileExists(atPath: index.path) {
            try FileManager.default.createDirectory(at: indexCache, withIntermediateDirectories: true)
            // Its own name: the Y and the mtDNA of one file are searched at once, and both may find no index.
            let part = index.path + ".\(UUID().uuidString.prefix(8)).part"
            defer { try? FileManager.default.removeItem(atPath: part) }
            let made = ForensicsReader.output(samtools, ["index", "-@", "4", "-o", part, file.path], environment: environment, limit: 1 << 20)
            guard made.status == 0 else {
                // The tool's last whole line, not a cut of its text: a cut mid-line left "] Read block…" fragments (2 December 2026).
                let last = made.text.split(whereSeparator: \.isNewline).last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
                throw Failure.tool("samtools could not index \(file.lastPathComponent) (is it sorted by position?)" + (last.isEmpty ? "" : ": \(last)"))
            }
            do { try FileManager.default.moveItem(atPath: part, toPath: index.path) } catch {
                // The other search put the same index there first.
                guard FileManager.default.fileExists(atPath: index.path) else { throw error }
            }
        }
        keepIndex(index, for: file)
        return file.path + "##idx##" + index.path
    }

    /// `yBases`: chrY of the build's genome when the file is read with no `reference`, so its picture keeps only what differs.
    @concurrent
    public static func findY(_ file: URL, build: GenomeBuild, reference: URL?, samtools: URL, environment: [String: String],
                             data: URL, yfull: YFullData? = nil, chip: ChipPanel? = nil, yBases: YReferenceBases? = nil) async throws -> YCalls {
        var picture: YPicture?
        var calls = try callY(build: build, data: data, yfull: yfull, chip: chip) { positions in
            let whole = try pileupYWhole(file, positions: positions, build: build, reference: reference, samtools: samtools, environment: environment,
                                         yBases: yBases)
            picture = whole.picture
            return whole.calls
        }
        calls.picture = picture
        return calls
    }

    /// The same calls from a pileup the database kept (`YPileup`): a new tree or new rules place the Y with no file.
    /// Markers the kept pileup never read (an SNP a newer tree added) read as unread, unless the picture has them.
    ///
    /// With the kept picture of the whole chrY (`YPicture`), a marker the kept reads never asked about (a SNP a newer tree
    /// added) is read from it: where the file differed from the reference as it was read, else the reference's base (from
    /// `reference`, the build's chrY) over the depth band it was covered in. Without a reference only the differing ones.
    @concurrent
    public static func replayY(_ kept: YPileup, picture: YPicture? = nil, reference: (@Sendable (Int) -> Character?)? = nil,
                               data: URL, yfull: YFullData? = nil, chip: ChipPanel? = nil) async throws -> YCalls {
        guard let build = GenomeBuild(rawValue: kept.build) else { throw Failure.tool("The kept Y reads name no build.") }
        let known = kept.calls
        let opened = picture?.build == kept.build ? picture?.opened() : nil
        return try callY(build: build, data: data, yfull: yfull, chip: chip) { positions in
            fillFromPicture(known, positions: positions, picture: opened, reference: reference)
        }
    }

    /// The kept reads, and for each wanted position they lack, the picture's.
    static func fillFromPicture(_ known: [Int: PileupCall], positions: [Int], picture: YPicture.Opened?,
                                reference: (@Sendable (Int) -> Character?)?) -> [Int: PileupCall] {
        guard let picture else { return known }
        var calls = known
        for position in positions where calls[position] == nil {
            if let call = picture.call(at: position, reference: reference?(position)) { calls[position] = call }
        }
        return calls
    }

    /// A kit's Y from two of its readings, T2T the main one (9 December 2026, the person's rule): every marker T2T read stays
    /// T2T's; one it did not read (no file of the kit covered it there, a cut, a thin part) takes GRCh38's reads, lifted onto
    /// T2T with the chain (the bases turned over where the chain runs backwards). The call is then made on T2T as from a file.
    public static func mergedY(t2t: YPileup, grch38: YPileup, data: URL, yfull: YFullData? = nil, chip: ChipPanel? = nil) async throws -> YCalls {
        guard t2t.build == GenomeBuild.t2t.rawValue, grch38.build == GenomeBuild.grch38.rawValue else {
            throw Failure.tool("A merged Y needs a T2T and a GRCh38 reading.")
        }
        guard let chain = ChainFile.load(data.appending(path: "grch38-chm13v2.chain.gz"), only: ["Y"]) else {
            throw Failure.missingData("GRCh38 to T2T chain")
        }
        let merged = mergeY(main: t2t.calls, fill: grch38.calls, chain: chain).calls
        return try callY(build: .t2t, data: data, yfull: yfull, chip: chip) { _ in merged }
    }

    /// T2T's calls with GRCh38's at the positions T2T has no read at; filled: how many came from GRCh38.
    static func mergeY(main: [Int: PileupCall], fill: [Int: PileupCall], chain: ChainFile) -> (calls: [Int: PileupCall], filled: Int) {
        var merged = main, filled = 0
        for (position, call) in fill where call.counts.reduce(0, +) > 0 {
            guard let lifted = chain.lift(chrom: "chrY", position: position), BuildDetector.canonical(lifted.chrom) == "Y" else { continue }
            if let there = merged[lifted.position], there.counts.reduce(0, +) > 0 { continue }
            var moved = call
            // A, C, G, T read on the other strand are T, G, C, A.
            if lifted.reverse, call.counts.count >= 4 { moved.counts = [call.counts[3], call.counts[2], call.counts[1], call.counts[0]] }
            merged[lifted.position] = moved
            filled += 1
        }
        return (merged, filled)
    }

    /// The Y contig of a file and its pileup at the given positions (chrY only, so seconds to minutes even on a 30x CRAM).
    /// -A counts orphan reads, -Q 20 base quality.
    static func pileupY(_ file: URL, positions: [Int], reference: URL?, samtools: URL, environment: [String: String]) throws -> [Int: PileupCall] {
        let indexed = try indexedPath(file, samtools: samtools, environment: environment)
        let isCRAM = file.isCRAM
        if isCRAM, reference == nil { throw Failure.needsReference("Reading a CRAM") }
        guard let y = contigs(file, samtools: samtools, environment: environment).first(where: { BuildDetector.canonical($0.name) == "Y" })?.name else {
            throw Failure.noChromosome("Y")
        }
        let list = FileManager.default.temporaryDirectory.appending(path: "genacgt-ypos-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: list) }
        try Set(positions).sorted().map { "\(y)\t\($0)" }.joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)
        let ref = reference.map { ["-f", $0.path] } ?? []
        var calls: [Int: PileupCall] = [:]
        let status = ForensicsReader.forEachLine(samtools, ["mpileup", "-A", "-q", "1", "-Q", "20", "-r", y, "-l", list.path] + ref + [indexed],
                                                 environment: environment, bytes: 1 << 30) {
            guard let entry = YPicture.parse($0) else { return }
            calls[entry.position] = entry.call
        }
        // The tool's own words are in Activity (`ToolLog`).
        guard status == 0 else { throw Failure.tool("samtools mpileup stopped (status \(status)); its words are in Window › Activity.") }
        return calls
    }

    /// The Y contig read whole, once: the reads at the given positions (what `pileupY` gives) and the picture of the whole
    /// contig (`YPicture`), so the SNPs of a tree not yet made are placed with no file.
    static func pileupYWhole(_ file: URL, positions: [Int], build: GenomeBuild, reference: URL?, samtools: URL,
                             environment: [String: String], yBases: YReferenceBases? = nil) throws -> (calls: [Int: PileupCall], picture: YPicture) {
        let indexed = try indexedPath(file, samtools: samtools, environment: environment)
        if file.isCRAM, reference == nil { throw Failure.needsReference("Reading a CRAM") }
        guard let y = contigs(file, samtools: samtools, environment: environment).first(where: { BuildDetector.canonical($0.name) == "Y" })?.name else {
            throw Failure.noChromosome("Y")
        }
        let wanted = Set(positions)
        let ref = reference.map { ["-f", $0.path] } ?? []
        var calls: [Int: PileupCall] = [:]
        var builder = YPicture.Builder(bases: yBases)
        let status = ForensicsReader.forEachLine(samtools, ["mpileup", "-A", "-q", "1", "-Q", "20", "-r", y] + ref + [indexed],
                                                 environment: environment) { line in
            guard let entry = YPicture.parse(line) else { return }
            builder.add(position: entry.position, ref: entry.ref, depth: entry.call.depth, counts: entry.call.counts)
            if wanted.contains(entry.position) { calls[entry.position] = entry.call }
        }
        guard status == 0 else { throw Failure.tool("samtools mpileup stopped (status \(status)); its words are in Window › Activity.") }
        return (calls, builder.finish(build: build.rawValue))
    }

    /// rCRS's MD5 (NC_012920.1, 16,569 bases, upper case), as a header's @SQ M5 gives it.
    public static let rCRSMD5 = "c68f52674c9fb33aef52dcf399755519"

    /// Whether a file's mitochondrion is rCRS, so the bundled rCRS can stand for its genome: by its @SQ M5 when the header
    /// has one, else by its length on GRCh37 or GRCh38 (hs37d5's MT and GRCh38's chrM are rCRS; hg19's chrM is Yoruba's,
    /// 16,571, and T2T's is CHM13's own).
    public static func mitochondrionIsRCRS(length: Int, md5: String?, build: GenomeBuild?, rcrsLength: Int = 16_569) -> Bool {
        if let md5 { return md5.lowercased() == rCRSMD5 }
        return length == rcrsLength && (build == .grch37 || build == .grch38)
    }

    /// The mitochondrion's variants: bcftools reads chrM against the file's reference, the majority allele at each site makes
    /// the sample's mitochondrion, which is aligned to rCRS (so CHM13's rotated chrM and hg19's Yoruba both work). The
    /// variants are the call; YFull's MTree names them (`MTNamer`, the caller's: it holds the newest tree).
    @concurrent
    public static func findMT(_ file: URL, reference: URL?, samtools: URL, bcftools: URL, environment: [String: String],
                              data: URL) async throws -> MTHaplogroup {
        let indexed = try indexedPath(file, samtools: samtools, environment: environment)
        let header = SAMHeaderParser.forensics(header: ForensicsReader.output(samtools, ["view", "-H", file.path], environment: environment,
                                                                              limit: 32 << 20).text)
        guard let mt = header.contigs.first(where: { BuildDetector.canonical($0.name) == "MT" }) else {
            throw Failure.noChromosome("mitochondrial")
        }
        guard let rcrsText = try? String(contentsOf: data.appending(path: "rCRS.fa"), encoding: .utf8) else { throw Failure.missingData("rCRS.fa") }
        let work = FileManager.default.temporaryDirectory.appending(path: "genacgt-mt-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        // No genome here: a BAM whose mitochondrion is rCRS (GRCh37's MT, GRCh38's chrM) is read against the bundled rCRS
        // under the file's own contig name, so its mtDNA needs no 3 GB download (9 December 2026). A CRAM decodes only with
        // its genome, and T2T's and hg19's chrM are other sequences: they still wait for theirs.
        let reference: URL? = try reference ?? {
            let rcrs = MTAlignment.sequence(fasta: rcrsText)
            guard !file.isCRAM, mitochondrionIsRCRS(length: mt.length, md5: header.contigMD5[mt.name], build: header.identity.build,
                                                    rcrsLength: rcrs.count) else { return nil }
            let fasta = work.appending(path: "rCRS-as-\(mt.name).fa")
            try ">\(mt.name)\n\(rcrs)\n".write(to: fasta, atomically: true, encoding: .utf8)
            guard ForensicsReader.output(samtools, ["faidx", fasta.path], environment: environment, limit: 1 << 20).status == 0 else { return nil }
            return fasta
        }()
        guard let reference else { throw Failure.needsReference("Calling the mitochondrion") }
        let bcf = work.appending(path: "chrM.bcf"), vcf = work.appending(path: "chrM.vcf.gz")
        let consensus = work.appending(path: "chrM.fa")
        // WGS Extract's settings: -B no BAQ, -C 50 caps mismatching reads. Indels are kept for the consensus.
        // Every read (-d 10000): the default 250 keeps the first reads only, which at a genome's 2000x on chrM tips a site
        // (T310C read 82 T to 155 C, then lost to a minor insertion); -q 20 -Q 20 leave out NUMT reads and poor bases.
        let pile = ForensicsReader.output(bcftools, ["mpileup", "-B", "-C", "50", "-d", "10000", "-q", "20", "-Q", "20", "-a", "FORMAT/AD",
                                                     "-r", mt.name, "-f", reference.path, "-Ob", "-o", bcf.path, indexed],
                                          environment: environment, limit: 16 << 20)
        guard pile.status == 0 else { throw Failure.tool("bcftools mpileup stopped: \(pile.text.suffix(200))") }
        // The majority allele at each site (not bcftools call: see majorityVCF).
        let sites = ForensicsReader.output(bcftools, ["view", "-H", bcf.path], environment: environment, limit: 64 << 20)
        guard sites.status == 0 else { throw Failure.tool("bcftools view stopped: \(sites.text.suffix(200))") }
        let plain = work.appending(path: "chrM.vcf")
        try MTAlignment.majorityVCF(pileup: sites.text, contig: mt.name, length: mt.length).write(to: plain, atomically: true, encoding: .utf8)
        let call = ForensicsReader.output(bcftools, ["view", "-Oz", "-o", vcf.path, plain.path], environment: environment, limit: 16 << 20)
        guard call.status == 0 else { throw Failure.tool("bcftools view stopped: \(call.text.suffix(200))") }
        _ = ForensicsReader.output(bcftools, ["index", "-f", vcf.path], environment: environment, limit: 1 << 20)
        let region = ForensicsReader.output(samtools, ["faidx", reference.path, mt.name], environment: environment, limit: 1 << 20)
        guard region.status == 0 else { throw Failure.tool("samtools faidx could not read \(mt.name) from \(reference.lastPathComponent).") }
        try region.text.write(to: work.appending(path: "ref.fa"), atomically: true, encoding: .utf8)
        // Positions read by fewer reads than a call needs are N in the sample, not the reference's base: on rCRS that base
        // would read as the ancestral state against a branch, on hg19's or T2T's chrM as a false variant.
        let mask = work.appending(path: "thin.bed")
        let thin = MTAlignment.thinRegions(pileup: sites.text, contig: mt.name, length: mt.length)
        try thin.write(to: mask, atomically: true, encoding: .utf8)
        let masking = thin.isEmpty ? [] : ["-m", mask.path]
        let made = ForensicsReader.output(bcftools, ["consensus", "-f", work.appending(path: "ref.fa").path] + masking + ["-o", consensus.path, vcf.path],
                                          environment: environment, limit: 1 << 20)
        guard made.status == 0, let sample = try? String(contentsOf: consensus, encoding: .utf8) else {
            throw Failure.tool("bcftools consensus stopped: \(made.text.suffix(200))")
        }
        guard let aligned = MTAlignment.aligned(sample: MTAlignment.sequence(fasta: sample), rcrs: MTAlignment.sequence(fasta: rcrsText)) else {
            throw Failure.tool("The mitochondrion of \(file.lastPathComponent) doesn’t line up with rCRS.")
        }
        var named = MTHaplogroup(haplogroup: "", quality: 0, variants: aligned.variants.count, polymorphisms: aligned.variants)
        named.unread = aligned.unread
        return named
    }
}
