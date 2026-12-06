import Foundation
import Testing
@testable import GenACGTKit

@Suite("Reference folder found again")
struct ReferenceFolderFinderTests {
    let url = { (path: String) in URL(fileURLWithPath: path) }

    @Test func picksGenACGTsFolderWithMostGenomes() {
        // The M1 after an Uninstall that kept the genomes (26 November 2026).
        let files = [
            url("/Users/p/GenACGT-work/hg002/hs37d5.fa"),
            url("/Volumes/Data/GenACGT/Reference/chm13v2.0.fa"),
            url("/Volumes/Data/GenACGT/Reference/GCA_000001405.15_GRCh38_no_alt_analysis_set.fna"),
            url("/Volumes/Data/GenACGT/Reference/.genacgt-untar-1/chm13v2.0.fa"),
            url("/Users/p/.Trash/hs37d5.fa"),
        ]
        let found = ReferenceFolderFinder.pick(files, isGenome: { _ in true }, hasIndex: { _ in false })
        #expect(found?.path == "/Volumes/Data/GenACGT/Reference")
    }

    @Test func leavesAnotherProgramsFolder() {
        let files = [url("/Users/p/WGSExtract/reference/genomes/hs37d5.fa")]
        #expect(ReferenceFolderFinder.pick(files, isGenome: { _ in true }, hasIndex: { _ in false }) == nil)
        // A minibwa index beside it marks it as GenACGT's.
        #expect(ReferenceFolderFinder.pick(files, isGenome: { _ in true }, hasIndex: { _ in true })?.lastPathComponent == "genomes")
    }

    @Test func aGenomeOfAnotherSizeCountsForNothing() {
        let files = [url("/Volumes/X/GenACGT/Reference/hs37d5.fa")]
        #expect(ReferenceFolderFinder.pick(files, isGenome: { _ in false }, hasIndex: { _ in true }) == nil)
    }
}

@Suite("Java for PharmCAT")
struct JavaVersionTests {
    @Test func aHomeTellsItsMajorVersion() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "java-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        for (name, version) in [("zulu-11", "11.0.33"), ("zulu-8", "1.8.0_512"), ("temurin-21", "21.0.5")] {
            let home = root.appending(path: name)
            try fm.createDirectory(at: home, withIntermediateDirectories: true)
            try "IMPLEMENTOR=\"x\"\nJAVA_VERSION=\"\(version)\"\n".write(to: home.appending(path: "release"), atomically: true, encoding: .utf8)
        }
        // The M1's Java 11, which java_home gave for "17+", is not enough.
        #expect(PharmCAT.majorVersion(home: root.appending(path: "zulu-11")) == 11)
        #expect(PharmCAT.majorVersion(home: root.appending(path: "zulu-8")) == 8)
        #expect(PharmCAT.majorVersion(home: root.appending(path: "temurin-21")) == 21)
        #expect(PharmCAT.majorVersion(home: root.appending(path: "none")) == nil)
    }
}

@Suite("Problem reports hold no kit")
struct ReportScrubTests {
    @Test func aRunTitleLosesTheKitAndItsHaplogroups() {
        let names = ["Alex-KIT0001", "Alex", "KIT0001", "Dante", "R-Y254645", "H49a4"]
        let text = ErrorReport.scrub("Medicines of Alex-KIT0001_Dante_KIT0001_GRCh38_17.9x.cram (PharmCAT); Y R-Y254645, mtDNA H49a4", names: names)
        for name in names { #expect(!text.contains(name), "\(name) in: \(text)") }
        #expect(text.contains("PharmCAT") && text.contains("GRCh38"))
    }
}
