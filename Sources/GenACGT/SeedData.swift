import Foundation
import GenACGTKit

/// Sample data for snapshots: APP_SEED=1 with APP_STORE in /tmp fills an empty
/// store with sessions whose folders sit in /tmp/GenACGT-seed. The ready session
/// holds a small synthetic genome and is aligned for real, so the run history
/// and the export sheet show what a person sees after their first run.
enum SeedData {
    static let root = URL(fileURLWithPath: "/tmp/GenACGT-seed", isDirectory: true)

    static func insertIfRequested(into model: AppModel) {
        guard ProcessInfo.processInfo.environment["APP_SEED"] == "1" else { return }
        guard Store.isOverridden else {
            print("APP_SEED ignored: APP_STORE must be a file in /tmp")
            return
        }
        guard model.sessions.isEmpty else { return }
        let vault = model.vault
        // APP_SEED_KIT=<folder in /tmp>: one session with that folder as Source, to see a real kit's page (a copy of it).
        if let kit = ProcessInfo.processInfo.environment["APP_SEED_KIT"], Store.isTemporary(URL(fileURLWithPath: kit)) {
            do {
                let session = try vault.createSession(name: URL(fileURLWithPath: kit).lastPathComponent)
                try vault.setFolder(URL(fileURLWithPath: kit, isDirectory: true), role: .input, for: session.id)
                model.reload()
            } catch {
                print("APP_SEED_KIT failed: \(error)")
            }
            return
        }
        // APP_SEED_FAMILY=1: a made-up family and three other kinds of test, named by number, to look at the pages with.
        if ProcessInfo.processInfo.environment["APP_SEED_FAMILY"] == "1" {
            do {
                try? FileManager.default.removeItem(at: root)
                let genome = try SyntheticGenome.write(to: root.appending(path: "Family", directoryHint: .isDirectory))
                let folder = genome.reads[0].deletingLastPathComponent()
                func kit(_ name: String, _ facts: [KitCard.Fact]) throws {
                    let session = try vault.createSession(name: name)
                    try vault.setFolder(folder, role: .input, for: session.id)
                    try vault.setKitCard(session.id, KitCard(facts: facts))
                }
                typealias F = KitCard.Fact
                try kit("Test 1", [F(key: .lab, value: "Nebula", source: "typed"), F(key: .kitID, value: "NG00000001", source: "typed"),
                    F(key: .sourceBuild, value: "GRCh38", source: "@SQ"), F(key: .coverage, value: "31.2x", source: "statistics"),
                    F(key: .yCoverage, value: "15.4x", source: "statistics"), F(key: .sex, value: ChromosomalSex.male.title, source: "statistics"),
                    F(key: .yHaplogroup, value: "R-FGC5494", source: "YFull"), F(key: .mtHaplogroup, value: "H1a1", source: "YFull MTree"),
                    F(key: .haploBuild, value: "GRCh38", source: "the lab's file")])
                try kit("Test 2", [F(key: .lab, value: "Nebula", source: "typed"), F(key: .kitID, value: "NG00000002", source: "typed"),
                    F(key: .sourceBuild, value: "GRCh38", source: "@SQ"), F(key: .coverage, value: "29.8x", source: "statistics"),
                    F(key: .yCoverage, value: "14.7x", source: "statistics"), F(key: .sex, value: ChromosomalSex.male.title, source: "statistics"),
                    F(key: .yHaplogroup, value: "R-FGC5494", source: "YFull"), F(key: .mtHaplogroup, value: "K1a4a1", source: "YFull MTree"),
                    F(key: .haploBuild, value: "GRCh38", source: "the lab's file")])
                try kit("Test 3 low pass", [F(key: .lab, value: "MyHeritage", source: "@RG SM pattern"), F(key: .kitID, value: "GRC999000001", source: "@RG SM"),
                    F(key: .testType, value: KitCard.lowPassTest, source: "the lab's reads at 2.0x, under 5x"),
                    F(key: .instrument, value: "Ultima UG 100", source: "@RG PL ULTIMA"), F(key: .sourceBuild, value: "GRCh37", source: "@SQ"),
                    F(key: .coverage, value: "2.0x", source: "statistics"), F(key: .yCoverage, value: "0.9x", source: "statistics"),
                    F(key: .sex, value: ChromosomalSex.male.title, source: "statistics"),
                    F(key: .yHaplogroup, value: "R-FGC5494", source: "YFull"), F(key: .mtHaplogroup, value: "H1a1", source: "YFull MTree")])
                try kit("Test 4 Big Y", [F(key: .lab, value: "FamilyTreeDNA", source: "the BAM's @PG"), F(key: .kitID, value: "N123456", source: "typed"),
                    F(key: .testType, value: "Big Y-700", source: "a Y-only BAM from FTDNA, reads 150 bp"),
                    F(key: .sourceBuild, value: "GRCh38", source: "@SQ"), F(key: .yCoverage, value: "38.0x", source: "statistics"),
                    F(key: .yHaplogroup, value: "R-FGC5494", source: "YFull")])
                try kit("Test 5 skull", [F(key: .lab, value: "DNK-Nasledie", source: "the lab's report"), F(key: .kitID, value: "X000001-2", source: "the lab's file names"),
                    F(key: .testType, value: "Capture · 1240K", source: "the lab's report (brg3.txt)"),
                    F(key: .material, value: "Skull (petrous part)", source: "the lab's report (brg3.txt)"),
                    F(key: .sourceBuild, value: "GRCh37", source: "@SQ"), F(key: .sex, value: ChromosomalSex.male.title, source: "the lab's report"),
                    F(key: .yHaplogroup, value: "R1b1a1b", source: "the lab's report"), F(key: .mtHaplogroup, value: "U5a1", source: "the lab's report")])
                try kit("Test 6 woman", [F(key: .lab, value: "Nebula", source: "typed"), F(key: .kitID, value: "NG00000006", source: "typed"),
                    F(key: .sourceBuild, value: "GRCh38", source: "@SQ"), F(key: .coverage, value: "30.4x", source: "statistics"),
                    F(key: .sex, value: ChromosomalSex.female.title, source: "statistics"), F(key: .mtHaplogroup, value: "H2a1ah", source: "YFull MTree"),
                    F(key: .haploBuild, value: "GRCh38", source: "the lab's file")])
                // One person's four tests: a genome, a low pass, a Big Y and a chip, under one name.
                if ProcessInfo.processInfo.environment["APP_SEED_PERSON"] == "1" {
                    let person = F(key: .person, value: "AB", source: "typed")
                    for (name, facts) in [
                        ("AB genome", [F(key: .lab, value: "Sequencing.com", source: "typed"), F(key: .kitID, value: "SQ000007", source: "typed"),
                            F(key: .sourceBuild, value: "GRCh38", source: "@SQ"), F(key: .coverage, value: "33.6x", source: "statistics"),
                            F(key: .yCoverage, value: "16.5x", source: "statistics"), F(key: .sex, value: ChromosomalSex.male.title, source: "statistics"),
                            F(key: .yHaplogroup, value: "R-FGC5494", source: "YFull"), F(key: .mtHaplogroup, value: "H1a1", source: "YFull MTree"),
                            F(key: .health, value: "Good", source: "the reads")]),
                        ("AB low pass", [F(key: .lab, value: "MyHeritage", source: "@RG SM pattern"), F(key: .kitID, value: "GRC999000008", source: "@RG SM"),
                            F(key: .testType, value: KitCard.lowPassTest, source: "the lab's reads at 2.0x, under 5x"), F(key: .sourceBuild, value: "GRCh37", source: "@SQ"),
                            F(key: .coverage, value: "2.0x", source: "statistics"), F(key: .sex, value: ChromosomalSex.male.title, source: "statistics"),
                            F(key: .yHaplogroup, value: "R-L21", source: "YFull"), F(key: .mtHaplogroup, value: "H1a1", source: "YFull MTree")]),
                        ("AB Big Y", [F(key: .lab, value: "FamilyTreeDNA", source: "the BAM's @PG"), F(key: .kitID, value: "N123459", source: "typed"),
                            F(key: .testType, value: "Big Y-700", source: "a Y-only BAM from FTDNA, reads 150 bp"), F(key: .sourceBuild, value: "GRCh38", source: "@SQ"),
                            F(key: .yCoverage, value: "41.0x", source: "statistics"), F(key: .yHaplogroup, value: "R-FGC5494", source: "YFull")]),
                        ("AB chip", [F(key: .lab, value: "23andMe", source: "the file's header"), F(key: .kitID, value: "AB-v5", source: "typed"),
                            F(key: .testType, value: "Microarray · 23andMe v5", source: "the file's header"), F(key: .sourceBuild, value: "GRCh37", source: "the file's header"),
                            F(key: .sex, value: ChromosomalSex.male.title, source: "the chip"), F(key: .yChip, value: "R-L21", source: "YFull"), F(key: .mtChip, value: "H1a", source: "PhyloTree 17")]),
                    ] { try kit(name, facts + [person]) }
                }
            } catch { print("APP_SEED_FAMILY failed: \(error)") }
            model.reload()
            return
        }
        if ProcessInfo.processInfo.environment["APP_SEED_AT_WORK"] == "1" {
            do { try insertAtWork(vault) } catch { print("APP_SEED_AT_WORK failed: \(error)") }
            model.reload()
            return
        }
        do {
            try? FileManager.default.removeItem(at: root)
            let genome = try SyntheticGenome.write(to: root.appending(path: "HG002", directoryHint: .isDirectory))
            let results = root.appending(path: "HG002/results", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)

            let partial = try vault.createSession(name: "NA12878 pilot")
            try vault.setFolder(genome.reads[0].deletingLastPathComponent(), role: .input, for: partial.id)
            // Files made for the closed kit: shown when its row in Previous Kits unfolds.
            let base = root.appending(path: "HG002/results").path
            for (stage, assembly, name, size, deleted) in [(ArtifactStage.bam37, "GRCh37", "Nebula_NG00000001_GRCh37_31.2x.bam", Int64(68_400_000_000), true),
                                                          (.export, "GRCh37", "Nebula_NG00000001_GRCh37_31.2x.23andMe_v5.txt", 18_200_000, false),
                                                          (.cram, "GRCh37", "Nebula_NG00000001_GRCh37_31.2x.cram", 17_900_000_000, false),
                                                          (.fastqHG, "FASTQ-hg", "Nebula_NG00000001_FASTQ-hg_R1.fastq.gz", 1_400_000_000, false),
                                                          (.bamT2T, "T2T-hg", "Nebula_NG00000001_T2T-hg_15.4x.bam", 2_100_000_000, false)] {
                try vault.addArtifact(ArtifactRecord(sessionID: partial.id, stage: stage, assembly: assembly, path: base + "/" + name,
                                                     size: size, deletedAt: deleted ? .now : nil))
            }
            // What a closed session remembers from when it was open.
            try vault.setKitCard(partial.id, KitCard(facts: [
                .init(key: .person, value: "PersonI", source: "typed"), .init(key: .lab, value: "Nebula", source: "typed"), .init(key: .kitID, value: "NG00000001", source: "typed"),
                .init(key: .sourceBuild, value: "T2T-CHM13", source: "@SQ"), .init(key: .coverage, value: "31.2x", source: "idxstats"),
                .init(key: .yCoverage, value: "15.4x", source: "idxstats"), .init(key: .yHaplogroup, value: "E-Y328283", source: "YFull"), .init(key: .yChip, value: "E-V13", source: "YFull"),
                .init(key: .mtHaplogroup, value: "N1a1a1a1", source: "YFull MTree"), .init(key: .mtChip, value: "N1a1a1", source: "PhyloTree 17 on a chip's MT positions only"),
                .init(key: .haploFrom, value: "Yours", source: "Nebula_NG00000001_T2T-hg_15.4x.bam"),
                .init(key: .haploBuild, value: "T2T-CHM13", source: "the build of Nebula_NG00000001_T2T-hg_15.4x.bam"),
            ]))
            // A new YTree moved its Y branch: the row shows New.
            try vault.setOverride(partial.id, key: AppModel.newKey(.yHaplogroup), value: "E-BY6550")

            // A low-pass genome (MyHeritage's WGS on Ultima, 2x): its WGS badge is the genome's colour, greyed.
            let lowPass = try vault.createSession(name: "MyHeritage low pass")
            try vault.setFolder(genome.reads[0].deletingLastPathComponent(), role: .input, for: lowPass.id)
            try vault.addArtifact(ArtifactRecord(sessionID: lowPass.id, stage: .yfull, assembly: "T2T-YMT",
                                                 path: base + "/PersonJ_MyHeritage_GRC999000001_T2T-YMT_2.0x.bam", size: 62_400_000))
            try vault.setKitCard(lowPass.id, KitCard(facts: [
                .init(key: .lab, value: "MyHeritage", source: "@RG SM pattern"), .init(key: .kitID, value: "GRC999000001", source: "@RG SM"),
                .init(key: .testType, value: KitCard.lowPassTest, source: "the lab's reads at 2.0x, under 5x"),
                .init(key: .instrument, value: "Ultima UG 100", source: "@RG PL ULTIMA"), .init(key: .sourceBuild, value: "GRCh37", source: "@SQ"),
                .init(key: .coverage, value: "2.0x", source: "statistics"), .init(key: .yCoverage, value: "0.9x", source: "statistics"),
                .init(key: .yHaplogroup, value: "R-FTA13294", source: "YFull"), .init(key: .mtHaplogroup, value: "H2a1f4*", source: "YFull MTree"),
            ]))

            // A genome the lab cut Y and MT out of (MyHeritage's 4.8x CRAM): grey WGS, Cut out where the haplogroups stand.
            let cutOut = try vault.createSession(name: "MyHeritage Y and MT cut out")
            try vault.setFolder(genome.reads[0].deletingLastPathComponent(), role: .input, for: cutOut.id)
            try vault.setKitCard(cutOut.id, KitCard(facts: [
                .init(key: .lab, value: "MyHeritage", source: "@RG SM pattern"), .init(key: .kitID, value: "GRC999000003", source: "@RG SM"),
                .init(key: .testType, value: KitCard.lowPassTest, source: "the lab's reads at 4.8x, under 5x"),
                .init(key: .sourceBuild, value: "GRCh37", source: "@SQ"), .init(key: .coverage, value: "4.8x", source: "statistics"),
                .init(key: .cutOut, value: "Y and MT", source: "statistics: no read on Y and MT in the genome"),
            ]))

            let ready = try vault.createSession(name: "HG002 30x")
            try vault.setFolder(genome.reads[0].deletingLastPathComponent(), role: .input, for: ready.id)
            try vault.setFolder(genome.reference.deletingLastPathComponent(), role: .reference, for: ready.id)
            try vault.setFolder(results, role: .output, for: ready.id)
            try vault.setNotes(ready.id, to: "NovaSeq 6000, PCR-free library")
            model.suggestedManifest = genome.manifest
        } catch {
            print("APP_SEED failed: \(error)")
        }
        model.reload()
        guard let first = model.sessions.first else { return }
        model.selection = .session(first.id)
        Task {
            await model.workspaceLoaded()
            model.buildWholeGenome(.grch37)
        }
    }

    // APP_SEED_AT_WORK=1: the README's picture: a genome being built, and one made-up kit of every kind of test besides.
    static let atWorkKit = "Test 1", atWorkKitID = "SQ000007"

    /// Read pairs of 100 bases for a genome read 30 times over.
    static let atWorkPairs = 471_000_000

    /// The kit being built, before and after its haplogroups are read.
    static func atWorkFacts(_ id: UUID, found: Bool, in vault: SessionVault) throws {
        for (key, value) in [(KitCard.Key.yHaplogroup, "R-FGC5494"), (.mtHaplogroup, "H1a1"), (.haploBuild, "T2T-CHM13")] {
            try vault.setOverride(id, key: key.rawValue, value: found ? value : nil)
        }
    }

    /// A lab's pair as big as a real one, which takes no room: the made-up reads at its head, a hole after them.
    private static func atWorkPair(of reads: [URL], in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (i, file) in reads.enumerated() {
            let text = try Data(contentsOf: file)
            guard let member = Deflate.gzip(text, level: 1) else { throw CocoaError(.fileWriteUnknown) }
            let records = text.count { $0 == 0x0A } / 4
            let pair = folder.appending(path: "\(atWorkKitID)_R\(i + 1).fastq.gz")
            var head = Data()
            while head.count < 5 << 20 { head += member }
            try head.write(to: pair)
            let handle = try FileHandle(forWritingTo: pair)
            try handle.truncate(atOffset: UInt64(Double(atWorkPairs) * Double(member.count) / Double(records) * (i == 0 ? 1 : 1.03)))
            try handle.close()
        }
    }

    private static func insertAtWork(_ vault: SessionVault) throws {
        try? FileManager.default.removeItem(at: root)
        let genome = try SyntheticGenome.write(to: root.appending(path: "AtWork", directoryHint: .isDirectory))
        let folder = genome.reads[0].deletingLastPathComponent()
        func kit(_ name: String, _ card: KitCard) throws {
            let session = try vault.createSession(name: name)
            try vault.setFolder(folder, role: .input, for: session.id)
            try vault.setFolder(genome.reference.deletingLastPathComponent(), role: .reference, for: session.id)
            try vault.setKitCard(session.id, card)
        }
        typealias F = KitCard.Fact
        let person = F(key: .person, value: "AB", source: "typed"), male = F(key: .sex, value: ChromosomalSex.male.title, source: "statistics")
        func facts(lab: String, id: String, test: String?, build: String, _ more: [(KitCard.Key, String)]) -> [F] {
            [F(key: .lab, value: lab, source: "typed"), F(key: .kitID, value: id, source: "typed"), F(key: .sourceBuild, value: build, source: "@SQ")]
                + (test.map { [F(key: .testType, value: $0, source: "typed")] } ?? []) + more.map { F(key: $0, value: $1, source: "statistics") }
        }
        // The list shows the newest first.
        try kit("Test 6 skull", KitCard(facts: facts(lab: "DNK-Nasledie", id: "X000001-2", test: "Capture · 1240K", build: "GRCh37",
            [(.yHaplogroup, "R1b1a1b"), (.mtHaplogroup, "U5a1")]) + [male]))
        try kit("Test 5 low pass", KitCard(facts: facts(lab: "MyHeritage", id: "GRC999000001", test: KitCard.lowPassTest, build: "GRCh37",
            [(.coverage, "2.0x"), (.mtHaplogroup, "K1a4a1"), (.haploBuild, "GRCh37")]) + [F(key: .sex, value: ChromosomalSex.female.title, source: "statistics")]))
        try kit("Test 4 chip", KitCard(facts: facts(lab: "23andMe", id: "AB-v5", test: "Microarray · 23andMe v5", build: "GRCh37",
            [(.yHaplogroup, "R-L21"), (.mtHaplogroup, "H1a")]) + [person, male]))
        try kit("Test 3 Big Y", KitCard(facts: facts(lab: "FamilyTreeDNA", id: "N123459", test: "Big Y-700", build: "GRCh38",
            [(.yCoverage, "41.0x"), (.yHaplogroup, "R-FGC5494")]) + [person]))
        try kit("Test 2", KitCard(facts: facts(lab: "Nebula", id: "NG00000006", test: nil, build: "GRCh38",
            [(.coverage, "31.2x"), (.yCoverage, "15.4x"), (.yHaplogroup, "E-V13"), (.mtHaplogroup, "H2a1"), (.haploBuild, "GRCh38")]) + [male]))
        let open = try vault.createSession(name: atWorkKit), reads = root.appending(path: "AtWork/\(atWorkKitID)", directoryHint: .isDirectory)
        try atWorkPair(of: genome.reads, in: reads)
        try vault.setFolder(reads, role: .input, for: open.id)
        try vault.setFolder(genome.reference.deletingLastPathComponent(), role: .reference, for: open.id)
        try vault.setKit(open.id, lab: "Sequencing.com", kitID: atWorkKitID)
        for (key, value) in [(KitCard.Key.person, "AB"), (.sex, ChromosomalSex.male.title)] { try vault.setOverride(open.id, key: key.rawValue, value: value) }
    }
}
