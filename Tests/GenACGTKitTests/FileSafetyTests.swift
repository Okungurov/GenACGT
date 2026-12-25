import Foundation
import CLibdeflate
import Testing
@testable import GenACGTKit

/// What keeps the person's files from being lost: a CRAM check that names the very file it checked, every index going with
/// its file, a lab FASTQ offered as a duplicate only when its BAM holds its reads, and moves only by rename.
@Suite struct FileSafetyTests {
    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-safety-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func aCRAMWrittenAgainIsNotTheOneThatWasChecked() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cram = dir.appending(path: "K.cram")
        try Data("first archive".utf8).write(to: cram)
        let check = Pipelines.CRAMCheck(cram: cram)
        #expect(check.stillHolds(cram))
        // An archive run started again writes a new file at the same path (cut short: fewer bytes).
        try Data("cut".utf8).write(to: cram, options: .atomic)
        #expect(!check.stillHolds(cram))
        // Gone: nothing holds.
        try FileManager.default.removeItem(at: cram)
        #expect(!check.stillHolds(cram))
    }

    @Test func aCheckKeptBeforeTheFileIdentityGoesByTheFileDate() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cram = dir.appending(path: "K.cram")
        try Data("archive".utf8).write(to: cram)
        // A check as kept before: the path and the date only (JSONEncoder's default date is seconds since 2001).
        let decode = { (at: Date) in
            try JSONDecoder().decode(Pipelines.CRAMCheck.self,
                                     from: Data(#"{"cram":"\#(cram.path)","checkedAt":\#(at.timeIntervalSinceReferenceDate)}"#.utf8))
        }
        // Checked now: the file has not changed since.
        #expect(try decode(.now).stillHolds(cram))
        // Checked an hour before the file was last written: it was written again after the check.
        #expect(try !decode(.now.addingTimeInterval(-3600)).stillHolds(cram))
    }

    @Test func everyIndexOfAFileGoesWithItAndNoOtherFilesIndex() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["K.bam", "K.bam.bai", "K.bai", "K.bam.csi", "K.cram", "K.cram.crai", "K.crai"] {
            try Data().write(to: dir.appending(path: name))
        }
        let names = { (file: String) in Set(AlignmentFileStatus.indexes(beside: dir.appending(path: file)).map(\.lastPathComponent)) }
        #expect(names("K.bam") == ["K.bam.bai", "K.bai", "K.bam.csi"])
        // K.bai beside K.cram is K.bam's: it stays when the CRAM goes.
        #expect(names("K.cram") == ["K.cram.crai", "K.crai"])
        // What is read through an index asks the same list: x.bai alone is no index of x.cram, x.crai is.
        let cram = dir.appending(path: "K.cram"), bam = dir.appending(path: "K.bam")
        try FileManager.default.removeItem(at: dir.appending(path: "K.cram.crai"))
        #expect(HaplogroupFinder.hasIndex(cram) && HaplogroupFinder.indexBeside(cram)?.lastPathComponent == "K.crai")
        try FileManager.default.removeItem(at: dir.appending(path: "K.crai"))
        #expect(!HaplogroupFinder.hasIndex(cram) && HaplogroupFinder.indexBeside(cram) == nil)
        #expect(AlignmentFileStatus.index(of: cram) == .none && AlignmentFileStatus.olderIndex(of: cram) == nil)
        #expect(HaplogroupFinder.hasIndex(bam))
    }

    @Test func aLabFASTQIsADuplicateOnlyWhenItsBAMHoldsItsReads() {
        let bam = URL(fileURLWithPath: "/tmp/K.bam"), r1 = URL(fileURLWithPath: "/tmp/K_1.fq.gz"), r2 = URL(fileURLWithPath: "/tmp/K_2.fq.gz")
        let fastq = StorageAdvisor.LabFile(input: SequencingInput(kind: .fastqPair, files: [r1, r2], name: "K", size: 4000),
                                           isOriginal: true, verified: false, wholeGenome: false, reads: 1_000_000)
        func lab(reads: Int?, unmapped: Int?) -> StorageAdvisor.LabFile {
            StorageAdvisor.LabFile(input: SequencingInput(kind: .bam, files: [bam], name: "K.bam", size: 5000), isOriginal: true,
                                   verified: true, wholeGenome: true, reads: reads, unmappedReads: unmapped)
        }
        // A BAM counts supplementary records too: as many reads or more holds them all.
        #expect(StorageAdvisor.holdsReads(of: fastq, in: lab(reads: 1_020_000, unmapped: 9_000)) == true)
        // The lab left the unmapped reads out, or the BAM holds fewer reads: the FASTQ has reads the BAM lacks.
        #expect(StorageAdvisor.holdsReads(of: fastq, in: lab(reads: 1_020_000, unmapped: 0)) == false)
        #expect(StorageAdvisor.holdsReads(of: fastq, in: lab(reads: 800_000, unmapped: 9_000)) == false)
        // Nothing counted: unknown, offered unticked and said to be unsure.
        #expect(StorageAdvisor.holdsReads(of: fastq, in: lab(reads: nil, unmapped: nil)) == nil)

        let lacking = StorageAdvisor.plan(lab: [lab(reads: 1_020_000, unmapped: 0), fastq], artifacts: [], leftovers: [])
        let kept = lacking.first { $0.files == [r1, r2] }
        #expect(kept?.kind == .original && kept?.canGo == false)
        let holding = StorageAdvisor.plan(lab: [lab(reads: 1_020_000, unmapped: 9_000), fastq], artifacts: [], leftovers: [])
        let duplicate = holding.first { $0.files == [r1, r2] }
        #expect(duplicate?.kind == .duplicate && duplicate?.suggested == false && duplicate?.reason.hasPrefix("Its reads") == true)
    }

    @Test func aMoveIsARenameOnlyOnOneKnownDisk() {
        let tmp = FileManager.default.temporaryDirectory
        #expect(DiskRoom.movesByRename(tmp.appending(path: "a.bam"), to: tmp.appending(path: "not-made-yet/GenACGT-BAM")))
        #expect(DiskRoom.volume(of: tmp.appending(path: "not-made-yet/deeper")) != nil)
    }
}

/// AncestryDNA numbers X, Y, the PAR, and MT as 23–26: read as those chromosomes, not as autosomes.
@Test func ancestryDNAChromosomeNumbersAreSexChromosomesAndMT() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-ancestry-\(UUID().uuidString.prefix(8)).txt")
    defer { try? FileManager.default.removeItem(at: file) }
    try "rsid\tchromosome\tposition\tallele1\tallele2\nrs1\t1\t100\tA\tG\nrs2\t23\t200\tC\tC\nrs3\t24\t300\tT\tT\nrs4\t26\t73\tG\tG\n"
        .write(to: file, atomically: true, encoding: .utf8)
    let chip = ChipTest.File(path: file.path, lab: "AncestryDNA", build: "GRCh37", isVCF: false)
    let found = try #require(ChipTest.genotypes(chip))
    #expect(Set(found.byPosition.keys) == ["1:100", "X:200", "Y:300", "MT:73"])
    #expect(BuildDetector.chipChromosome("25") == "X" && BuildDetector.chipChromosome("chr7") == "7")
}

/// A BGZF block whose bytes are not the ones its trailer's CRC32 describes does not inflate.
@Test func aDamagedBGZFBlockDoesNotInflate() throws {
    let text = Data(String(repeating: "chr1\t100\tA\tG\n", count: 50).utf8)
    let deflated = try #require(Deflate.pack(text))
    func le(_ v: UInt32, _ n: Int) -> [UInt8] { (0..<n).map { UInt8((v >> (8 * UInt32($0))) & 0xFF) } }
    let crc = text.withUnsafeBytes { libdeflate_crc32(0, $0.baseAddress, $0.count) }
    var block = Data([0x1f, 0x8b, 8, 4, 0, 0, 0, 0, 0, 0xff, 6, 0, 0x42, 0x43, 2, 0] + le(UInt32(18 + deflated.count + 8 - 1), 2))
    block += deflated + Data(le(crc, 4) + le(UInt32(text.count), 4))
    block.withUnsafeBytes { raw in
        let bytes = raw.bindMemory(to: UInt8.self)
        #expect(BGZF.inflateBlock(bytes, 0, bytes.count).map { Data($0) } == text)
    }
    block[block.count - 6] ^= 0xFF   // the CRC32
    block.withUnsafeBytes { raw in
        let bytes = raw.bindMemory(to: UInt8.self)
        #expect(BGZF.inflateBlock(bytes, 0, bytes.count) == nil)
    }
}
