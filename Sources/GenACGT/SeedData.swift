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
                    F(key: .yCoverage, value: "15.4x", source: "statistics"), F(key: .sex, value: "Male", source: "statistics"),
                    F(key: .yHaplogroup, value: "R-FGC5494", source: "YFull"), F(key: .mtHaplogroup, value: "H1a1", source: "YFull MTree"),
                    F(key: .haploBuild, value: "GRCh38", source: "the lab's file")])
                try kit("Test 2", [F(key: .lab, value: "Nebula", source: "typed"), F(key: .kitID, value: "NG00000002", source: "typed"),
                    F(key: .sourceBuild, value: "GRCh38", source: "@SQ"), F(key: .coverage, value: "29.8x", source: "statistics"),
                    F(key: .yCoverage, value: "14.7x", source: "statistics"), F(key: .sex, value: "Male", source: "statistics"),
                    F(key: .yHaplogroup, value: "R-FGC5494", source: "YFull"), F(key: .mtHaplogroup, value: "K1a4a1", source: "YFull MTree"),
                    F(key: .haploBuild, value: "GRCh38", source: "the lab's file")])
                try kit("Test 3 low pass", [F(key: .lab, value: "MyHeritage", source: "@RG SM pattern"), F(key: .kitID, value: "GRC999000001", source: "@RG SM"),
                    F(key: .testType, value: KitCard.lowPassTest, source: "the lab's reads at 2.0x, under 5x"),
                    F(key: .instrument, value: "Ultima UG 100", source: "@RG PL ULTIMA"), F(key: .sourceBuild, value: "GRCh37", source: "@SQ"),
                    F(key: .coverage, value: "2.0x", source: "statistics"), F(key: .yCoverage, value: "0.9x", source: "statistics"),
                    F(key: .sex, value: "Male", source: "statistics"),
                    F(key: .yHaplogroup, value: "R-FGC5494", source: "YFull"), F(key: .mtHaplogroup, value: "H1a1", source: "YFull MTree")])
                try kit("Test 4 Big Y", [F(key: .lab, value: "FamilyTreeDNA", source: "the BAM's @PG"), F(key: .kitID, value: "N123456", source: "typed"),
                    F(key: .testType, value: "Big Y-700", source: "a Y-only BAM from FTDNA, reads 150 bp"),
                    F(key: .sourceBuild, value: "GRCh38", source: "@SQ"), F(key: .yCoverage, value: "38.0x", source: "statistics"),
                    F(key: .yHaplogroup, value: "R-FGC5494", source: "YFull")])
                try kit("Test 5 skull", [F(key: .lab, value: "DNK-Nasledie", source: "the lab's report"), F(key: .kitID, value: "X000001-2", source: "the lab's file names"),
                    F(key: .testType, value: "Capture · 1240K", source: "the lab's report (brg3.txt)"),
                    F(key: .material, value: "Skull (petrous part)", source: "the lab's report (brg3.txt)"),
                    F(key: .sourceBuild, value: "GRCh37", source: "@SQ"), F(key: .sex, value: "Male", source: "the lab's report"),
                    F(key: .yHaplogroup, value: "R1b1a1b", source: "the lab's report"), F(key: .mtHaplogroup, value: "U5a1", source: "the lab's report")])
            } catch { print("APP_SEED_FAMILY failed: \(error)") }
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
                .init(key: .yCoverage, value: "15.4x", source: "idxstats"), .init(key: .yHaplogroup, value: "E-Y328283", source: "YFull"), .init(key: .yChip, value: "E-V13", source: "yleaf"),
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
}
