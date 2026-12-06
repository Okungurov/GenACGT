import Foundation

/// A tiny made-up genome with known SNPs, for tests and the self-test:
/// a reference FASTA, paired Illumina FASTQ reads at ~30x, and a BED manifest
/// with the genotypes the export must produce.
public struct SyntheticGenome: Sendable {
    public struct Site: Sendable {
        public var rsid: String
        public var contig: String
        public var position: Int
        public var ref: Character
        public var alt: Character
        /// Copies of ALT: 0, 1, or 2 (haploid contigs: 0 or 1).
        public var altCopies: Int
    }

    public var reference: URL
    public var reads: [URL]
    public var manifest: URL
    /// rsid -> genotype the export should write.
    public var expected: [String: String]
    public var sex: ChromosomalSex
    /// Pairs the candidates must hold: any read on chrY or chrM, and chrY–chr1 pairs (one read on chrY). Unmapped pairs
    /// are not candidates: minibwa on T2T places what is Y or MT.
    public var candidatePairs: Int
    /// The planted sites, with their ALT copies.
    public var sites: [Site] = []

    /// Writes everything into `folder`: ref/genome.fa, reads/S1_L001_R{1,2}_001.fastq, manifest.bed.
    public static func write(to folder: URL, sex: ChromosomalSex = .male, coverage: Int = 30, seed: UInt64 = 42) throws -> SyntheticGenome {
        var rng = SplitMix64(seed: seed)
        let fm = FileManager.default
        let refDir = folder.appending(path: "ref", directoryHint: .isDirectory)
        let readDir = folder.appending(path: "reads", directoryHint: .isDirectory)
        try fm.createDirectory(at: refDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: readDir, withIntermediateDirectories: true)

        let lengths: [(String, Int)] = [("chr1", 60_000), ("chr2", 40_000), ("chrX", 30_000), ("chrY", 20_000), ("chrM", 16_569)]
        var genome: [String: [UInt8]] = [:]
        let bases: [UInt8] = Array("ACGT".utf8)
        for (name, length) in lengths {
            genome[name] = (0..<length).map { _ in bases[Int(rng.next() % 4)] }
        }

        // Known sites: homozygous ALT, heterozygous, homozygous REF, haploid X/Y/MT.
        let male = sex == .male
        let plan: [(String, Int, Int)] = [
            ("chr1", 5_001, 2), ("chr1", 12_345, 1), ("chr1", 20_000, 0), ("chr1", 33_333, 1), ("chr1", 47_000, 2),
            ("chr2", 8_000, 1), ("chr2", 25_000, 0), ("chr2", 31_000, 2),
            ("chrX", 10_000, male ? 1 : 1), ("chrX", 20_000, male ? 0 : 2),
            ("chrY", 9_000, male ? 1 : 0), ("chrM", 8_000, 1),
        ]
        var sites: [Site] = []
        for (index, (contig, position, copies)) in plan.enumerated() {
            let ref = genome[contig]![position - 1]
            let alt = bases.first { $0 != ref && $0 != bases[(Int(ref) + index) % 4] } ?? bases.first { $0 != ref }!
            sites.append(Site(rsid: "rs\(900_000 + index)", contig: contig, position: position,
                              ref: Character(UnicodeScalar(ref)), alt: Character(UnicodeScalar(alt)), altCopies: copies))
        }

        // Haplotypes: chromosome copies with ALT alleles applied.
        func copiesOf(_ contig: String) -> Int {
            switch contig {
            case "chrX": male ? 1 : 2
            case "chrY": male ? 1 : 0
            case "chrM": 1
            default: 2
            }
        }
        var haplotypes: [String: [[UInt8]]] = [:]
        for (name, _) in lengths {
            var copies = Array(repeating: genome[name]!, count: copiesOf(name))
            for site in sites where site.contig == name {
                for copy in 0..<min(site.altCopies, copies.count) {
                    copies[copy][site.position - 1] = UInt8(site.alt.asciiValue!)
                }
            }
            haplotypes[name] = copies
        }

        // Reference FASTA, 60 bases per line.
        var fasta = ""
        for (name, _) in lengths {
            fasta += ">\(name)\n"
            let seq = genome[name]!
            for start in stride(from: 0, to: seq.count, by: 60) {
                fasta += String(decoding: seq[start..<min(start + 60, seq.count)], as: UTF8.self) + "\n"
            }
        }
        let reference = refDir.appending(path: "genome.fa")
        try fasta.write(to: reference, atomically: true, encoding: .utf8)

        // Paired reads: 100 bp, fragments 300 bp, Illumina NovaSeq names.
        let readLength = 100, fragment = 300
        var r1 = "", r2 = ""
        var n = 0
        var candidates = 0
        let quality = String(repeating: "F", count: readLength)
        func complement(_ b: UInt8) -> UInt8 {
            switch b { case 65: 84; case 84: 65; case 67: 71; case 71: 67; default: 78 }
        }
        for (name, length) in lengths {
            guard let copies = haplotypes[name], !copies.isEmpty else { continue }
            // Mitochondria get extra coverage, like real data.
            let depth = name == "chrM" ? coverage * 4 : coverage
            let pairs = length * depth * copies.count / (2 * readLength) / 2
            for _ in 0..<pairs {
                let copy = copies[Int(rng.next() % UInt64(copies.count))]
                // Fragments of 250–350 bp, like a real library (aligners learn the insert size from them).
                let size = fragment - 50 + Int(rng.next() % 101)
                let start = Int(rng.next() % UInt64(length - size))
                let forward = copy[start..<start + readLength]
                let reverse = copy[(start + size - readLength)..<(start + size)].reversed().map(complement)
                n += 1
                let id = "A00123:8:HSYNTHXX:1:1101:\(10_000 + n % 30_000):\(1_000 + n / 30_000)"
                r1 += "@\(id) 1:N:0:ACGTACGT\n\(String(decoding: forward, as: UTF8.self))\n+\n\(quality)\n"
                r2 += "@\(id) 2:N:0:ACGTACGT\n\(String(decoding: reverse, as: UTF8.self))\n+\n\(quality)\n"
                if name == "chrY" || name == "chrM" { candidates += 1 }
            }
        }
        func addPair(_ first: [UInt8], _ second: [UInt8], candidate: Bool = true) {
            n += 1
            let id = "A00123:8:HSYNTHXX:1:2202:\(10_000 + n % 30_000):\(1_000 + n / 30_000)"
            r1 += "@\(id) 1:N:0:ACGTACGT\n\(String(decoding: first, as: UTF8.self))\n+\n\(quality)\n"
            r2 += "@\(id) 2:N:0:ACGTACGT\n\(String(decoding: second, as: UTF8.self))\n+\n\(quality)\n"
            if candidate { candidates += 1 }
        }
        // Discordant pairs: R1 on chrY, its mate on chr1.
        if let y = haplotypes["chrY"]?.first, let one = haplotypes["chr1"]?.first {
            for _ in 0..<20 {
                let a = Int(rng.next() % UInt64(y.count - readLength)), b = Int(rng.next() % UInt64(one.count - readLength))
                addPair(Array(y[a..<a + readLength]), one[b..<b + readLength].reversed().map(complement))
            }
        }
        // Unmapped pairs: sequence from no contig.
        for _ in 0..<20 {
            addPair((0..<readLength).map { _ in bases[Int(rng.next() % 4)] }, (0..<readLength).map { _ in bases[Int(rng.next() % 4)] }, candidate: false)
        }
        let read1 = readDir.appending(path: "S1_L001_R1_001.fastq")
        let read2 = readDir.appending(path: "S1_L001_R2_001.fastq")
        try r1.write(to: read1, atomically: true, encoding: .utf8)
        try r2.write(to: read2, atomically: true, encoding: .utf8)

        // Manifest with expected genotypes; one site on a contig the genome lacks.
        var bed = "# Synthetic GenACGT test manifest\n"
        var expected: [String: String] = [:]
        for site in sites {
            bed += "\(site.contig)\t\(site.position - 1)\t\(site.position)\t\(site.rsid)\n"
            let ploidy = copiesOf(site.contig)
            let ref = String(site.ref), alt = String(site.alt)
            switch ploidy {
            case 0: expected[site.rsid] = "--"
            case 1: expected[site.rsid] = site.altCopies > 0 ? alt : ref
            default: expected[site.rsid] = [String](repeating: alt, count: site.altCopies)
                .appending(contentsOf: [String](repeating: ref, count: 2 - site.altCopies)).sorted().joined()
            }
        }
        bed += "chr22\t999\t1000\trs999999\n"
        expected["rs999999"] = "--"
        let manifest = folder.appending(path: "manifest.bed")
        try bed.write(to: manifest, atomically: true, encoding: .utf8)

        return SyntheticGenome(reference: reference, reads: [read1, read2], manifest: manifest, expected: expected, sex: sex,
                               candidatePairs: candidates, sites: sites)
    }
}

private extension Array {
    func appending(contentsOf other: [Element]) -> [Element] { self + other }
}

/// A small seeded random generator, so test data is the same every time.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
