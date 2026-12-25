import Foundation
import Testing
@testable import GenACGTKit

/// Where a kit's results go: the GenACGT-… folders beside its files, and the earlier GenACGT layout of a few days kept as it is.
@Suite struct ResultsFolderTests {
    @Test func aKitMadeBeforeTheRenameKeepsItsEarlierFolders() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "genacgt-results-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        // No results folder yet: the new layout, GenACGT-BAM… in the kit's own folder. Only an earlier one there (GenACGT, for a few
        // days): that one with the earlier names, since the database records the files under it. The person asking: new.
        let fresh = root.appending(path: "fresh"), earlier = root.appending(path: "earlier"), days = root.appending(path: "days")
        for kit in [fresh, earlier, days] { try fm.createDirectory(at: kit, withIntermediateDirectories: true) }
        try fm.createDirectory(at: earlier.appending(path: "GenACGT/BAM"), withIntermediateDirectories: true)
        try fm.createDirectory(at: days.appending(path: "GenACGT/FASTQ"), withIntermediateDirectories: true)
        let new = ResultsLayout.inKitFolder(fresh, forceNew: false)
        #expect(new.root == fresh && !new.plainNames && new.folder(for: .bam37).lastPathComponent == "GenACGT-BAM" && new.folder(for: .fastq).lastPathComponent == "GenACGT-FASTQ")
        #expect(new.folderName(for: .export) == "GenACGT-Microarray" && new.folderName(for: .yfull) == "GenACGT-YFull" && new.folderName(for: .cram) == "GenACGT-CRAM")
        let old = ResultsLayout.inKitFolder(earlier, forceNew: false)
        #expect(old.root.lastPathComponent == "GenACGT" && old.plainNames && old.folder(for: .bam37).lastPathComponent == "BAM")
        #expect(ResultsLayout.inKitFolder(days, forceNew: false).root.lastPathComponent == "GenACGT")
        #expect(ResultsLayout.inKitFolder(earlier, forceNew: true).root == earlier && !ResultsLayout.inKitFolder(earlier, forceNew: true).plainNames)
        // RunFolders names the stage folders the same way.
        #expect(RunFolders(results: fresh, scratch: root).folder(for: .fastq).lastPathComponent == "GenACGT-FASTQ")
        #expect(RunFolders(results: earlier, scratch: root, plainNames: true).folder(for: .fastq).lastPathComponent == "FASTQ")
        // A folder only for results is judged by what it holds; a source folder (needing two) is not fooled by the lab's own FASTQ folder.
        let shared = root.appending(path: "shared"), labs = root.appending(path: "labs")
        try fm.createDirectory(at: shared.appending(path: "BAM"), withIntermediateDirectories: true)
        try fm.createDirectory(at: labs.appending(path: "FASTQ"), withIntermediateDirectories: true)
        #expect(ResultsLayout.detect(at: shared, forceNew: false).plainNames)
        #expect(!ResultsLayout.detect(at: labs, forceNew: false, needing: 2).plainNames && ResultsLayout.detect(at: labs, forceNew: false).plainNames)
        try fm.createDirectory(at: shared.appending(path: "GenACGT-BAM"), withIntermediateDirectories: true)
        #expect(!ResultsLayout.detect(at: shared, forceNew: false).plainNames)
        #expect(ResultsLayout.isPrefixedName("GenACGT-BAM") && !ResultsLayout.isPrefixedName("GenACGT-notes") && !ResultsLayout.isPrefixedName("BAM"))
        // GenWGS, the name before 15 November 2026, is read no more (5 December 2026).
        #expect(!InputScanner.isResultsFolderName("GenWGS") && InputScanner.isResultsFolderName("GenACGT") && InputScanner.isResultsFolderName("GenACGT-CRAM") && !InputScanner.isResultsFolderName("genwgs-x"))
        // None is read as the lab's files: the made files sit beside the lab's, in every layout.
        for kit in [earlier, days, fresh] {
            let made = [kit.appending(path: "GenACGT/FASTQ"), kit.appending(path: "GenACGT-BAM"), kit.appending(path: "GenACGT-FASTQ")]
            for folder in made { try fm.createDirectory(at: folder, withIntermediateDirectories: true); try Data("x".utf8).write(to: folder.appending(path: "made.bam")) }
            try Data("x".utf8).write(to: kit.appending(path: "S1_R1.fastq.gz"))
            // A build's file while it is written lies in the results root, Source itself for a kit with its results beside it.
            try Data("x".utf8).write(to: kit.appending(path: "Dante_GFX0000001_GRCh38_partial.bam"))
            #expect(InputScanner.scan(kit).flatMap(\.files).map(\.lastPathComponent) == ["S1_R1.fastq.gz"], "\(kit.lastPathComponent)")
        }
    }

    @Test func aSessionsResultsFollowItsKitsFolderAndWhatIsAlreadyThere() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "genacgt-session-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let kit = root.appending(path: "@kit"), results = root.appending(path: "Results")
        try fm.createDirectory(at: kit, withIntermediateDirectories: true)
        var session = WGSSession(id: UUID(), name: "kit", notes: "", createdAt: .now, updatedAt: .now,
                                 folders: [.input: FolderRef(role: .input, path: kit.path)])
        session.overrides[WGSSession.resultsPlaceKey] = WGSSession.besideSource
        // Beside Source: the kit's folder holds GenACGT-FASTQ, GenACGT-BAM… beside the lab's files.
        #expect(session.kitResultsFolder?.path == kit.path && session.resultsLayout?.folder(for: .bam37).path == kit.appending(path: "kit-GenACGT-BAM").path, "\(String(describing: session.kitResultsFolder?.path)) vs \(kit.path)")
        // An earlier GenACGT folder is kept, with its earlier names, until the person asks for the new layout.
        try fm.createDirectory(at: kit.appending(path: "GenACGT/BAM"), withIntermediateDirectories: true)
        #expect(session.kitResultsFolder?.lastPathComponent == "GenACGT" && session.resultsLayout?.plainNames == true)
        session.overrides[WGSSession.resultsLayoutKey] = WGSSession.newLayout
        #expect(session.kitResultsFolder?.path == kit.path && session.resultsLayout?.plainNames == false)
        session.overrides[WGSSession.resultsLayoutKey] = nil
        // A Results folder from Settings, with the reads inside it: the kit's own folder there, in the new layout.
        session.overrides[WGSSession.resultsPlaceKey] = nil
        session.folders[.output] = FolderRef(role: .output, path: results.path)
        let inside = results.appending(path: "PersonA-GFX0000001/GFX0000001_fastqs")
        session.folders[.input] = FolderRef(role: .input, path: inside.path)
        #expect(session.kitResultsFolder?.path == results.standardizedFileURL.appending(path: "PersonA-GFX0000001").path && session.resultsLayout?.plainNames == false, "\(String(describing: session.kitResultsFolder?.path))")
        // Reads elsewhere: a folder named after the source folder; earlier stage folders there are kept.
        session.folders[.input] = FolderRef(role: .input, path: "/Volumes/Lab/K1")
        #expect(session.kitResultsFolder?.lastPathComponent == "K1" && session.resultsLayout?.plainNames == false)
        try fm.createDirectory(at: results.appending(path: "K1/BAM"), withIntermediateDirectories: true)
        #expect(session.resultsLayout?.plainNames == true)
    }
}

@Suite("Results folders carry the kit's name")
struct KitNumberFolderTests {
    @Test func newKitFoldersNameTheKit() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "kitnum-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = ResultsLayout.inKitFolder(root, forceNew: false, kit: "@6543 210/x")
        #expect(layout.kit == "6543210x")
        #expect(layout.folderName(for: .bam37) == "6543210x-GenACGT-BAM" && layout.folderName(for: .yfull) == "6543210x-GenACGT-YFull")
        #expect(ResultsLayout.isPrefixedName("6543210-GenACGT-BAM") && ResultsLayout.isPrefixedName("GenACGT-FASTQ") && !ResultsLayout.isPrefixedName("GenACGT-notes") && !ResultsLayout.isPrefixedName("x-GenACGT-notes"))
        // A kit that already has an unnamed folder keeps that style for every kind.
        try FileManager.default.createDirectory(at: root.appending(path: "GenACGT-BAM"), withIntermediateDirectories: true)
        #expect(layout.folderName(for: .bam37) == "GenACGT-BAM" && layout.folderName(for: .fastq) == "GenACGT-FASTQ")
        // One the person renamed fixes the style, whatever the kit is called later.
        let other = FileManager.default.temporaryDirectory.appending(path: "kitnum2-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other.appending(path: "111-GenACGT-FASTQ"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        #expect(ResultsLayout.inKitFolder(other, forceNew: false, kit: "222").folderName(for: .bam37) == "111-GenACGT-BAM")
        #expect(RunFolders(results: root, scratch: root, kit: "654321").folder(for: .cram).lastPathComponent == "GenACGT-CRAM")
    }
}

@Suite("Panel regions and the time left")
struct PanelRegionTests {
    @Test func neighbouringPositionsBecomeOneRange() {
        let chunk = [("chrM", 1), ("chrM", 2), ("chrM", 3), ("chrM", 9), ("chrY", 5), ("chrY", 6)]
        #expect(MicroarrayExport.regionLines(chunk) == ["chrM\t1\t3", "chrM\t9", "chrY\t5\t6"])
    }

    @Test func aStepTimedByItselfIsNotGuessedFromItsNeighbour() {
        // Panel step (weight 60) at 33 of 34 after 420 s, then two whole-genome steps (600 each).
        let guess = ProgressEstimator(weights: [1, 60, 600, 600])
        #expect((guess.estimate(index: 1, stepElapsed: 420, stepFraction: 33.0 / 34, completedSeconds: 1).total ?? 0) > 3_600)
        let own = ProgressEstimator(weights: [1, 60, 600, 600], ownRate: [false, false, true, true])
        #expect(own.estimate(index: 1, stepElapsed: 420, stepFraction: 33.0 / 34, completedSeconds: 1).total == nil)
        // Inside a genome step the other genome step follows its pace.
        let during = own.estimate(index: 2, stepElapsed: 300, stepFraction: 0.1, completedSeconds: 500)
        #expect(during.step != nil && during.total != nil && abs(during.total! - (2_700 + 3_000)) < 1)
        // A step this Mac has timed is known.
        let timed = ProgressEstimator(weights: [1, 60, 600], learned: [nil, nil, 0.5], ownRate: [false, false, true])
        #expect(timed.estimate(index: 1, stepElapsed: 100, stepFraction: 0.5, completedSeconds: 1).total != nil)
    }
}

@Suite("A failed run said plainly")
struct RunFailureTests {
    @Test func knownMessagesAreExplained() {
        let raw = "samtools stopped with code 1: samtools view: Random alignment retrieval only works for indexed SAM.gz, BAM or CRAM files."
        #expect(RunFailure.explain(raw)?.what.hasPrefix("The file has no index") == true)
        #expect(RunFailure.explain("No space left on device")?.what == "The disk is full.")
        #expect(RunFailure.explain("something nobody knew") == nil)
        let gone = "[mpileup] failed to open /Kits/x.cram: No such file or directory"
        #expect(RunFailure.explain(gone)?.what.hasPrefix("A file this run reads is not on this Mac") == true)
        #expect(RunFailure.explain("Failed to read from standard input: unknown file type") == nil)
    }

    @Test func aReportCarriesNoNames() {
        let raw = "samtools stopped with code 1: [E::hts_open] Failed to open /Volumes/Kits/@PersonL/MyHeritage_GRC999000002.cram for kit 6543210123"
        let report = RunFailure.report(title: "Cut Haplogroup Data (Y and MT)", raw: raw, appVersion: "1.0", system: "27.2")
        #expect(!report.contains("Kaysen") && !report.contains("4TB") && !report.contains("GRC999000002") && !report.contains("6543210123"))
        #expect(report.contains("<file>.cram") && report.contains("Cut Haplogroup Data (Y and MT)") && report.contains("Failed to open"))
    }
}

extension LabFileChecksTests {
    @Test func theCacheCanGoAndTheIndexComesBack() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "genacgt-idx-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        SharedVault.begin()
        defer { SharedVault.end() }
        FileResults.vault = try SessionVault(url: folder.appending(path: "vault.sqlite"))
        defer { FileResults.vault = nil }
        let file = folder.appending(path: "kit.cram")
        try Data("cram".utf8).write(to: file)
        let index = HaplogroupFinder.cachedIndexURL(for: file)
        try FileManager.default.createDirectory(at: HaplogroupFinder.indexCache, withIntermediateDirectories: true)
        let body = Data((0..<5000).map { UInt8($0 % 7) })
        try body.write(to: index)
        defer { try? FileManager.default.removeItem(at: index) }
        HaplogroupFinder.keepIndex(index, for: file)
        try FileManager.default.removeItem(at: index)
        #expect(HaplogroupFinder.restoreIndex(for: file, to: index))
        #expect(try Data(contentsOf: index) == body)
        // The same bytes with another date (a copy back from cold storage): its index still.
        try FileManager.default.removeItem(at: index)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: file.path)
        #expect(HaplogroupFinder.restoreIndex(for: file, to: index))
        // A changed file (another build of the same size): the kept copy is not of it.
        try FileManager.default.removeItem(at: index)
        try Data("CRAM".utf8).write(to: file)
        #expect(!HaplogroupFinder.restoreIndex(for: file, to: HaplogroupFinder.cachedIndexURL(for: file)))
    }

    @Test func aKitDeletedWithItsResultsLeavesNothingAndOrphanIndexesGo() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "genacgt-del-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        let source = folder.appending(path: "Kit", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = try SessionVault(url: folder.appending(path: "vault.sqlite"))
        let kept = try vault.createSession(name: "Kept"), gone = try vault.createSession(name: "Gone")
        let keptSource = folder.appending(path: "Other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: keptSource, withIntermediateDirectories: true)
        try vault.setFolder(source, role: .input, for: gone.id)
        try vault.setFolder(keptSource, role: .input, for: kept.id)
        let lab = source.appending(path: "kit.cram"), other = keptSource.appending(path: "other.cram")
        try Data("a".utf8).write(to: lab)
        try Data("b".utf8).write(to: other)
        try vault.setFileResult("stats", Data("s".utf8), for: lab)
        try vault.setFileResult("index", Data("i".utf8), for: lab)
        try vault.setFileResult("index", Data("j".utf8), for: other)
        // Deleted and its results kept: they come back if it is added again.
        try vault.delete(gone.id)
        #expect(try vault.fileResult("stats", for: lab) != nil)
        // No kit holds the file and it is gone: its index goes at launch; the other kit's stays.
        try FileManager.default.removeItem(at: lab)
        #expect(try vault.removeOrphanIndexes() == 1)
        #expect(try vault.fileResult("index", for: other) != nil)
        // Deleted with its results: nothing of its files is left.
        try vault.setFileResult("stats", Data("t".utf8), for: other)
        try vault.delete(kept.id, results: true)
        #expect(try vault.fileResult("stats", for: other) == nil)
        #expect(try vault.fileResult("index", for: other) == nil)
    }
}

@Suite("Genotek VCF to 23andMe v5")
struct ChipConverterTests {
    @Test func aSmallVCFBecomesTheV5File() throws {
        let panel = SNPPanel(name: "v5", build: .grch37, snps: [
            .init(rsid: "rs1", chrom: "1", position: 100), .init(rsid: "rs2", chrom: "1", position: 200),
            .init(rsid: "rs3", chrom: "X", position: 50), .init(rsid: "i7", chrom: "MT", position: 311), .init(rsid: "rs9", chrom: "2", position: 5)])
        let vcf = """
        ##fileformat=VCFv4.2
        ##source=Genotek
        ##reference=hg19
        #CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\tFORMAT\tkit
        chr1\t100\trs1\tA\tG\t.\t.\t.\tGT\t0/1
        chr1\t200\trs2\tT\tC\t.\t.\t.\tGT\t0/0
        chrX\t50\trs3\tC\tT\t.\t.\t.\tGT\t1/1
        chrM\t313\t.\tC\tT\t.\t.\t.\tGT\t1
        chr2\t5\trs9\tAT\tA\t.\t.\t.\tGT\t0/1

        """
        let out = try #require(ChipConverter.twentyThreeAndMeV5(fromVCF: vcf, panel: panel, source: "kit.vcf", date: Date(timeIntervalSince1970: 0)))
        let rows = out.text.split(separator: "\n").filter { !$0.hasPrefix("#") }.map { $0.split(separator: "\t").map(String.init) }
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0[0], $0[3]) })
        #expect(byID["rs1"] == "AG" && byID["rs2"] == "TT" && byID["rs3"] == "TT")
        // Genotek's chrM 313 is rCRS 311; an indel is no call; a SNP the VCF lacks is no call.
        #expect(byID["i7"] == "T" && byID["rs9"] == "--")
        #expect(out.summary.sex == .female && out.vcfSites == 5)
    }

    @Test func theRealKitAgreesWithTheFileMadeBefore() throws {
        let kit = URL(fileURLWithPath: "/Volumes/Kits/PersonM-daughter-ez1234")
        let vcfURL = kit.appending(path: "ez1234.vcf"), before = kit.appending(path: "ez1234_23andme_V5.txt")
        let manifest = URL(fileURLWithPath: "BundledResources/manifests/23andMe_v5_GRCh37.tsv.gz")
        guard FileManager.default.fileExists(atPath: vcfURL.path), FileManager.default.fileExists(atPath: manifest.path),
              let vcf = try? String(contentsOf: vcfURL, encoding: .utf8), let old = try? String(contentsOf: before, encoding: .utf8),
              let text = Gzip.text(of: manifest) else { return }
        let out = try #require(ChipConverter.twentyThreeAndMeV5(fromVCF: vcf, panel: SNPPanel.parse(text, name: "v5"), source: "ez1234.vcf"))
        func table(_ text: String) -> [String: String] {
            var t: [String: String] = [:]
            for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
                let f = line.split(separator: "\t").map(String.init)
                if f.count >= 4 { t["\(f[1]):\(f[2])"] = f[3] }
            }
            return t
        }
        let mine = table(out.text), theirs = table(old)
        var same = 0, differ = 0, onlyMine = 0, onlyTheirs = 0
        for (key, value) in theirs {
            let m = mine[key] ?? "--"
            // The file made before writes a heterozygote in either order (TC, CA); 23andMe's own are in letter order.
            if m == String(value.sorted()) || m == value { same += 1 } else if value == "--" { onlyMine += 1 } else if m == "--" { onlyTheirs += 1 } else { differ += 1 }
        }
        // The VCF holds no line for about 22,000 SNPs the file made before has a genotype at: no call here, not a guess.
        print("CONVERT mine \(mine.count) theirs \(theirs.count) same \(same) differ \(differ) onlyMine \(onlyMine) onlyTheirs \(onlyTheirs)")
        #expect(Double(differ) / Double(max(1, theirs.count)) < 0.01)
    }
}

@Suite("Lab files put in a folder")
struct LabFolderTests {
    @Test func looseBigFilesGoUnderTheKitsName() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "labfolder-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "PersonL-GenACGT-YFull"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // A note and a small file alone are no delivery.
        try Data("note".utf8).write(to: root.appending(path: "notes.txt"))
        #expect(LabFolder.moves(in: root, name: "@PersonL").isEmpty)
        // A big read: it goes, with the files named after it; other loose files (the note), hidden files and folders stay.
        let big = root.appending(path: "lab.cram")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 60_000_000)
        try handle.close()
        try Data().write(to: root.appending(path: ".DS_Store"))
        // Just written: the delivery may still be arriving, so nothing moves yet.
        #expect(LabFolder.moves(in: root, name: "@PersonL").isEmpty)
        let later = Date.now.addingTimeInterval(300)
        let moves = LabFolder.moves(in: root, name: "@PersonL", now: later)
        #expect(Set(moves.map { $0.from.lastPathComponent }) == ["lab.cram"])
        #expect(moves.allSatisfy { $0.to.deletingLastPathComponent().lastPathComponent == "PersonL" })
        #expect(LabFolder.moves(in: root, name: "@", now: later).isEmpty)
        // A file still being downloaded beside them (Chrome's): moving it would break the download, so nothing moves.
        try Data("half".utf8).write(to: root.appending(path: "lab.crai.crdownload"))
        #expect(LabFolder.moves(in: root, name: "@PersonL", now: later).isEmpty)
    }
}

@Suite("Lab files already in the kit's folder")
struct LabFolderNestingTests {
    @Test func aSourceNamedLikeTheKitIsNotTuckedDeeper() throws {
        let outer = FileManager.default.temporaryDirectory.appending(path: "labnest-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        let root = outer.appending(path: "X000001-2", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outer) }
        let big = root.appending(path: "lab.cram")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 60_000_000)
        try handle.close()
        let later = Date.now.addingTimeInterval(300)
        #expect(LabFolder.moves(in: root, name: "X000001-2", now: later).isEmpty)
        // The folder above, where the file is not yet in the kit's folder, still tucks (a different name).
        #expect(LabFolder.moves(in: outer, name: "X000001-2", now: later).isEmpty)   // nothing loose there
    }
}

@Suite("Step speeds kept for the next run")
struct StepSpeedBookTests {
    @Test func theMedianOfThisChipsRunsIsUsed() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "stepspeeds-\(UUID().uuidString.prefix(8)).json")
        defer { try? FileManager.default.removeItem(at: file) }
        StepSpeedBook.record([.init(title: "Call the whole genome's variants", weight: 100, seconds: 1_000),
                              .init(title: "Index", weight: 1, seconds: 1)], chip: "M5", in: file)
        StepSpeedBook.record([.init(title: "Call the whole genome's variants", weight: 50, seconds: 300)], chip: "M5", in: file)
        StepSpeedBook.record([.init(title: "Call the whole genome's variants", weight: 10, seconds: 900)], chip: "M1", in: file)
        let entries = StepSpeedBook.read(file)
        let learned = StepSpeedBook.learned(titles: ["Call the whole genome's variants", "Index", "Other"], chip: "M5", entries: entries)
        // Rates 10 and 6 s per unit: the median of two is the upper one; a one-second step is not kept; another chip's is not used.
        #expect(learned[0] == 10 && learned[1] == nil && learned[2] == nil)
        #expect(entries.count == 3)
    }
}

@Suite("Made files found by name")
struct MadeFileTests {
    @Test func aGenACGTNameIsTold() {
        let bam = MadeFile.classify("PersonI_Nebula_NG00000001_GRCh38_35.2x.bam")
        #expect(bam?.stage == .bam37 && bam?.assembly == "GRCh38" && bam?.coverage == 35.2)
        #expect(bam?.companions == ["PersonI_Nebula_NG00000001_GRCh38_35.2x.bam.bai"])
        #expect(MadeFile.classify("X_Lab_K_T2T_40.5x.bam")?.stage == .bamT2T)
        #expect(MadeFile.classify("X_Lab_K_T2T-YMT_40.5x.bam")?.stage == .yfull)
        #expect(MadeFile.classify("X_Lab_K_GRCh37_70.6x.cram")?.stage == .cram)
        #expect(MadeFile.classify("X_Lab_K_GRCh37_70.6x.GEDmatch.txt")?.companions == ["X_Lab_K_GRCh37_70.6x.GEDmatch.txt.zip"])
        #expect(MadeFile.classify("X_Lab_K_GRCh37_70.6x.genome.vcf.gz")?.stage == .export)
        // A FASTQ made from a BAM or CRAM: FASTQ where a build stands (the M1, 26 November 2026).
        let fastq = MadeFile.classify("Alex-KIT0001_Dante_KIT0001_FASTQ_17.5x.R1.fastq.gz")
        #expect(fastq?.stage == .fastq && fastq?.assembly == "FASTQ" && fastq?.coverage == 17.5)
        #expect(fastq?.companions == ["Alex-KIT0001_Dante_KIT0001_FASTQ_17.5x.R2.fastq.gz"])
        #expect(MadeFile.classify("Alex-KIT0001_Dante_KIT0001_FASTQ_17.5x.R2.fastq.gz") == nil)  // the mate goes with R1
        let picked = MadeFile.classify("X_Lab_K_T2T-hg_NAx.R1.fastq.gz")
        #expect(picked?.stage == .fastqHG && picked?.companions == ["X_Lab_K_T2T-hg_NAx.R2.fastq.gz"])
        #expect(MadeFile.classify("X_FASTQ.R1.fastq.gz") == nil)  // no coverage part: a name of someone else's
    }

    @Test func aLabsFileIsNot() {
        #expect(MadeFile.classify("OK_NG00000001-T2T.cram") == nil)
        #expect(MadeFile.classify("GFX0000002.bam") == nil)
        #expect(MadeFile.classify("123456.cram") == nil)
        #expect(MadeFile.classify("ez1234_23andme_V5.txt") == nil)
    }
}

@Suite("Phone updates")
struct PhoneUpdatesTests {
    /// Every message says first what the run makes (20 December 2026, the person's wish).
    @Test func theMessageSaysWhatIsMade() {
        #expect(PhoneUpdates.label(kind: .align, kit: "DN000001", title: "Build GRCh38 with minibwa", build: "38")
                == "GenACGT: Make 38 BAM · DN000001 · Build GRCh38 with minibwa")
        #expect(PhoneUpdates.label(kind: .alignT2T, kit: nil, title: "Build T2T with minibwa", build: "T2T") == "GenACGT: Make T2T BAM · Build T2T with minibwa")
        #expect(PhoneUpdates.label(kind: .cram, kit: nil, title: "Archive as CRAM") == "GenACGT: Make CRAM · Archive as CRAM")
        #expect(PhoneUpdates.product(.unalign) == "FASTQ")
    }

    /// A run under five minutes in all is told once, at its end, with how long it took; a longer one at its start and quarters.
    @Test func aShortRunIsToldOnlyAtItsEnd() {
        let t0 = Date(timeIntervalSince1970: 0)
        var short = PhoneUpdates(now: t0, timeZone: TimeZone(identifier: "UTC")!)
        #expect(short.tick(title: "CRAM · x", fraction: 0.1, remaining: 120, now: t0 + 10) == nil)
        #expect(short.tick(title: "CRAM · x", fraction: 0.6, remaining: 50, now: t0 + 70) == nil)
        #expect(PhoneUpdates.finished("CRAM · x", status: .succeeded, elapsed: 130, failure: nil) == "Done: CRAM · x, 2 min")
        var long = PhoneUpdates(now: t0, timeZone: TimeZone(identifier: "UTC")!)
        #expect(long.tick(title: "BAM · x", fraction: 0.01, remaining: 2400, now: t0 + 10)?.hasPrefix("Started: BAM · x") == true)
    }

    @Test func aMessageForEachQuarter() {
        var updates = PhoneUpdates(now: Date(timeIntervalSince1970: 0), timeZone: TimeZone(identifier: "UTC")!)
        // The first time the run knows its time, the start is said with when it will be ready.
        #expect(updates.tick(title: "Build", fraction: 0.1, remaining: 3000, now: Date(timeIntervalSince1970: 10))
                == "Started: Build. Ready around 00:50 (about 50 min). Best to keep the Mac free until then. Next message at every quarter, and when it is done.")
        #expect(updates.tick(title: "Build", fraction: 0.26, remaining: 2520, now: Date(timeIntervalSince1970: 20)) == "Build: 25%, ready around 00:42 (about 42 min left)")
        #expect(updates.tick(title: "Build", fraction: 0.30, remaining: 2400, now: Date(timeIntervalSince1970: 30)) == nil)
        // A jump over a quarter says the quarter it reached, once.
        #expect(updates.tick(title: "Build", fraction: 0.8, remaining: nil, now: Date(timeIntervalSince1970: 40)) == "Build: 75%")
    }

    @Test func noMessageWhenTheTimeIsNotKnown() {
        var updates = PhoneUpdates(now: Date(timeIntervalSince1970: 0), timeZone: TimeZone(identifier: "UTC")!)
        #expect(updates.tick(title: "Build", fraction: 0, remaining: nil, now: Date(timeIntervalSince1970: 5)) == nil)
    }

    @Test func readinessIsToldAsAClockTime() {
        let utc = TimeZone(identifier: "UTC")!
        let noon = Date(timeIntervalSince1970: 12 * 3600)
        #expect(PhoneUpdates.readyAt(2 * 3600, now: noon, in: utc) == "around 14:00")
        #expect(PhoneUpdates.readyAt(14 * 3600, now: noon, in: utc) == "around 02:00 tomorrow")
        #expect(PhoneUpdates.readyAt(40 * 3600, now: noon, in: utc) == "around 04:00 on Saturday")
    }

    @Test func aStandstillIsSaidOnce() {
        var updates = PhoneUpdates(now: Date(timeIntervalSince1970: 0), stallAfter: 600)
        #expect(updates.tick(title: "Build", fraction: 0.1, remaining: nil, now: Date(timeIntervalSince1970: 10)) == nil)
        #expect(updates.tick(title: "Build", fraction: 0.1, remaining: nil, now: Date(timeIntervalSince1970: 700))?.contains("has not moved") == true)
        #expect(updates.tick(title: "Build", fraction: 0.1, remaining: nil, now: Date(timeIntervalSince1970: 900)) == nil)
    }

    @Test func durationsRead() {
        #expect(PhoneUpdates.duration(50) == "50 s")
        #expect(PhoneUpdates.duration(2520) == "42 min")
        #expect(PhoneUpdates.duration(5400) == "1 h 30 min")
        #expect(PhoneUpdates.duration(7200) == "2 h")
    }
}


@Suite("Panel liftover leaves the mitochondrion")
struct PanelMTLiftTests {
    @Test func theMitochondrionKeepsItsPositions() throws {
        // A chain that moves chrM by 100 (hg19's chrM against rCRS): the panel's MT sites must not follow it.
        let chain = ChainFile(text: "chain 100 chrM 16571 + 0 16571 chrM 16569 + 100 16569 1\n16471\n")
        let panel = SNPPanel(name: "p", build: .grch37, snps: [.init(rsid: "mt1", chrom: "MT", position: 1000), .init(rsid: "a1", chrom: "1", position: 5)])
        let result = try #require(panel.manifest(for: .grch38, chain: chain))
        let mt = try #require(result.manifest.sites.first { $0.rsid == "mt1" })
        #expect(mt.position == 1000 && mt.outputPosition == 1000 && mt.chrom == "MT")
    }
}

@Suite("Step speed keys")
struct StepSpeedKeyTests {
    @Test func aStepIsTheSameForEveryKit() {
        #expect(StepSpeedBook.key("Realign PersonA_Dante_GFX0000001_GRCh37-hg19_NAx.cram with minibwa (unsorted BAM)")
                == StepSpeedBook.key("Realign PersonF_tellmeGen_UL_GRCh38_38.6x.bam with minibwa (unsorted BAM)"))
        #expect(StepSpeedBook.key("Align S1_L001_R1.fastq.gz with bwa mem (lane 2 of 4)") == StepSpeedBook.key("Align other.fastq.gz with bwa mem (lane 1 of 1)"))
        #expect(StepSpeedBook.key("Sort by position") == "Sort by position")
    }
}

@Suite("Database location")
struct StepSpeedScalingTests {
    @Test func anotherChipsRateIsScaledByTheCores() {
        let entries = [StepSpeedBook.Entry(title: "Group pairs and write FASTQ in parts side by side", chip: "M1 Pro", rate: 1.5, date: .now, cores: 10),
                       StepSpeedBook.Entry(title: "Join the parts into R1 and R2", chip: "M1 Pro", rate: 0.2, date: .now, cores: nil)]
        let titles = ["Group pairs and write FASTQ in parts side by side", "Join the parts into R1 and R2", "Other"]
        // No cores given, or the entry has none: nothing is guessed.
        #expect(StepSpeedBook.learned(titles: titles, chip: "M5 Pro", entries: entries).allSatisfy { $0 == nil })
        let scaled = StepSpeedBook.learned(titles: titles, chip: "M5 Pro", cores: 18, entries: entries)
        // By the cores and by each core's speed: an M5 Pro core does 1.75 an M1 Pro's work.
        #expect(abs((scaled[0] ?? 0) - 1.5 * 10 / 18 / ChipSpeed.factor("M5 Pro")) < 1e-9 && scaled[1] == nil && scaled[2] == nil)
        // The chip's own measure is used as it is.
        let own = entries + [StepSpeedBook.Entry(title: titles[0], chip: "M5 Pro", rate: 0.7, date: .now, cores: 18)]
        #expect(StepSpeedBook.learned(titles: titles, chip: "M5 Pro", cores: 18, entries: own)[0] == 0.7)
        // A step this chip timed says how it runs against the carry: a step it never ran takes the same correction.
        let other = "Join the parts into R1 and R2"
        let both = [StepSpeedBook.Entry(title: titles[0], chip: "M1 Pro", rate: 1.5, date: .now, cores: 10),
                    StepSpeedBook.Entry(title: other, chip: "M1 Pro", rate: 0.4, date: .now, cores: 10),
                    StepSpeedBook.Entry(title: titles[0], chip: "M5 Pro", rate: 2 * 1.5 * 10 / 18 / ChipSpeed.factor("M5 Pro"), date: .now, cores: 18)]
        let corrected = StepSpeedBook.learned(titles: [other], chip: "M5 Pro", cores: 18, entries: both)[0] ?? 0
        #expect(abs(corrected - 2 * 0.4 * 10 / 18 / ChipSpeed.factor("M5 Pro")) < 1e-9)
    }
}

struct StepSpeedModeTests {
    @Test func stepsTimedInTurboAreNeverUsed() {
        let title = "Group pairs and write FASTQ in parts side by side"
        let entries = [StepSpeedBook.Entry(title: title, chip: "M1 Pro", rate: 1.5, date: .now, cores: 10, mode: "turbo"),
                       StepSpeedBook.Entry(title: title, chip: "M1 Pro", rate: 1.8, date: .now, cores: 10, mode: "standard")]
        #expect(StepSpeedBook.learned(titles: [title], chip: "M1 Pro", entries: entries)[0] == 1.8)
        // Another chip's, scaled by the cores; Turbo's alone are none.
        #expect(abs((StepSpeedBook.learned(titles: [title], chip: "M5 Pro", cores: 18, entries: entries)[0] ?? 0) - 1.8 * 10 / 18 / ChipSpeed.factor("M5 Pro")) < 1e-9)
        #expect(StepSpeedBook.learned(titles: [title], chip: "M1 Pro", entries: [entries[0]])[0] == nil)
        // Steps timed before the modes were told apart count when nothing names the mode.
        #expect(StepSpeedBook.learned(titles: [title], chip: "M1 Pro", entries: [StepSpeedBook.Entry(title: title, chip: "M1 Pro", rate: 1.2, date: .now, cores: 10)])[0] == 1.2)
    }

    @Test func aStepIsRecordedInTheModeRunsTakeNow() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "GenACGTTests-steps-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        StepSpeedBook.record([SpeedRun.StepTime(title: "Sort", weight: 2, seconds: 60)], chip: "M1 Pro", cores: 10, in: url)
        #expect(StepSpeedBook.read(url).map(\.mode) == ["standard"])
    }
}

struct DatabaseLocationTests {
    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "dbloc-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func theEarlierNameBecomesTheCurrentOne() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["SessionVault.sqlite", "SessionVault.sqlite-wal"] { try "x".write(to: dir.appending(path: name), atomically: true, encoding: .utf8) }
        #expect(DatabaseLocation.renameEarlier(in: dir))
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "GenACGTAllkitsinfo.sqlite").path))
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "GenACGTAllkitsinfo.sqlite-wal").path))
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "SessionVault.sqlite").path))
        // Run again, or with the current one there already: nothing happens.
        #expect(!DatabaseLocation.renameEarlier(in: dir))
    }

    @Test func theDatabaseGetsOneFolderOfItsOwn() {
        let chosen = URL(fileURLWithPath: "/Volumes/Disk/Backups", isDirectory: true)
        // The rule for every kind of data: <chosen>/GenACGT/Kits.
        #expect(DatabaseLocation.folder(in: chosen).path == "/Volumes/Disk/Backups/GenACGT/Kits")
        // A folder already called so is the one used, not a second inside it.
        #expect(DatabaseLocation.folder(in: DatabaseLocation.folder(in: chosen)).path == "/Volumes/Disk/Backups/GenACGT/Kits")
        // A folder the person picked as GenACGT itself holds Kits directly.
        let named = URL(fileURLWithPath: "/Users/me/Documents/GenACGT", isDirectory: true)
        #expect(DatabaseLocation.folder(in: named).path == "/Users/me/Documents/GenACGT/Kits")
        #expect(DatabaseLocation.place("Reference", in: named).path == "/Users/me/Documents/GenACGT/Reference")
        #expect(DatabaseLocation.place("Reference", in: chosen).path == "/Volumes/Disk/Backups/GenACGT/Reference")
    }

    @Test func aMoveCopiesAndChecksTheDatabase() throws {
        let dir = try folder(), there = try folder()
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: there) }
        let source = dir.appending(path: DatabaseLocation.fileName)
        let vault = try SessionVault(url: source)
        _ = try vault.createSession(name: "Kit one")
        let target = there.appending(path: DatabaseLocation.fileName)
        try DatabaseLocation.copy(from: source, to: target)
        #expect(try SessionVault(url: target).allSessions().map(\.name) == ["Kit one"])
        // It never replaces a database that is there.
        #expect(throws: DatabaseLocation.MoveError.self) { try DatabaseLocation.copy(from: source, to: target) }
    }

    @Test func aSyncedFolderIsRecognised() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(DatabaseLocation.syncService(of: home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/Kits")) == "iCloud Drive")
        #expect(DatabaseLocation.syncService(of: home.appending(path: "Library/CloudStorage/GoogleDrive-me@x.com/My Drive")) == "Google Drive")
        #expect(DatabaseLocation.syncService(of: URL(fileURLWithPath: "/Volumes/External/GenACGT")) == nil)
    }
}

@Suite("Results carried to a CRAM")
struct CarryResultsTests {
    @Test func aCRAMTakesWhatItsBAMKept() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "carry-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        SharedVault.begin()
        defer { SharedVault.end() }
        FileResults.vault = try SessionVault(url: folder.appending(path: "vault.sqlite"))
        defer { FileResults.vault = nil; try? FileManager.default.removeItem(at: folder) }
        let bam = folder.appending(path: "kit_GRCh38_30x.bam"), cram = folder.appending(path: "kit_GRCh38_30x.cram")
        try Data(repeating: 1, count: 4000).write(to: bam)
        try Data(repeating: 2, count: 2500).write(to: cram)
        FileResults.write("health", Data("report".utf8), for: bam)
        FileResults.write("stats", Data("bam stats".utf8), for: bam)
        FileResults.write("stats", Data("cram stats".utf8), for: cram)
        let carried = FileResults.carry(["stats", "haplogroups", "health", "pharmcat"], from: bam, to: cram)
        #expect(carried == ["health"])
        #expect(FileResults.read("health", for: cram) == Data("report".utf8))
        // What the CRAM has already is never replaced, and a second carry copies nothing.
        #expect(FileResults.read("stats", for: cram) == Data("cram stats".utf8))
        #expect(FileResults.carry(["stats", "health"], from: bam, to: cram).isEmpty)
    }
}
