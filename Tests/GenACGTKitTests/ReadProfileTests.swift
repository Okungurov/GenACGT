import Foundation
import Testing
@testable import GenACGTKit

/// ReadProfileDetector on made-up slices of each kind of sequencer's FASTQ: the profile must come from the reads'
/// physics, and the names only decide how markdup reads coordinates and the platform hint.
@Suite struct ReadProfileTests {
    private struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 33 }
        mutating func base() -> UInt8 { Array("ACGT".utf8)[Int(next() % 4)] }
    }

    private struct Kind {
        var name: (Int, Int) -> String            // (index, mate) -> name without "@"
        var length: (inout Rng, Int) -> Int       // (rng, index)
        var qualities: [UInt8]                    // quality letters drawn from
        var polyGEvery = 0                        // every n-th read ends in a poly-G tail
        var nEvery = 0                            // every n-th read has one N
    }

    private func records(_ kind: Kind, count: Int, mate: Int, seed: UInt64) -> Data {
        var rng = Rng(state: seed)
        var data = Data(capacity: count * 330)
        for i in 0..<count {
            let len = kind.length(&rng, i)
            var seq = (0..<len).map { _ in rng.base() }
            if kind.polyGEvery > 0, i % kind.polyGEvery == 0, len > 40 { for j in (len - 25)..<len { seq[j] = UInt8(ascii: "G") } }
            if kind.nEvery > 0, i % kind.nEvery == 0, len > 10 { seq[5] = UInt8(ascii: "N") }
            let qual = (0..<len).map { _ in kind.qualities[Int(rng.next() % UInt64(kind.qualities.count))] }
            data.append(contentsOf: "@\(kind.name(i, mate))\n".utf8)
            data.append(contentsOf: seq)
            data.append(contentsOf: "\n+\n".utf8)
            data.append(contentsOf: qual)
            data.append(0x0A)
        }
        return data
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-readprofile-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes R1 (and R2) as gzip or plain and profiles them.
    private func profile(_ kind: Kind, count: Int, paired: Bool = true, gzip: Bool = true, records max: Int = 100_000) throws -> ReadProfile {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ mate: Int) throws -> URL {
            let text = records(kind, count: count, mate: mate, seed: UInt64(11 + mate))
            let url = dir.appending(path: "R\(mate).fastq" + (gzip ? ".gz" : ""))
            try (gzip ? Deflate.gzip(text, level: 1)! : text).write(to: url)
            return url
        }
        let r1 = try write(1), r2 = paired ? try write(2) : nil
        return try ReadProfileDetector.profile(r1: r1, r2: r2, records: max)
    }

    // Illumina NovaSeq: PE150, 4-level binned Q (#, ',', ':', 'F' = 2, 11, 25, 37), poly-G tails on 3% of reads.
    private let novaseq = Kind(name: { i, m in "A00123:45:HXXXXDSXY:\(1 + i % 4):\(1101 + i % 50):\(1000 + i % 9000):\(2000 + i * 7 % 30000) \(m):N:0:ACGTACGT" },
                               length: { _, _ in 150 }, qualities: Array("FFFFFFFF:,#".utf8), polyGEvery: 33)

    @Test func novaSeqPairsAreStandardBinnedWithPolyGTails() throws {
        let p = try profile(novaseq, count: 5000)
        #expect(p.layout == .pairedEnd)
        #expect(p.readClass == .standardPE)
        #expect(p.gpuKernelWidth == .w160)
        #expect(p.markdupOpticalMode == .illuminaTileXY)
        #expect(p.names.syntax == .illumina)
        #expect(p.names.mateNamesMatchPct == 100)
        #expect(p.platformHint == .illuminaLike)
        #expect(p.qualityFlags.isBinnedQ)
        #expect(p.qualityFlags.distinctQ == 4)
        #expect(p.qualityFlags.phredOffset == 33)
        #expect(p.qualityFlags.polyGTailPct > 2.5 && p.qualityFlags.polyGTailPct < 3.5)
        #expect(p.flags.contains("poly_g_tails"))
        #expect(p.r1.min == 150 && p.r1.max == 150 && p.r1.fixedLengthPct == 100)
        #expect(!p.flags.contains("few_records"))
    }

    // MGI DNBSEQ: L1C001R001 names, full-ish Q scale, PE100 and PE150, mates named with /1 and /2.
    private func mgi(_ len: Int) -> Kind {
        Kind(name: { i, m in "V300012345L\(1 + i % 2)C\(String(format: "%03d", 1 + i % 99))R\(String(format: "%03d", 1 + i % 77))\(String(format: "%07d", i))/\(m)" },
             length: { _, _ in len }, qualities: Array("+5?ABCDEFGHI".utf8))
    }

    @Test func mgiPE100IsShortAndReadsLaneColumnRow() throws {
        let p = try profile(mgi(100), count: 3000)
        #expect(p.readClass == .shortPE)
        #expect(p.gpuKernelWidth == .w128)
        #expect(p.markdupOpticalMode == .mgiDnbLCR)
        #expect(p.platformHint == .mgiDnbseq)
        #expect(p.platformConfidence == 1)
        #expect(!p.qualityFlags.isBinnedQ)
        #expect(p.qualityFlags.distinctQ == 12)
        #expect(p.qualityFlags.polyGTailPct == 0)
        #expect(p.names.mateNamesMatchPct == 100)
    }

    @Test func mgiPE150IsStandard() throws {
        let p = try profile(mgi(150), count: 3000, gzip: false)
        #expect(p.readClass == .standardPE)
        #expect(p.gpuKernelWidth == .w160)
        #expect(p.markdupOpticalMode == .mgiDnbLCR)
    }

    // Ultima-like single-end, variable lengths around 300 with no coordinates in the names.
    @Test func singleEnd300IsMediumWithoutCoordinates() throws {
        let kind = Kind(name: { i, _ in "608473_1-\(String(format: "%010d", 135324775 + i))" },
                        length: { rng, _ in 180 + Int(rng.next() % 240) }, qualities: Array("+5?I".utf8))
        let p = try profile(kind, count: 3000, paired: false)
        #expect(p.layout == .singleEnd)
        #expect(p.r2 == nil)
        #expect(p.readClass == .singleEndMedium)
        #expect(p.gpuKernelWidth == .cpuFallback)
        #expect(p.markdupOpticalMode == .disabled)
        #expect(p.names.syntax == .generic)
        #expect(p.platformHint == .ultimaLike)
        #expect(p.flags.contains("variable_lengths"))
    }

    // Mostly 150 with rare outliers above 160: W160, the outliers to the CPU.
    @Test func rareLongOutliersKeepW160WithCPUFallback() throws {
        let kind = Kind(name: { i, m in "A00123:45:HXXXXDSXY:1:1101:\(1000 + i):2000 \(m):N:0:ACGT" },
                        length: { _, i in i % 200 == 0 ? 251 : 150 }, qualities: Array("FFF:,".utf8))
        let p = try profile(kind, count: 4000)
        #expect(p.r1.max == 251)
        #expect(p.r1.p99 == 150)
        #expect(p.gpuKernelWidth == .w160)
        #expect(p.cpuFallbackPct > 0 && p.cpuFallbackPct <= 1)
        #expect(p.flags.contains("reads_beyond_kernel_width"))
        #expect(p.readClass == .standardPE)
    }

    // Stripped names (@read_1): no optical mode, no platform, but the physics are still measured.
    @Test func anonymousNamesDisableOpticalDuplicates() throws {
        let kind = Kind(name: { i, _ in "read_\(i + 1)" }, length: { _, _ in 150 }, qualities: Array("FFFF:,#".utf8), nEvery: 10)
        let p = try profile(kind, count: 2000)
        #expect(p.names.syntax == .generic)
        #expect(p.markdupOpticalMode == .disabled)
        #expect(p.platformHint == .unknown)
        #expect(p.platformConfidence == 0)
        #expect(p.names.mateNamesMatchPct == 100)
        #expect(p.qualityFlags.nRatePct > 0.05 && p.qualityFlags.nRatePct < 0.08)  // one N per 10 reads of 150
    }

    // A short file (under 1,000 reads) and a cut last record: a profile with flags, not a failure.
    @Test func shortAndCutFilesAreProfiledWithFlags() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var text = records(mgi(150), count: 300, mate: 1, seed: 3)
        text.append(contentsOf: "@V300012345L1C001R0010000999/1\nACGTACG".utf8)  // cut inside the sequence
        let url = dir.appending(path: "short.fastq")
        try text.write(to: url)
        let p = try ReadProfileDetector.profile(r1: url)
        #expect(p.r1.count == 300)
        #expect(p.flags.contains("few_records"))
        #expect(p.flags.contains("truncated_record"))
    }

    @Test func notFASTQThrows() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "page.fastq")
        try Data("<html><body>Not found</body></html>\n".utf8).write(to: url)
        #expect(throws: ReadProfileError.self) { try ReadProfileDetector.profile(r1: url) }
        #expect(throws: ReadProfileError.self) { try ReadProfileDetector.profile(r1: dir.appending(path: "missing.fastq")) }
    }

    @Test func matesOutOfStepAndUnevenCountsAreFlagged() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let kind = mgi(150)
        let r1 = dir.appending(path: "R1.fastq"), r2 = dir.appending(path: "R2.fastq")
        try records(kind, count: 2000, mate: 1, seed: 1).write(to: r1)
        // R2 starts at another read and has fewer records
        var shifted = kind; shifted.name = { i, m in kind.name(i + 1, m) }
        try records(shifted, count: 1500, mate: 2, seed: 2).write(to: r2)
        let p = try ReadProfileDetector.profile(r1: r1, r2: r2)
        #expect(p.flags.contains("mate_names_differ"))
        #expect(p.flags.contains("pair_count_mismatch"))
        #expect((p.names.mateNamesMatchPct ?? 100) < 1)
    }

    @Test func phred64IsRecognised() throws {
        let kind = Kind(name: { i, _ in "HWUSI-EAS100R:6:73:\(900 + i):1973#0" }, length: { _, _ in 75 }, qualities: Array("@BDFHJ_h".utf8))
        let p = try profile(kind, count: 1500, paired: false)
        #expect(p.qualityFlags.phredOffset == 64)
        #expect(p.flags.contains("phred64"))
        #expect(p.names.syntax == .illumina)  // the older 5-field form
        #expect(p.readClass == .singleEndShort)
    }

    @Test func longReadsWarn() throws {
        let kind = Kind(name: { i, _ in "m64011_190830_220126/\(i)/ccs" }, length: { _, _ in 5000 }, qualities: Array("~".utf8))
        let p = try profile(kind, count: 200, paired: false)
        #expect(p.readClass == .longReadWarning)
        #expect(p.gpuKernelWidth == .cpuFallback)
        #expect(p.flags.contains("long_reads"))
    }

    @Test func recordsGivenInMemoryGiveTheSameProfile() throws {
        let rs = (0..<2000).map { i in (name: "A00123:45:HXXXXDSXY:1:1101:\(i):2000 1:N:0:A", sequence: String(repeating: "ACGT", count: 37) + "AC", quality: String(repeating: "F", count: 150)) }
        let p = try ReadProfileDetector.profile(records: rs)
        #expect(p.layout == .singleEnd)
        #expect(p.markdupOpticalMode == .illuminaTileXY)
        #expect(p.qualityFlags.distinctQ == 1)
        #expect(p.r1.median == 150)
    }

    @Test func profileReadsOnlyTheHeadAndIsJSON() throws {
        let p = try profile(novaseq, count: 3000, records: 1000)
        #expect(p.r1.count == 1000 && p.r2?.count == 1000)
        let json = p.json(pretty: false)
        #expect(json.contains("\"gpu_kernel_width\":\"W160\""))
        #expect(json.contains("\"markdup_optical_mode\":\"IlluminaTileXY\""))
        #expect(json.contains("\"poly_g_tail_pct\""))
        let back = try JSONDecoder().decode(ReadProfile.self, from: Data(json.utf8))
        #expect(back == p)
    }

    @Test func nameSyntaxRules() {
        func s(_ x: String) -> ArraySlice<UInt8> { ArraySlice(x.utf8) }
        #expect(ReadProfileDetector.isIlluminaName(s("A00123:45:HXXXXDSXY:1:1101:1000:2000")))
        #expect(ReadProfileDetector.isIlluminaName(s("LH00456:12:22ABCDLT3:4:1101:10000:20000:ACGTACGT")))  // DRAGEN with a UMI
        #expect(ReadProfileDetector.isIlluminaName(s("HWUSI-EAS100R:6:73:941:1973#0")))
        #expect(!ReadProfileDetector.isIlluminaName(s("read_1")))
        #expect(!ReadProfileDetector.isIlluminaName(s("SRR1234567.1")))
        #expect(ReadProfileDetector.isMGIName(s("V300012345L1C001R0010000001")))
        #expect(ReadProfileDetector.isMGIName(s("E250196386L1C034R01404653345")))
        #expect(ReadProfileDetector.isMGIName(s("ML150030545L1C014R03201422018")))
        #expect(!ReadProfileDetector.isMGIName(s("A00123:45:HXXXXDSXY:1:1101:1000:2000")))
        #expect(ReadProfileDetector.baseName(s("V300012345L1C001R0010000001/1")).elementsEqual(s("V300012345L1C001R0010000001")))
        #expect(ReadProfileDetector.baseName(s("A:1:B:1:1:1:1 1:N:0:ACGT")).elementsEqual(s("A:1:B:1:1:1:1")))
    }
}
