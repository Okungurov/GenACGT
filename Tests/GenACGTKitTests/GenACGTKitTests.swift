import Foundation
import Testing
@testable import GenACGTKit

private let gib = ResourcePlanner.gib
/// The M5 Pro this app targets: 6 Super + 12 Performance cores (no efficiency cluster), 24 GB.
private let m5Pro = HardwareProfile(chip: "Apple M5 Pro", model: "Mac",
                                    clusters: [.init(name: "Super", cores: 6), .init(name: "Performance", cores: 12)],
                                    physicalMemory: 24 * gib)
/// M1 Pro: 8 Performance + 2 Efficiency.
private let m1Pro = HardwareProfile(chip: "Apple M1 Pro", model: "Mac",
                                    clusters: [.init(name: "Performance", cores: 8), .init(name: "Efficiency", cores: 2)],
                                    physicalMemory: 32 * gib)

// MARK: HardwareProfiler

@Suite("Resource planner")
struct PlannerTests {
    @Test func usesEveryCore() {
        let plan = ResourcePlanner.plan(profile: m5Pro)
        #expect(plan.threads == 18)
        #expect(plan.totalCores == 18)
        #expect(plan.limits.isEmpty)
    }

    /// A T2T bwa mem build on a 24 GB M5 Pro with 15 GB in use: the index (5.5 GB) must not cut the run to 7 threads.
    @Test func alignmentKeepsEveryCoreWithTheIndexLoaded() {
        let busy = MemorySnapshot(physical: 24 * gib, used: 15 * gib)
        let plan = ResourcePlanner.alignmentPlan(profile: m5Pro, memory: busy, indexBytes: 5_500_000_000)
        #expect(plan.threads == 18)
        #expect(plan.limits.isEmpty)
    }

    /// 17 GB "used" on a 24 GB Mac, but the kernel says 60 % is free (idle apps compress):
    /// the run keeps every core.
    @Test func freeLevelCountsMemoryMacOSCanReclaim() {
        let busy = MemorySnapshot(physical: 24 * gib, used: 17 * gib, freePercent: 60)
        #expect(busy.available > 14 * gib)
        #expect(busy.pressure == .normal)
        #expect(ResourcePlanner.plan(profile: m5Pro, memory: busy).threads == 18)
        let index = ResourcePlanner.alignmentPlan(profile: m5Pro, memory: busy, indexBytes: 9_300_000_000)
        #expect(index.threads == 18)
    }

    @Test func usesEveryCoreEvenWithEfficiencyCores() {
        #expect(m1Pro.performanceCores == 8 && m1Pro.efficiencyCores == 2)
        #expect(ResourcePlanner.plan(profile: m1Pro).threads == 10)
        #expect(m5Pro.efficiencyCores == 0)
        #expect(m5Pro.coreSummary == "18 (6 Super, 12 Performance)")
    }

    @Test func reserveKeepsMemoryForMacOS() {
        #expect(ResourcePlanner.reserve(for: 8 * gib) == 4 * gib)
        #expect(ResourcePlanner.reserve(for: 64 * gib) == UInt64(Double(64 * gib) * 0.2))
        let plan = ResourcePlanner.plan(profile: m5Pro)
        #expect(plan.memoryBudget + plan.memoryReserve == m5Pro.physicalMemory)
    }

    @Test func ramGuardCapsThreadsByMemory() {
        // 16 GB of memory per thread need: budget ~19 GB fits one thread.
        let plan = ResourcePlanner.plan(profile: m5Pro, memoryPerThread: 16 * gib)
        #expect(plan.threads == 1)
        #expect(plan.limits.contains(.memory(maxThreads: 1)))
    }

    @Test func ramGuardFollowsFreeMemory() {
        // Other apps hold 18 of 24 GB and nothing can be reclaimed: 6 GB free, 5 GB usable -> 10 threads at 512 MB each.
        let busy = MemorySnapshot(physical: 24 * gib, used: 18 * gib)
        let plan = ResourcePlanner.plan(profile: m5Pro, memory: busy)
        #expect(plan.memoryBudget == 5 * gib)
        #expect(plan.threads == 10)
    }

    @Test func warningPressureCutsAThirdOfTheThreads() {
        let tight = MemorySnapshot(physical: 24 * gib, used: 4 * gib, systemPressureLevel: 2)
        let plan = ResourcePlanner.plan(profile: m5Pro, memory: tight)
        #expect(plan.threads == 12)
        #expect(plan.limits.contains(.pressureWarning))
    }

    @Test func criticalPressureHalvesThreads() {
        let full = MemorySnapshot(physical: 24 * gib, used: 22 * gib + gib / 2)
        #expect(full.pressure == .critical)
        let plan = ResourcePlanner.plan(profile: m5Pro, memory: full)
        #expect(plan.threads >= 1 && plan.threads <= 6)
        #expect(plan.limits.contains(.pressureCritical))
        #expect(plan.memoryBudget >= 512 * ResourcePlanner.mib)
    }

    @Test func sortMemoryStaysInBounds() {
        let plan = ResourcePlanner.plan(profile: m5Pro)
        #expect(plan.sortMemoryPerThread >= ResourcePlanner.minSortMemory)
        #expect(plan.sortMemoryPerThread <= ResourcePlanner.maxSortMemory)
        #expect(UInt64(plan.threads) * plan.sortMemoryPerThread <= plan.memoryBudget)
        #expect(plan.sortMemoryArgument.hasSuffix("M"))
    }

    @Test func threeClustersAreReadByTheirNames() {
        // An M6 as its clusters are named: 2 Super, 4 Performance, 6 Efficiency. A run uses all 12, and a build in parts sorts each part alone (a thread pushed onto an efficiency core holds the aligner's batch back).
        let m6 = HardwareProfile(chip: "Apple M6", model: "Mac", clusters: [.init(name: "Super", cores: 2), .init(name: "Performance", cores: 4),
                                                                              .init(name: "Efficiency", cores: 6)], physicalMemory: 16 << 30)
        #expect(m6.totalCores == 12 && m6.performanceCores == 6 && m6.efficiencyCores == 6)
        #expect(ResourcePlanner.plan(profile: m6).threads == 12)
        #expect(!m6.sortsBesideAligner && m5Pro.sortsBesideAligner && !m1Pro.sortsBesideAligner)
        #expect(m6.clusters.allSatisfy { $0.isKnown })
        #expect(!HardwareProfile.CoreCluster(name: "Ultra-Low", cores: 4).isKnown)
    }

    @Test func aSortBesideTheAlignerTakesLittleMemory() {
        // Measured: a sort of 8 x 768 MB beside minibwa slowed it from 45 s to 73-99 s; 256 MB each left it at 46 s.
        var plan = ResourcePlanner.plan(profile: m5Pro)
        plan.sortMemoryPerThread = 1024 * ResourcePlanner.mib
        #expect(ResourcePlanner.besideAlignerSortArgument(plan) == "256M")
        plan.sortMemoryPerThread = 200 * ResourcePlanner.mib
        #expect(ResourcePlanner.besideAlignerSortArgument(plan) == "200M")
    }

    @Test func readsThisMac() {
        let profile = HardwareProfile.current()
        #expect(profile.totalCores >= 1)
        #expect(profile.physicalMemory > 0)
        let memory = MemorySnapshot.current(physical: profile.physicalMemory)
        #expect(memory != nil)
        #expect((memory?.used ?? 0) > 0)
    }
}

// MARK: SessionVault

@Suite("Session vault")
struct VaultTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-\(UUID().uuidString)")

    func makeVault() throws -> SessionVault {
        try SessionVault(url: folder.appending(path: "vault.sqlite"))
    }

    @Test func createListRenameDelete() throws {
        let vault = try makeVault()
        let first = try vault.createSession(name: "  HG002   run ")
        #expect(first.name == "HG002 run")
        try vault.createSession(name: "Second")
        #expect(try vault.allSessions().count == 2)
        try vault.rename(first.id, to: "HG002")
        #expect(try vault.session(id: first.id).name == "HG002")
        try vault.delete(first.id)
        #expect(try vault.allSessions().map(\.name) == ["Second"])
        #expect(throws: VaultError.notFound) { try vault.rename(first.id, to: "x") }
    }

    @Test func foldersPersistAcrossOpens() throws {
        let reads = folder.appending(path: "reads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: reads, withIntermediateDirectories: true)
        let id: UUID
        do {
            let vault = try makeVault()
            id = try vault.createSession(name: "Run").id
            try vault.setFolder(reads, role: .input, for: id)
            try vault.setFolder(folder, role: .output, for: id)
        }
        let reopened = try makeVault()
        let session = try reopened.session(id: id)
        #expect(session.folders[.input]?.path == reads.standardizedFileURL.path)
        #expect(session.folders[.input]?.bookmark != nil)
        #expect(session.tempFolder == WGSSession.internalTemp)
        #expect(!session.hasRequiredFolders)
        try reopened.clearFolder(role: .input, for: id)
        #expect(try reopened.session(id: id).folders[.input] == nil)
    }

    @Test func deleteRemovesFolders() throws {
        let vault = try makeVault()
        let id = try vault.createSession(name: "Run").id
        try vault.setFolder(folder, role: .output, for: id)
        try vault.delete(id)
        let again = try vault.createSession(name: "Run")
        #expect(try vault.session(id: again.id).folders.isEmpty)
    }

    @Test func bookmarkFollowsAMovedFolder() throws {
        let vault = try makeVault()
        let old = folder.appending(path: "old", directoryHint: .isDirectory)
        let new = folder.appending(path: "new", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let id = try vault.createSession(name: "Run").id
        try vault.setFolder(old, role: .reference, for: id)
        try FileManager.default.moveItem(at: old, to: new)
        let ref = try #require(try vault.session(id: id).folders[.reference])
        let resolved = try vault.refreshLocation(of: ref, in: id)
        #expect(resolved.lastPathComponent == "new")
        #expect(try vault.session(id: id).folders[.reference]?.url.lastPathComponent == "new")
    }

    /// A kept file renamed with its session is kept once, under its new name; indexes, reads, and alignments are not kept.
    @Test func keepsakesFollowRenamesAndKeepOnlyKeepsakes() throws {
        let vault = try makeVault()
        let id = try vault.createSession(name: "Kit").id
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let export = folder.appending(path: "Lab_Kit_GRCh37_30.0x.report.csv")
        try Data("rs1\t1\t100\tAA\n".utf8).write(to: export)
        let index = folder.appending(path: "Lab_Kit_GRCh37_30.0x.bam.bai"), reads = folder.appending(path: "Lab_Kit_GRCh37-hg_NAx.singles.fastq.gz")
        try Data("index".utf8).write(to: index)
        try Data("reads".utf8).write(to: reads)
        #expect(try vault.keep(export, in: id))
        #expect(try !vault.keep(index, in: id) && !vault.keep(reads, in: id))
        // What GenACGT exports lies beside the reads and is made again from them: never kept. The lab's own VCF is kept.
        for suffix in ["23andMe_v5.txt", "GEDmatch.txt", "GEDmatch.txt.zip", "panel.vcf", "genome.vcf.gz", "genome.g.vcf.gz"] {
            let made = folder.appending(path: "Lab_Kit_GRCh37_30.0x." + suffix)
            try Data("x".utf8).write(to: made)
            #expect(try !vault.keep(made, in: id), "\(suffix)")
            try FileManager.default.removeItem(at: made)
        }
        #expect(SessionVault.isKeepsake(folder.appending(path: "genotek_chip.vcf")))
        // Renamed on the disk (a move keeps its date): the copy under the old name goes.
        let renamed = folder.appending(path: "Name_Nebula_NB1_GRCh37_30.0x.report.csv")
        try FileManager.default.moveItem(at: export, to: renamed)
        #expect(try vault.keep(renamed, in: id))
        let kept = try vault.keepsakes(for: id)
        #expect(kept.map(\.path) == [renamed.path])
        #expect(try vault.keepsakeData(renamed.path, in: id) == Data("rs1\t1\t100\tAA\n".utf8))
        // A copy beside it is another file: both stay.
        let copy = folder.appending(path: "copy.report.csv")
        try FileManager.default.copyItem(at: renamed, to: copy)
        try FileManager.default.setAttributes([.modificationDate: try renamed.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate as Any], ofItemAtPath: copy.path)
        #expect(try vault.keep(copy, in: id))
        #expect(try vault.keepsakes(for: id).count == 2)
    }

    @Test func uniqueDefaultNames() {
        #expect(SessionNaming.nextName(existing: []) == "New Session")
        #expect(SessionNaming.nextName(existing: ["New Session"]) == "New Session 2")
        #expect(SessionNaming.nextName(existing: ["New Session", "New Session 2"]) == "New Session 3")
    }
}

// MARK: Folders and bundled tools

@Suite("Folders and tools")
struct FolderAndToolTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-\(UUID().uuidString)")

    @Test func inspectsRoles() throws {
        let lane = folder.appending(path: "lane1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lane, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: lane.appending(path: "s_R1.fastq.gz").path, contents: Data())
        FileManager.default.createFile(atPath: folder.appending(path: "GRCh38.fa").path, contents: Data())
        let input = FolderInspector.inspect(folder, role: .input)
        #expect(input.problem == nil)
        #expect(input.readFiles == 1)
        #expect(input.referenceFiles == 1)
        #expect(input.freeBytes != nil)
        #expect(FolderInspector.inspect(lane, role: .reference).problem == .noReference)
        #expect(FolderInspector.inspect(folder.appending(path: "nope"), role: .output).problem == .missing)
    }

    @Test func scansProgramsScriptsAndLibraries() async throws {
        let bin = folder.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/echo"), to: bin.appending(path: "echo"))
        try Data("#!/bin/sh\necho tool 2.5.1\n".utf8).write(to: bin.appending(path: "wrapper"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "wrapper").path)
        try Data("just data".utf8).write(to: folder.appending(path: "README.txt"))

        let tools = BinaryCatalog.scan(folder)
        #expect(tools.map(\.name) == ["echo", "wrapper"])
        #expect(tools.first?.kind == .program)
        #expect(BinaryCatalog.tool(named: "wrapper", in: tools)?.kind == .script)

        let env = BinaryCatalog.environment(for: tools, base: ["PATH": "/usr/bin"])
        let path = try #require(env["PATH"]).split(separator: ":").map(String.init)
        #expect(path.count == 2 && path[0].hasSuffix(bin.path.replacingOccurrences(of: "/private", with: "")) && path[1] == "/usr/bin")

        let version = await BinaryCatalog.probeVersion(tools[1], environment: env)
        #expect(version == "tool 2.5.1")
    }

    @Test func locatesOverride() {
        let url = BinaryCatalog.locate(resourceURL: nil, environment: [BinaryCatalog.overrideKey: "/opt/x"])
        #expect(url?.path == "/opt/x")
        #expect(BinaryCatalog.locate(resourceURL: nil, environment: [:]) == nil)
    }

    @Test("Version lines", arguments: [
        ("samtools 1.21\nUsing htslib 1.21", "samtools", "samtools 1.21"),
        ("\nProgram: bwa\nVersion: 0.7.18-r1243\n", "bwa", "Version: 0.7.18-r1243"),
        ("no numbers here", "x", nil),
    ])
    func versionLines(output: String, tool: String, expected: String?) {
        #expect(BinaryCatalog.versionLine(in: output, tool: tool) == expected)
    }
}

@Suite("Alignment statistics")
struct AlignmentStatsTests {
    let idxstats = "chr1\t1000\t90\t2\nchr2\t1000\t60\t1\nchrX\t500\t20\t0\nchrY\t500\t5\t0\nchrM\t16\t30\t0\nchrUn_gl1\t100\t4\t0\n*\t0\t0\t8\n"

    @Test func summaryFromIdxstatsAndSample() {
        let (contigs, unplaced) = AlignmentStats.parse(idxstats: idxstats)
        #expect(contigs.count == 6 && unplaced == 8)
        // Two proper pairs (insert 300 and 320), one duplicate, one secondary (skipped).
        let sam = [
            "r1\t99\tchr1\t100\t60\t10M\t=\t300\t300\tACGTACGTAC\tIIIIIIIIII",
            "r1\t147\tchr1\t300\t60\t10M\t=\t100\t-300\tACGTACGTAC\tIIIIIIIIII",
            "r2\t1123\tchr1\t500\t20\t10M\t=\t700\t320\tACGTACGTAC\tIIIIIIIIII",
            "r3\t256\tchr1\t900\t0\t10M\t*\t0\t0\tACGTACGTAC\tIIIIIIIIII",
        ].joined(separator: "\n")
        let sample = AlignmentStats.sample(samLines: sam)
        #expect(sample?.reads == 3)
        #expect(sample?.meanReadLength == 10)
        #expect(sample?.medianInsertSize == 320)
        #expect(sample?.duplicateShare == 1.0 / 3)
        let stats = AlignmentStats(contigs: contigs, unplacedUnmapped: unplaced, sample: sample)
        #expect(stats.mappedReads == 209)
        #expect(stats.unmappedReads == 11)
        #expect(stats.primary.map(\.name) == ["chr1", "chr2", "chrX", "chrY", "chrM"])
        #expect(stats.other.map(\.name) == ["chrUn_gl1"])
        // Nuclear: (90 + 60 + 20 + 5) reads × 10 bp / 3000 bp.
        #expect(abs((stats.meanDepth ?? 0) - 175.0 * 10 / 3000) < 1e-9)
        #expect(stats.breadth == nil)
        // chrY: 5 reads × 10 bp / 500 bp.
        #expect(abs((stats.yDepth ?? 0) - 0.1) < 1e-9)
    }

    @Test func fullStatisticsFromSamtoolsCoverage() {
        let coverage = "#rname\tstartpos\tendpos\tnumreads\tcovbases\tcoverage\tmeandepth\tmeanbaseq\tmeanmapq\n"
            + "chr1\t1\t1000\t90\t900\t90\t2.0\t35\t58\nchr2\t1\t1000\t60\t500\t50\t1.0\t35\t55\n"
            + "chrX\t1\t500\t20\t250\t50\t0.5\t35\t50\nchrY\t1\t500\t5\t50\t10\t0.1\t30\t20\n"
        let contigs = AlignmentStats.merge(coverage: coverage, into: AlignmentStats.parse(idxstats: idxstats).contigs)
        let stats = AlignmentStats(contigs: contigs, isFull: true, measuredAt: Date(timeIntervalSince1970: 1_766_000_000))
        #expect(stats.primary.first?.breadth == 0.9)
        #expect(abs((stats.breadth ?? 0) - 1700.0 / 3000) < 1e-9)
        #expect(abs((stats.meanDepth ?? 0) - (2000.0 + 1000 + 250 + 50) / 3000) < 1e-9)
        #expect(stats.primary.first?.meanMappingQuality == 58)
        #expect(stats.yDepth == 0.1)
    }
}

@Suite("Reference downloads")
struct ReferenceCatalogTests {
    @Test func suggestsGenomesTheCatalogHas() {
        #expect(ReferenceCatalog.suggested.allSatisfy { name in ReferenceCatalog.all.contains { $0.fileName == name } })
        #expect(ReferenceCatalog.all.allSatisfy { $0.url.scheme == "https" && $0.url.lastPathComponent.hasSuffix(".gz") })
    }
}

@Suite("Statistics without a reference")
struct CRAMStatsTests {
    @Test func readLengthFromCIGARWhenSEQIsMissing() {
        #expect(AlignmentStats.queryLength(cigar: "140M10S") == 150)
        #expect(AlignmentStats.queryLength(cigar: "5S100M2D45M") == 150)
        let sam = "r1\t99\tchr1\t100\t60\t150M\t=\t300\t350\t*\t*"
        #expect(AlignmentStats.sample(samLines: sam)?.meanReadLength == 150)
    }

    @Test func fullStatsWithoutCoverageRowsAreNotTrusted() {
        let empty = AlignmentStats(contigs: [.init(name: "chr1", length: 100, mapped: 5, unmapped: 0)], isFull: true)
        #expect(!empty.hasCoverageRows)
    }

    /// Statistics are kept packed; a row an earlier GenACGT wrote is plain JSON and reads the same.
    @Test func keptStatsReadBackPackedAndPlain() throws {
        let contigs = (1...200).map {
            AlignmentStats.Contig(name: "chr\($0)", length: 1_000 * $0, mapped: 5 * $0, unmapped: 0, coveredBases: 900 * $0, meanDepth: 30)
        }
        let stats = AlignmentStats(contigs: contigs, isFull: true, measuredAt: Date(timeIntervalSince1970: 1_766_000_000))
        let kept = try stats.kept()
        let plain = try #require(Deflate.unpackKept(kept))
        #expect(plain.first == UInt8(ascii: "{") && kept.count < plain.count / 2)
        #expect(AlignmentStats.read(kept: kept) == stats)
        #expect(AlignmentStats.read(kept: plain) == stats)
        #expect(AlignmentStats.read(kept: Data([1, 2, 3])) == nil)
    }
}

@Suite("File names follow the session")
struct SessionNamingTests {
    let nebula = KitIdentity(lab: "Nebula", kitID: "NG00000001")

    @Test func anyOldPrefixIsReplaced() {
        #expect(ArtifactNaming.renamed("/k/Lab_WGSE_T2T-hg_0.7x.bam", assembly: "T2T-hg", to: nebula) == "/k/Nebula_NG00000001_T2T-hg_0.7x.bam")
        #expect(ArtifactNaming.renamed("/k/Lab_WGSE_GRCh37-hg_NAx.R1.fastq.gz", assembly: "GRCh37-hg", to: nebula) == "/k/Nebula_NG00000001_GRCh37-hg_NAx.R1.fastq.gz")
        #expect(ArtifactNaming.renamed("/k/Lab_WGSE_T2T-hg_0.7x.bam.bai", assembly: "T2T-hg", to: nebula) == "/k/Nebula_NG00000001_T2T-hg_0.7x.bam.bai")
        // YFull: recorded as T2T-CHM13, named T2T-CHM13-YMT.
        #expect(ArtifactNaming.renamed("/k/Lab_Kit_T2T-CHM13-YMT_30.0x.bam", assembly: "T2T-CHM13", to: nebula) == "/k/Nebula_NG00000001_T2T-CHM13-YMT_30.0x.bam")
        #expect(ArtifactNaming.renamed("/k/Nebula_NG00000001_GRCh37_30.0x.bam", assembly: "GRCh37", to: nebula) == nil)
        #expect(ArtifactNaming.renamed("/k/someone-else.bam", assembly: "GRCh37", to: nebula) == nil)
    }

    @Test func movesCoverCompanionsAndRefuseClashes() {
        let a = ArtifactRecord(sessionID: UUID(), stage: .bamT2T, assembly: "T2T-hg", path: "/k/Lab_WGSE_T2T-hg_0.7x.bam",
                               companions: ["/k/Lab_WGSE_T2T-hg_0.7x.bam.bai"])
        let moves = ArtifactNaming.moves(for: [a], to: nebula) { $0.hasPrefix("/k/Lab_") }
        #expect(moves?.count == 2)
        #expect(ArtifactNaming.moves(for: [a], to: nebula) { _ in true } == nil)
    }
}

@Suite("Rebuilt files")
struct RebuildTests {
    @Test func aRebuildReplacesTheRecordOfTheSameFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "vault-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let vault = try SessionVault(url: url)
        let session = try vault.createSession(name: "Kit")
        let path = "/r/Lab_Kit_GRCh37_30.0x.bam"
        try vault.addArtifact(ArtifactRecord(sessionID: session.id, stage: .bam37, assembly: "GRCh37", path: path, coverage: 30))
        try vault.addArtifact(ArtifactRecord(sessionID: session.id, stage: .bam37, assembly: "GRCh37", path: path, coverage: 31))
        let records = try vault.artifacts(for: session.id)
        #expect(records.count == 1 && records.first?.coverage == 31)
    }
}

@Suite("CPU load")
struct CPULoadTests {
    @Test func busyCoresCountCoresAtHalfOrMore() {
        let load = CPUSampler.Load(total: 0.6, cores: [1, 0.9, 0.5, 0.49, 0.1, 0])
        #expect(load.busyCores == 3)
    }

    @Test func readsThisMac() async throws {
        var sampler = CPUSampler()
        _ = sampler.load()
        try await Task.sleep(for: .milliseconds(200))
        let measured = sampler.load()
        let load = try #require(measured)
        #expect(load.cores.count == ProcessInfo.processInfo.activeProcessorCount)
        #expect((0...1).contains(load.total))
    }
}

@Suite struct WGSExtractReportTests {
    @Test func tellsReportsBesideAnAlignment() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "wgse-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        FileManager.default.createFile(atPath: dir.appending(path: "OK_NG00000001-T2T.cram").path, contents: Data())
        let idx = WGSExtractReport.match(dir.appending(path: "OK_NG00000001-T2T_idxstats.csv"))
        #expect(idx?.alignment.lastPathComponent == "OK_NG00000001-T2T.cram" && idx?.kind == "wgse.idxstats")
        #expect(WGSExtractReport.match(dir.appending(path: "OK_NG00000001-T2T_bincvg.csv"))?.kind == "wgse.bincvg")
        // No alignment beside it, or another CSV: not WGS Extract's report, left alone.
        #expect(WGSExtractReport.match(dir.appending(path: "Other_idxstats.csv")) == nil)
        #expect(WGSExtractReport.match(dir.appending(path: "OK_NG00000001-T2T.csv")) == nil)
    }
}

@Suite struct GigabasesTests {
    /// PersonI's WGS Extract CRAM: 742 million reads of 150 bases are 111 Gbp, though 52.6 GB × 1.4 says 74.
    @Test func countsEveryReadNotTheFileSize() {
        let stats = AlignmentStats(contigs: [.init(name: "chr1", length: 248_387_328, mapped: 737_904_069, unmapped: 0)],
                                   unplacedUnmapped: 4_593_102,
                                   sample: .init(reads: 113_131, meanReadLength: 150, medianInsertSize: nil, pairedShare: 1, duplicateShare: 0, highMappingQualityShare: 1))
        #expect(abs((stats.totalGigabases ?? 0) - 111.37) < 0.01)
        #expect(AlignmentStats(contigs: [.init(name: "chr1", length: 100, mapped: 5, unmapped: 0)]).totalGigabases == nil)
    }
}

@Suite struct ShippedSpeedBookTests {
    /// The shipped book reads with its build facts, and on its own chip estimates a kit like the one it timed at its time.
    @Test func estimatesFromTheShippedRun() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BundledResources/speedbook/speedbook.json")
        let runs = SpeedBook.read(url).filter { $0.facts?.generation == nil }
        let run = try #require(runs.first { $0.engine == .minibwa && $0.facts?.builtOn == "GRCh38" })
        #expect(run.facts?.lab == "Nebula" && run.facts?.sourceBuild == "T2T" && run.facts?.paired == true)
        let estimate = SpeedBook.estimate(gigabases: run.gigabases, engine: .minibwa, target: "GRCh37", source: "cram", threads: 17,
                                          profile: m5Pro, local: [], bundled: runs)
        // Its kind's several runs on that chip, weighed together (3,043 to 5,689 s per 100-odd Gbp: labs and sources differ): within a third.
        let kind = runs.filter { $0.chip == "Apple M5 Pro" && $0.engine == .minibwa && $0.target == "GRCh37" }.count
        #expect(abs(estimate.seconds - run.seconds) / run.seconds < 0.34, "estimated \(Int(estimate.seconds)) s against \(Int(run.seconds)) s")
        #expect(estimate.basis == .sameChip(chip: "Apple M5 Pro", runs: kind))
    }

    /// A first build with today's tools is told by the builds of 23 December 2026, not by November's (twice as long): on both
    /// chips measured, and on one never measured, where a stronger Mac's time comes out shorter.
    @Test func todaysToolsAreToldByTheirOwnBuilds() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BundledResources/speedbook/speedbook.json")
        let runs = SpeedBook.read(url), today = "minibwa-rs+samtools-rs+bins"
        let measured = runs.filter { $0.facts?.generation == today }
        #expect(measured.count == 4)
        func estimate(_ run: SpeedRun, on profile: HardwareProfile) -> SpeedBook.Estimate {
            SpeedBook.estimate(gigabases: run.gigabases, engine: .minibwa, target: "GRCh37", source: run.source, threads: profile.totalCores,
                               profile: profile, local: [], bundled: runs, generation: today)
        }
        let m1Pro = HardwareProfile(chip: "Apple M1 Pro", model: "Mac", totalCores: 10, performanceCores: 8, efficiencyCores: 2,
                                    physicalMemory: 16 << 30)
        for run in measured {
            let own = estimate(run, on: run.chip == m1Pro.chip ? m1Pro : m5Pro)
            #expect(abs(own.seconds - run.seconds) / run.seconds < 0.2, "\(run.chip) \(run.source): \(Int(own.seconds)) s against \(Int(run.seconds)) s")
        }
        let m4Max = HardwareProfile(chip: "Apple M4 Max", model: "Mac", totalCores: 16, performanceCores: 12, efficiencyCores: 4,
                                    physicalMemory: 48 << 30)
        let slow = try #require(measured.first { $0.chip == m1Pro.chip })
        let carried = estimate(slow, on: m4Max)
        #expect(carried.seconds < slow.seconds && carried.seconds > slow.seconds / 5, "\(Int(carried.seconds)) s")
        if case .otherMacs(let count, _) = carried.basis { #expect(count == 4) } else { Issue.record("basis \(carried.basis)") }
    }
}

// MARK: Uninstall leaves nothing

@Test func uninstallRemovesEveryFileAndCanKeepTheKits() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: "footprint-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? fm.removeItem(at: root) }
    let home = root.appending(path: "home"), temp = root.appending(path: "T"), cache = root.appending(path: "C")
    let support = home.appending(path: "Library/Application Support/GenACGT")
    // The database lies in Kits/, as it does since its folder moved (the M1, 26 November 2026: Uninstall keeping the kits
    // removed that folder whole).
    let db = support.appending(path: "Kits/GenACGTAllkitsinfo.sqlite")
    let database = [db, URL(fileURLWithPath: db.path + "-wal"), URL(fileURLWithPath: db.path + "-shm"), support.appending(path: "speedbook.json")]
    let files = database.map(\.path) + ["yfull/tree.json", "clinvar/a.lzfse", "python/bin/cyrius", "alphamissense/t.gz", "pharmcat/p.jar", "downloaded-references.json"]
        .map { support.appending(path: $0).path }
        + ["Library/Caches/com.genacgt.app/indexes/x.bai", "Library/Caches/GenACGT/Cache.db", "Library/HTTPStorages/com.genacgt.app/h", "Library/HTTPStorages/GenACGT/h",
           "Library/Preferences/com.genacgt.app.plist", "Library/Preferences/GenACGT.plist", "Library/Saved Application State/com.genacgt.app.savedState/w",
           "Library/Application Support/CrashReporter/GenACGT_1.plist", "Library/Logs/DiagnosticReports/GenACGT-2026.ips", "GenACGT Tools/bin/samtools",
           // Not GenACGT's: must stay.
           "Library/Preferences/com.other.app.plist", "Library/Caches/com.other.app/c", "Documents/mine.txt"].map { home.appending(path: $0).path }
        + [temp.appending(path: "GenACGT-Temp/genacgt-1/unsorted.bam").path, temp.appending(path: "genacgt-mt-1/x").path, temp.appending(path: "other/x").path,
           cache.appending(path: "com.genacgt.app/m").path, cache.appending(path: "com.other/m").path]
    for path in files {
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fm.createFile(atPath: path, contents: Data("x".utf8))
    }
    let footprint = AppFootprint(home: home, bundleID: "com.genacgt.app", support: support, database: database, temp: temp, systemCache: cache)
    /// Every file left under the fake Mac, as paths from its root.
    func everyFile() -> Set<String> {
        var found = Set<String>()
        let base = root.resolvingSymlinksInPath().path
        let walk = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = walk?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                found.insert(String(url.resolvingSymlinksInPath().path.dropFirst(base.count + 1)))
            }
        }
        return found
    }
    let others: Set<String> = ["home/Library/Preferences/com.other.app.plist", "home/Library/Caches/com.other.app/c", "home/Documents/mine.txt",
                               "T/other/x", "C/com.other/m"]
    let kits = Set(["Kits/GenACGTAllkitsinfo.sqlite", "Kits/GenACGTAllkitsinfo.sqlite-wal", "Kits/GenACGTAllkitsinfo.sqlite-shm", "speedbook.json"].map { "home/Library/Application Support/GenACGT/" + $0 })
    // Clear Cache: caches and temporary work only; settings, the kits, and downloaded data stay.
    for url in footprint.caches { try fm.removeItem(at: url) }
    #expect(footprint.caches.isEmpty)
    #expect(fm.fileExists(atPath: db.path) && fm.fileExists(atPath: support.appending(path: "yfull/tree.json").path)
            && fm.fileExists(atPath: home.appending(path: "Library/Preferences/com.genacgt.app.plist").path))
    #expect(!fm.fileExists(atPath: temp.appending(path: "GenACGT-Temp").path) && fm.fileExists(atPath: temp.appending(path: "other/x").path))
    // Uninstall keeping the kits: only the database and what is not GenACGT's remain.
    for url in footprint.everything(keepDatabase: true) { try? fm.removeItem(at: url) }
    #expect(everyFile() == others.union(kits))
    #expect(footprint.leftovers(keepDatabase: true).isEmpty)
    // Uninstall with the kits: nothing of GenACGT's is left, its folder gone too.
    for url in footprint.everything(keepDatabase: false) { try? fm.removeItem(at: url) }
    #expect(everyFile() == others)
    #expect(!fm.fileExists(atPath: support.path) && footprint.leftovers(keepDatabase: false).isEmpty)
}
