import Foundation

// Y and mtDNA haplogroups of a BAM or CRAM.
// Y: a Swift port of yleaf 2.2 (Erasmus MC, GPL-3, as WGS Extract ships it): read the ~65,000 ISOGG
// markers on chrY, call each ancestral or derived, then walk the tree to the deepest supported branch.
// T2T files use the hg38 markers lifted with the GRCh38 -> CHM13 v2 chain.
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
                moved.ancestral = YMarkerFile.complement(marker.ancestral)
                moved.derived = YMarkerFile.complement(marker.derived)
            }
            return moved
        }
    }
}

/// One ISOGG Y-SNP from a yleaf position file.
public struct YMarker: Sendable, Equatable, LiftableYSNP {
    public var name: String
    /// YCC long name, e.g. R1b1a1a2a1a2c1a1a1a1a1; "~" marks an approximate placement.
    public var haplogroup: String
    public var position: Int
    public var ancestral: Character
    public var derived: Character
    public var liftIdentity: String { name }
}

public enum YMarkerFile {
    /// yleaf columns: chr, marker, haplogroup, position, mutation, ancestral, derived. The first marker at a position wins.
    public static func parse(_ text: String) -> [YMarker] {
        var seen = Set<Int>()
        var markers: [YMarker] = []
        // yleaf's files have Windows line ends; "\r\n" is one Character, so split on any newline.
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 7, let position = Int(f[3]), let anc = f[5].first, let der = f[6].first,
                  seen.insert(position).inserted else { continue }
            markers.append(YMarker(name: String(f[1]), haplogroup: String(f[2]), position: position,
                                   ancestral: Character(anc.uppercased()), derived: Character(der.uppercased())))
        }
        return markers
    }

    static func complement(_ base: Character) -> Character {
        switch base { case "A": "T"; case "T": "A"; case "C": "G"; case "G": "C"; default: base }
    }
}

/// Base counts at one position, from `samtools mpileup`.
public struct PileupCall: Sendable, Equatable {
    public var depth: Int
    /// A, C, G, T.
    public var counts: [Int]
    /// Reads that show A, C, G, or T here: the reads a call stands on (`depth` counts deletions and N too).
    public var informative: Int { counts.reduce(0, +) }

    /// The base most reads carry and its share of every read over the position: deletions (`*`) count against it, so
    /// 9 deletions and one A is A at 10%, not 100% (Valery Metov's review, 14 December 2026).
    public var called: (base: Character, share: Double)? {
        let total = counts.reduce(0, +)
        guard total > 0, let best = counts.indices.max(by: { counts[$0] < counts[$1] }) else { return nil }
        return (Array("ACGT")[best], Double(counts[best]) / Double(max(total, depth)))
    }
}

public enum Pileup {
    /// chr, pos, ref, depth, bases, qualities. "." and "," are the reference base; indels and read marks are skipped.
    public static func parse(_ text: String) -> [Int: PileupCall] {
        var calls: [Int: PileupCall] = [:]
        for line in text.split(whereSeparator: \.isNewline) { add(line, to: &calls) }
        return calls
    }

    /// One pileup line into the calls, as samtools writes it: the Y markers' pileup is read a line at a time, never held
    /// whole (6 December 2026: held as text, it took the app to 613 MB for a minute and a half on a 50x BAM).
    public static func add(_ line: Substring, to calls: inout [Int: PileupCall]) {
        let f = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard f.count >= 5, let position = Int(f[1]), let depth = Int(f[3]) else { return }
        let ref = f[2].uppercased().first ?? "N"
        calls[position] = PileupCall(depth: depth, counts: counts(Substring(f[4]), ref: ref))
    }

    static func counts(_ bases: Substring, ref: Character) -> [Int] {
        var counts = [0, 0, 0, 0]
        func add(_ c: Character) {
            switch c { case "A": counts[0] += 1; case "C": counts[1] += 1; case "G": counts[2] += 1; case "T": counts[3] += 1; default: break }
        }
        var i = bases.startIndex
        while i < bases.endIndex {
            let c = bases[i]
            switch c {
            case "^":
                i = bases.index(after: i)   // the mapping quality that follows
            case "+", "-":
                var j = bases.index(after: i), length = 0
                while j < bases.endIndex, let digit = bases[j].wholeNumberValue { length = length * 10 + digit; j = bases.index(after: j) }
                i = bases.index(j, offsetBy: length - 1, limitedBy: bases.endIndex) ?? bases.endIndex
            case ".", ",":
                add(ref)
            default:
                add(Character(c.uppercased()))
            }
            if i < bases.endIndex { i = bases.index(after: i) }
        }
        return counts
    }
}

/// yleaf's tables: branches that sit between clades, and per clade the states its intermediates must show.
public struct YTables: Sendable {
    public var intermediates: Set<String>
    public var branches: [String: [(haplogroup: String, state: String)]]

    public init(intermediates: Set<String>, branches: [String: [(haplogroup: String, state: String)]]) {
        self.intermediates = intermediates
        self.branches = branches
    }

    /// Intermediates.txt and <clade>_int.txt from yleaf's Hg_Prediction_tables.
    public static func load(_ folder: URL) -> YTables? {
        guard let text = try? String(contentsOf: folder.appending(path: "Intermediates.txt"), encoding: .utf8) else { return nil }
        let intermediates = Set(text.split(whereSeparator: \.isNewline).compactMap { $0.split(separator: "\t").first.map(String.init) })
        var branches: [String: [(String, String)]] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasSuffix("_int.txt") {
            let clade = String(file.lastPathComponent.dropLast("_int.txt".count))
            let rows = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).compactMap { line -> (String, String)? in
                let f = line.split(separator: "\t")
                return f.count >= 2 ? (String(f[0]), String(f[1])) : nil
            }
            branches[clade] = rows
        }
        return YTables(intermediates: intermediates, branches: branches)
    }
}

/// A Y haplogroup call.
extension YHaplogroup {
    /// A chip's call kept on the path of the deepest one: a chip's few Y SNPs can tip it into a sister branch (tellmeGen's
    /// R-FGC10329, R1a1a1b1a2b3a3h, where the file reads R-S3366, R1a1a1b1a2b3a3a2~). Then the chip level is where the two
    /// paths part, raised to the nearest branch with an SNP of its own placed for sure (R1a1a1b1a2b3a3 has only S3359, an
    /// approximate placement: R1a1a1b1a2b3a, R-CTS3402).
    public static func chipLevel(_ chip: YHaplogroup, onPathOf deepest: YHaplogroup?, markers: [YMarker]) -> YHaplogroup {
        let a = chip.haplogroup.trimmingCharacters(in: CharacterSet(charactersIn: "~*"))
        let b = deepest?.haplogroup.trimmingCharacters(in: CharacterSet(charactersIn: "~*")) ?? a
        guard !a.isEmpty else { return chip }
        // Only SNPs placed for sure: an approximate one (S3359's "~" on R1a1a1b1a2b3a3) names no branch for a chip.
        let named = Dictionary(markers.filter { !$0.haplogroup.contains("~") }.map { ($0.haplogroup, $0.name) }, uniquingKeysWith: { first, _ in first })
        // On the path and named by a sure SNP: as it is.
        if b.hasPrefix(a), named[a] != nil || markers.isEmpty { return chip }
        var shared = b.hasPrefix(a) ? a : String(zip(a, b).prefix { $0 == $1 }.map(\.0))
        while !shared.isEmpty, named[shared] == nil { shared.removeLast() }
        guard let snp = named[shared], let letter = shared.first else { return chip }
        var level = chip
        level.haplogroup = shared
        level.short = "\(letter)-\(snp)"
        level.notBelow = []
        level.deepest = shared
        return level
    }
}

extension YHaplogroup {
    /// A chip reports Y on its maker's tree, ISOGG's of about 2016: SNPs of the older series (M, P, L, Z, CTS, S, F…), not
    /// those named later by YFull (YP, Y), Full Genomes (FGC), FTDNA's Big Y (BY, FT…), though 23andMe v5 probes some of
    /// them. PersonC's chip reads R-Z92, not R-YP569; tellmeGen's R-CTS3402, not R-FGC10329; PersonE's R-L1029 (an i-probe).
    public static func isOnChipTree(_ marker: String) -> Bool {
        let letters = String(marker.prefix { $0.isLetter })
        return !["YP", "Y", "FGC", "BY", "FT", "FTA", "FTB", "FTC", "FTD", "FTE", "FTF", "FTG", "FTH", "FTT"].contains(letters)
    }

    /// The chip's level on the deepest call's path: the deepest branch on it with an SNP of the chip's own tree among
    /// 23andMe v5's probes (any of the branch's synonyms: R-BY1823 holds PF6584, rs747035064). Read off the path, not
    /// off the file's reads at the chip's probes: a chip reads every probe, a 0.9x genome few (PersonJ's R-Z145 stood
    /// on one read). PersonC R-Z92, PersonE R-L1029, tellmeGen R-CTS3402.
    public static func chipOnPath(_ path: [String], tree: YFullTree, onChip: Set<String>) -> YHaplogroup? {
        let index = Dictionary(tree.nodes.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let branch = path.last(where: { id in
            index[id].map { tree.nodes[$0].groups.contains { group in group.contains { onChip.contains($0) && isOnChipTree($0) } } } ?? false
        }) else { return nil }
        return YHaplogroup(haplogroup: branch, short: branch, notBelow: [], quality: 1, deepest: branch, calledMarkers: 0, derivedMarkers: 0)
    }
}

public struct YHaplogroup: Sendable, Equatable, Codable {
    /// YCC long name: R1b1a1a2a1a2c1a1a1a1a1.
    public var haplogroup: String
    /// Short name as genealogists write it: R-Z2103 (first defining marker).
    public var short: String
    /// Deeper branches tested ancestral: *(xL277, Z2105).
    public var notBelow: [String]
    /// yleaf QC: QC-1 × QC-2 × QC-3; below 0.7 the call is uncertain.
    public var quality: Double
    public var isConfident: Bool { quality >= 0.7 }
    /// The deepest branch any approximate (~) placement reached: often the real terminal branch.
    public var deepest: String
    /// Markers with a clear ancestral or derived call.
    public var calledMarkers: Int
    public var derivedMarkers: Int

    public init(haplogroup: String, short: String, notBelow: [String], quality: Double, deepest: String, calledMarkers: Int, derivedMarkers: Int) {
        self.haplogroup = haplogroup
        self.short = short
        self.notBelow = notBelow
        self.quality = quality
        self.deepest = deepest
        self.calledMarkers = calledMarkers
        self.derivedMarkers = derivedMarkers
    }
}

/// The short name genealogists use: the clade letter and one defining SNP.
public enum YNaming {
    /// Well-known clades whose usual SNP isn't in yleaf's list (an equivalent is): ISOGG names.
    static let known: [String: String] = [
        "E1b1b1": "M35", "E1b1b1a1b1a": "V13", "R1b1a1b1a1a1": "U106", "R1a1a1b2": "Z93",
    ]

    /// Older, shorter names first, the way ISOGG and YFull pick a branch's label: M, P, V, L, U, Page, Z, CTS, PF, FGC, Y, BY, FT …
    public static func preferred(_ markers: [String], haplogroup: String) -> String? {
        if let name = known[haplogroup] { return name }
        let order = ["M", "P", "V", "L", "U", "Page", "Z", "S", "CTS", "PF", "F", "FGC", "Y", "BY", "FT", "A", "B", "Z"]
        func rank(_ marker: String) -> (Int, Int, Int, String) {
            let letters = String(marker.prefix { $0.isLetter })
            let number = Int(marker.drop { $0.isLetter }.prefix { $0.isNumber }) ?? .max
            return (order.firstIndex(of: letters) ?? order.count, number, marker.count, marker)
        }
        return markers.min { rank($0) < rank($1) }
    }
}

public enum YPredictor {
    public struct Call: Sendable, Equatable {
        public var marker: String
        public var haplogroup: String
        /// "A" ancestral or "D" derived.
        public var state: Character
    }

    /// yleaf's calls: at least `minReads` reads, `majority` of them agreeing, and the base is the marker's
    /// ancestral or derived allele (anything else is discordant and left out).
    public static func calls(markers: [YMarker], pileup: [Int: PileupCall], minReads: Int = 1, majority: Double = 0.9) -> [Call] {
        markers.compactMap { marker in
            guard let call = pileup[marker.position], call.informative >= minReads, let (base, share) = call.called else { return nil }
            // yleaf rounds the share to one decimal of a percent, then truncates.
            guard Double(Int((share * 1000).rounded()) / 10) >= majority * 100 - 1e-9 else { return nil }
            if base == marker.ancestral { return Call(marker: marker.name, haplogroup: marker.haplogroup, state: "A") }
            if base == marker.derived { return Call(marker: marker.name, haplogroup: marker.haplogroup, state: "D") }
            return nil
        }
    }

    static func round3(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }

    /// predict_haplogroup.py, step for step.
    public static func predict(_ input: [Call], tables: YTables) -> YHaplogroup? {
        let all = input.enumerated().sorted { ($0.element.haplogroup, $0.offset) < ($1.element.haplogroup, $1.offset) }.map(\.element)
        let trimmed = all.map { call -> Call in var c = call; c.haplogroup = call.haplogroup.replacingOccurrences(of: "~", with: ""); return c }
        let derived = all.filter { $0.state == "D" }
        let outside = derived.filter { !tables.intermediates.contains($0.haplogroup) }
        // The clade: the first letter most derived markers share (ties: alphabetical, as Python's max does).
        var letters: [Character: Int] = [:]
        var order: [Character] = []
        for call in outside { if let l = call.haplogroup.first { if letters[l] == nil { order.append(l) }; letters[l, default: 0] += 1 } }
        var clade: Character?
        for l in order where clade == nil || letters[l]! > letters[clade!]! { clade = l }
        guard let clade else { return nil }
        let root = String(clade)

        // QC-1: the clade's intermediate branches show the states they should.
        var correct = 0, total = 0
        for (haplogroup, state) in tables.branches[root] ?? [] {
            let rows = trimmed.filter { $0.haplogroup == haplogroup }
            guard !rows.isEmpty else { continue }
            correct += state.contains("/") ? rows.count : rows.filter { String($0.state) == state }.count
            total += rows.count
        }
        let qc1 = total == 0 ? 0 : round3(Double(correct) / Double(total))

        let trimmedOutside = trimmed.filter { !tables.intermediates.contains($0.haplogroup) }
        let candidates = Set(outside.filter { $0.haplogroup.hasPrefix(root) }.map(\.haplogroup))
        let threshold = 0.7
        var scores: [String: (qc2: Double, qc3: Double)] = [:]
        for candidate in candidates.sorted() {
            let rows = all.filter { $0.haplogroup == candidate }
            let ancestral = rows.filter { $0.state == "A" }.count
            let qc2 = rows.isEmpty ? 0 : round3(Double(rows.count - ancestral) / Double(rows.count))
            guard qc2 >= threshold else { continue }
            scores[candidate] = (qc2, qcThree(trimmedOutside, candidate: candidate, root: root))
        }
        guard !scores.isEmpty else { return nil }
        if root == "A" {
            let key = scores.keys.max()!
            scores[key]!.qc3 = 1
        } else {
            for (key, score) in scores where (score.qc2 < threshold || score.qc3 < threshold) && key.count > 1 { scores[key] = nil }
        }
        // Deepest first. yleaf sorts the raw names, and "~" sorts after every letter, so an approximate
        // "E1b1b1a1b1~" came before the deeper "E1b1b1a1b1a" (E-V13) and stopped the walk one branch short.
        // Here the names are compared without "~"; an exact branch comes before its approximate twin.
        func strip(_ name: String) -> String { name.replacingOccurrences(of: "~", with: "") }
        let keys = scores.keys.sorted { a, b in
            strip(a) != strip(b) ? strip(a) > strip(b) : !a.contains("~") && b.contains("~")
        }
        let approximate = keys.filter { $0.contains("~") }
        // From the deepest branch up: the first whose ancestors are (nearly all) also derived.
        var putative: String?
        for (k, key) in keys.enumerated() {
            let mismatches = keys[(k + 1)...].filter { !strip(key).hasPrefix(strip($0)) }.count
            if mismatches < 2 { putative = key; break }
        }
        guard var haplogroup = putative, let score = scores[haplogroup] else { return nil }

        // Deeper branches tested ancestral: shown as *(x…).
        let base = haplogroup.replacingOccurrences(of: "~", with: "")
        var notBelow: [Call] = []
        for row in trimmed.filter({ $0.haplogroup.hasPrefix(base) && $0.haplogroup != base && $0.state == "A" }).sorted(by: { $0.haplogroup < $1.haplogroup }) {
            if notBelow.last.map({ !row.haplogroup.contains($0.haplogroup) }) ?? true { notBelow.append(row) }
        }
        if !haplogroup.contains("~"), approximate.contains(haplogroup + "~"), scores[haplogroup] == nil { haplogroup += "~" }
        let names = all.filter { $0.haplogroup == haplogroup && $0.state == "D" }.map(\.marker)
        let short = "\(haplogroup.prefix(1))-" + (YNaming.preferred(names, haplogroup: strip(haplogroup)) ?? "")
        return YHaplogroup(haplogroup: haplogroup, short: short, notBelow: notBelow.map(\.marker),
                           quality: round3(qc1 * score.qc2 * score.qc3),
                           deepest: (approximate + [haplogroup]).max { strip($0).count < strip($1).count } ?? haplogroup,
                           calledMarkers: all.count, derivedMarkers: derived.count)
    }

    /// QC-3: ancestors of the candidate (by name prefix) are derived, not ancestral.
    static func qcThree(_ rows: [Call], candidate: String, root: String) -> Double {
        var total = 0, ancestral = 0
        for row in rows where row.haplogroup.hasPrefix(root) && candidate.contains(row.haplogroup) && row.haplogroup != candidate {
            total += 1
            if row.state == "A" { ancestral += 1 }
        }
        return total == 0 ? 0 : round3(Double(total - ancestral) / Double(total))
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
    public var y: YHaplogroup?
    /// The same Y on YFull's tree, when its data is downloaded.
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
    public var yChip: YHaplogroup?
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
    /// The rules the Y was read by, bumped when they change: 7 sets aside the list's misleading markers and counts a site on 3
    /// reads or more on a Y read at depth (`YMarkerQuality`); 6 reads the chip's level off the deepest path; 5 names the chip by YFull's synonyms (Z92 for yleaf's S205); 4 places a Y read derived for part of a branch on its split
    /// part (PersonE's R-YP4649); 3 the chip reads the SNPs of its own older tree, any probe; 2 rsIDs only (it lost
    /// L1029, an i-probe); 1 every probe. A Y of older rules is found again, closed sessions' too (`retraceHaplogroups`).
    public var chipRule: Int?
    public static let currentChipRule = 7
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
    /// The build of the file the calls were read from (GenomeBuild's raw value), so the result says it when the file is gone.
    public var build: String?
    /// That build, known.
    public var genomeBuild: GenomeBuild? { build.flatMap(GenomeBuild.init(rawValue:)) }
    /// Bumped when the calls change: 2 fixed approximate branches hiding deeper ones (E-V13 read as E-L618); 3 adds the chip view;
    /// 4: files without an index get one, so a version-3 call that read only a few markers is found again.
    public var version: Int? = Self.currentVersion
    public static let currentVersion = 4
    /// The Y's derived and ancestral counts per YFull branch id, and the walk's anchor (see YCalls): kept, so the Y is
    /// placed on a new YFull tree from the database when the file is gone.
    public var yStates: [String: [Int]]?
    public var yAnchor: String?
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

    public init(y: YHaplogroup? = nil, mt: MTHaplogroup? = nil) {
        self.y = y
        self.mt = mt
    }

    // The record is JSON without the reads (a row of their own) and without `yStates` once the reads are kept (they say
    // the same, and 82% of it was the branch names, the same in every kit). Records from before keep both inside:
    // they are read as they were and moved out when saved (`SessionVault` schema 13 does it for all at once).
    private enum CodingKeys: String, CodingKey {
        case y, yfull, mt, mtYFull, mtVersion, chip, yChip, yfullChip, mtChip, chipRule, build, version, yStates, yAnchor, pileupRef, yPileup,
             yFillRef, yFillFile, pictureRef, yFillCall
    }

    private struct EarlierPileup: Codable { var build: String; var packed: Data }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        y = try c.decodeIfPresent(YHaplogroup.self, forKey: .y)
        yfull = try c.decodeIfPresent(YFullHaplogroup.self, forKey: .yfull)
        mt = try c.decodeIfPresent(MTHaplogroup.self, forKey: .mt)
        mtYFull = try c.decodeIfPresent(YFullMTHaplogroup.self, forKey: .mtYFull)
        mtVersion = try c.decodeIfPresent(Int.self, forKey: .mtVersion)
        chip = try c.decodeIfPresent(String.self, forKey: .chip)
        yChip = try c.decodeIfPresent(YHaplogroup.self, forKey: .yChip)
        yfullChip = try c.decodeIfPresent(YFullHaplogroup.self, forKey: .yfullChip)
        mtChip = try c.decodeIfPresent(MTHaplogroup.self, forKey: .mtChip)
        chipRule = try c.decodeIfPresent(Int.self, forKey: .chipRule)
        build = try c.decodeIfPresent(String.self, forKey: .build)
        version = try c.decodeIfPresent(Int.self, forKey: .version)
        yStates = try c.decodeIfPresent([String: [Int]].self, forKey: .yStates)
        yAnchor = try c.decodeIfPresent(String.self, forKey: .yAnchor)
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
        try c.encodeIfPresent(y, forKey: .y)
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
        try c.encodeIfPresent(yAnchor, forKey: .yAnchor)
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

    /// Kept results still worth showing: the current version (or a well-read version 3), with YFull's branch in yleaf's clade.
    public static func usable(_ data: Data) -> HaplogroupResults? {
        guard let results = try? JSONDecoder().decode(HaplogroupResults.self, from: data) else { return nil }
        // Version 3 calls stay when they read the Y well (thousands of markers); a thin one came from a file read without its index.
        let keeps = results.version == currentVersion || (results.version == 3 && (results.y?.calledMarkers ?? 0) >= 1_000)
        guard keeps else { return nil }
        // A YFull branch outside yleaf's major clade (IJ for an N man on GRCh37, from X reads on Y's X-transposed region)
        // came before the walk was anchored at yleaf's clade: find it again.
        if let y = results.y, y.isConfident, let clade = y.short.split(separator: "-").first.map(String.init),
           let yfull = results.yfull, !yfull.path.contains(where: { $0 == clade || $0.hasPrefix(clade + "-") }) { return nil }
        return results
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
        y = calls.yleaf
        if yChip == nil || chipIsStale { yChip = calls.yleafChip }
        chipRule = Self.currentChipRule
        yfull = calls.yfull
        yfullChip = calls.yfullChip
        // With the reads kept, the counts per branch say nothing they don't, and held about 3 MB a kit in memory
        // (30,000 branch names and pairs; 9 December 2026): only a search without its reads keeps them.
        yStates = calls.pileup == nil ? calls.yfullStates : nil
        yAnchor = calls.yfullAnchor
        if let pileup = calls.pileup { yPileup = pileup; pileupRef = nil }
        if let picture = calls.picture { yPicture = picture; pictureRef = nil }
    }

    /// Another result's Y (a search that ended while the mtDNA's ran), or its mitochondrion: each kind's own fields.
    public mutating func takeY(from other: HaplogroupResults) {
        (y, yChip, chipRule, yfull, yfullChip, yStates, yAnchor, yPileup, pileupRef) =
            (other.y, other.yChip, other.chipRule, other.yfull, other.yfullChip, other.yStates, other.yAnchor, other.yPileup, other.pileupRef)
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

    /// A gone file's results, by its name (the database's newest row for it).
    public func save(named name: String) {
        if let data = stored() { try? FileResults.vault?.updateFileResult("haplogroups", named: name, data) }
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

    /// A BAM or CRAM index next to the file: x.bam.bai, x.bai, x.cram.crai, or .csi.
    public static func hasIndex(_ file: URL) -> Bool {
        [".bai", ".crai", ".csi"].contains { FileManager.default.fileExists(atPath: file.path + $0) }
            || FileManager.default.fileExists(atPath: file.deletingPathExtension().path + ".bai")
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
            let made = ForensicsReader.output(samtools, ["index", "-@", "4", "-o", index.path + ".part", file.path], environment: environment, limit: 1 << 20)
            guard made.status == 0 else {
                try? FileManager.default.removeItem(atPath: index.path + ".part")
                // The tool's last whole line, not a cut of its text: a cut mid-line left "] Read block…" fragments (2 December 2026).
                let last = made.text.split(whereSeparator: \.isNewline).last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
                throw Failure.tool("samtools could not index \(file.lastPathComponent) (is it sorted by position?)" + (last.isEmpty ? "" : ": \(last)"))
            }
            try FileManager.default.moveItem(atPath: index.path + ".part", toPath: index.path)
        }
        keepIndex(index, for: file)
        return file.path + "##idx##" + index.path
    }

    /// Every Y call of one file from one pileup over chrY: yleaf (ISOGG names), and YFull's tree when its
    /// data is downloaded; each also with a chip's SNPs only. T2T and GRCh37 files use hg38 markers lifted by chain.
    public struct YCalls: Sendable {
        public var yleaf: YHaplogroup?
        public var yleafChip: YHaplogroup?
        public var yfull: YFullHaplogroup?
        public var yfullChip: YFullHaplogroup?
        /// Why YFull's tree gave nothing while yleaf worked.
        public var yfullProblem: String?
        /// The derived and ancestral counts per YFull branch id, and the walk's anchor: kept, so the Y can be placed on a
        /// new tree without the file.
        public var yfullStates: [String: [Int]]?
        public var yfullAnchor: String?
        /// The reads at every marker, kept in the database so the Y is placed again without the file.
        public var pileup: YPileup?
        /// The whole chrY of the file (`YPicture`), kept beside the reads at the markers.
        public var picture: YPicture?
    }

    @concurrent
    public static func findY(_ file: URL, build: GenomeBuild, reference: URL?, samtools: URL, environment: [String: String],
                             data: URL, yfull: YFullData? = nil, chip: ChipPanel? = nil) async throws -> YCalls {
        var picture: YPicture?
        var calls = try callY(build: build, data: data, yfull: yfull, chip: chip) { positions in
            let whole = try pileupYWhole(file, positions: positions, build: build, reference: reference, samtools: samtools, environment: environment)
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

    static func callY(build: GenomeBuild, data: URL, yfull: YFullData?, chip: ChipPanel?,
                      read: ([Int]) throws -> [Int: PileupCall]) throws -> YCalls {
        let yleaf = data.appending(path: "yleaf")
        guard let tables = YTables.load(yleaf.appending(path: "tables")) else { throw Failure.missingData("yleaf tables") }
        func markerFile(_ name: String) throws -> [YMarker] {
            guard let text = Gzip.text(of: yleaf.appending(path: name + ".gz")) ?? (try? String(contentsOf: yleaf.appending(path: name), encoding: .utf8)) else {
                throw Failure.missingData(name)
            }
            return YMarkerFile.parse(text)
        }
        // Only Y's markers are lifted: chrY's chains alone (the whole GRCh38 → T2T chain held 69 MB), each loaded once.
        func chain(_ url: URL, _ name: String) throws -> ChainFile {
            guard let chain = ChainFile.load(url, only: ["Y"]) else { throw Failure.missingData(name) }
            return chain
        }
        var t2tChain: ChainFile?
        func toT2T() throws -> ChainFile {
            if let t2tChain { return t2tChain }
            let loaded = try chain(data.appending(path: "grch38-chm13v2.chain.gz"), "GRCh38 to T2T chain")
            t2tChain = loaded
            return loaded
        }
        var markers: [YMarker]
        switch build {
        case .grch37: markers = try markerFile("WGS_hg19.txt")
        case .grch38: markers = try markerFile("WGS_hg38.txt")
        case .t2t: markers = try markerFile("WGS_hg38.txt").lifted(with: try toT2T())
        case .ncbi36: throw Failure.tool("NCBI36 (hg18) files have no Y marker list. Realign to GRCh37, GRCh38, or T2T.")
        }
        // YFull's markers, in the file's build; a problem there leaves yleaf's call standing.
        var tree: YFullTree?, yfullMarkers: [YFullMarker] = [], yfullChipKeys: Set<String> = [], problem: String?
        if let yfull, yfull.isReady {
            do {
                guard FileManager.default.fileExists(atPath: yfull.treeURL.path), let hg38 = YFullMarkers.read(yfull.markersURL) else {
                    throw Failure.missingData("YFull tree")
                }
                tree = try YFullTree.load(yfull.treeURL)
                let hg19 = try? chain(yfull.hg19ChainURL, "hg38 to hg19 chain")
                if let chip, !chip.y.isEmpty, let hg19 {
                    yfullChipKeys = Set(hg38.lifted(with: hg19).filter { chip.y.contains($0.position) }.map(\.key))
                }
                switch build {
                case .grch38: yfullMarkers = hg38
                case .t2t: yfullMarkers = hg38.lifted(with: try toT2T())
                case .grch37: yfullMarkers = hg38.lifted(with: try hg19 ?? chain(yfull.hg19ChainURL, "hg38 to hg19 chain"))
                case .ncbi36: break
                }
            } catch {
                tree = nil
                problem = error.localizedDescription
            }
        }
        let pileup = try read(markers.map(\.position) + yfullMarkers.map(\.position))
        var result = YCalls(yfullProblem: problem)
        result.pileup = YPileup(build: build.rawValue, calls: pileup)
        let calls = YPredictor.calls(markers: markers, pileup: pileup)
        result.yleaf = YPredictor.predict(calls, tables: tables)
        if let chip, !chip.y.isEmpty {
            // yleaf's names are the same in hg19 and hg38: the chip's GRCh37 positions pick them.
            let onChip = Set(((build == .grch37 ? markers : try? markerFile("WGS_hg19.txt")) ?? [])
                .filter { chip.y.contains($0.position) && YHaplogroup.isOnChipTree($0.name) }.map(\.name))
            result.yleafChip = YPredictor.predict(calls.filter { onChip.contains($0.marker) }, tables: tables)
                .map { YHaplogroup.chipLevel($0, onPathOf: result.yleaf, markers: markers) }
        }
        if let tree {
            let version = yfull?.version ?? ""
            // The list's misleading markers set aside, and a site counted on 3 reads or more unless the whole Y is thin
            // (`YMarkerQuality`, after Valery Metov's per-locus quality reference, 14 December 2026).
            let screened = YMarkerQuality.load(YMarkerQuality.url(besideHaplogroups: data)).screen(yfullMarkers, build: build.rawValue)
            let minReads = YMarkerQuality.minReads(for: pileup)
            let review = screened.kept.reduce(0) { n, marker in
                guard let read = pileup[marker.position], read.informative > 0, read.informative < minReads else { return n }
                return n + 1
            }
            yfullMarkers = screened.kept
            let counts = YFullPredictor.states(yfullMarkers, pileup: pileup, minReads: minReads)
            // yleaf's curated markers settle the major clade ("N" of N-M2014); YFull's tree goes deeper inside it. On GRCh37
            // and GRCh38, X reads on Y's X-transposed region read derived for sister clades (IJ for an N man) otherwise.
            let clade = result.yleaf.flatMap { y in y.short.split(separator: "-").first.map(String.init) }
            var start = clade.flatMap { name in tree.nodes.firstIndex { $0.id == name } }
            // A confident yleaf call goes as deep as its SNP: the YFull branch that holds it (M2014's) anchors the walk.
            if let y = result.yleaf, y.isConfident, let snp = y.short.split(separator: "-").last.map(String.init),
               let deep = tree.nodes.firstIndex(where: { $0.groups.contains { $0.contains(snp) } }),
               start == nil || tree.path(to: deep).contains(tree.nodes[start!].id) {
                start = deep
            }
            result.yfullStates = Dictionary(counts.compactMap { i, c in tree.nodes.indices.contains(i) ? (tree.nodes[i].id, [c.d, c.a]) : nil },
                                            uniquingKeysWith: { first, _ in first })
            result.yfullAnchor = start.map { tree.nodes[$0].id }
            var call = YFullPredictor.predict(tree: tree, counts: counts, version: version, anchor: start)
            // Part of a branch only (YFull has split it since this tree): the split part, by its derived SNP.
            if let found = call, let split = YFullPredictor.splitBelow(found, tree: tree, markers: yfullMarkers, pileup: pileup) { call = split }
            call?.setAside = screened.setAside.isEmpty ? nil : Dictionary(uniqueKeysWithValues: screened.setAside.map { ($0.key.rawValue, $0.value) })
            call?.review = review > 0 ? review : nil
            result.yfull = call
            // The chip's level read off the deepest path (every SNP name the chip probes, YFull's and yleaf's).
            if let chipPanel = chip, !chipPanel.y.isEmpty, let path = call?.path {
                let yleaf19 = (build == .grch37 ? markers : try? markerFile("WGS_hg19.txt")) ?? []
                var probed = Set(yleaf19.filter { chipPanel.y.contains($0.position) }.map(\.name))
                probed.formUnion(yfullMarkers.filter { yfullChipKeys.contains($0.key) }.map(\.name))
                if let level = YHaplogroup.chipOnPath(path, tree: tree, onChip: probed) { result.yleafChip = level }
            }
            if !yfullChipKeys.isEmpty {
                let chipMarkers = yfullMarkers.filter { yfullChipKeys.contains($0.key) }
                let chipCounts = YFullPredictor.states(chipMarkers, pileup: pileup, minReads: minReads)
                result.yfullChip = YFullPredictor.predict(tree: tree, counts: chipCounts, version: version, anchor: start)
            }
        }
        return result
    }

    /// The Y contig of a file and its pileup at the given positions (chrY only, so seconds to minutes even on a 30x CRAM).
    /// yleaf's settings: -A counts orphan reads, -Q 20 base quality.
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
                                                 environment: environment, bytes: 1 << 30) { Pileup.add($0, to: &calls) }
        // The tool's own words are in Activity (`ToolLog`).
        guard status == 0 else { throw Failure.tool("samtools mpileup stopped (status \(status)); its words are in Window › Activity.") }
        return calls
    }

    /// The Y contig read whole, once: the reads at the given positions (what `pileupY` gives) and the picture of the whole
    /// contig (`YPicture`), so the SNPs of a tree not yet made are placed with no file.
    static func pileupYWhole(_ file: URL, positions: [Int], build: GenomeBuild, reference: URL?, samtools: URL,
                             environment: [String: String]) throws -> (calls: [Int: PileupCall], picture: YPicture) {
        let indexed = try indexedPath(file, samtools: samtools, environment: environment)
        if file.isCRAM, reference == nil { throw Failure.needsReference("Reading a CRAM") }
        guard let y = contigs(file, samtools: samtools, environment: environment).first(where: { BuildDetector.canonical($0.name) == "Y" })?.name else {
            throw Failure.noChromosome("Y")
        }
        let wanted = Set(positions)
        let ref = reference.map { ["-f", $0.path] } ?? []
        var calls: [Int: PileupCall] = [:]
        var builder = YPicture.Builder()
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
