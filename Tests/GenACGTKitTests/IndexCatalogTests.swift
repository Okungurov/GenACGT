import Foundation
import Testing
@testable import GenACGTKit

@Suite struct IndexCatalogTests {
    /// A FASTA, an "index" of two files packed as GenACGT's archives are, and the list entry that describes them.
    private func fixture() async throws -> (folder: URL, fasta: URL, archive: URL, entry: IndexCatalog.Entry) {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "genacgt-indexcatalog-\(UUID().uuidString)", directoryHint: .isDirectory)
        let packed = folder.appending(path: "packed", directoryHint: .isDirectory)
        try fm.createDirectory(at: packed, withIntermediateDirectories: true)
        let fasta = folder.appending(path: "tiny.fa")
        try Data(">chr1\nACGTACGTACGT\n".utf8).write(to: fasta)
        try Data(repeating: 7, count: 4_096).write(to: packed.appending(path: "index.mbw"))
        try Data(repeating: 9, count: 512).write(to: packed.appending(path: "index.l2b"))
        let archive = folder.appending(path: "tiny.minibwa.tar.xz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-cJf", archive.path, "-C", packed.path, "index.mbw", "index.l2b"]
        try tar.run()
        tar.waitUntilExit()
        #expect(tar.terminationStatus == 0)
        let entry = IndexCatalog.Entry(fasta: "tiny.fa", fastaBytes: InputScanner.size(fasta), fastaMD5: try await Checksum.md5(of: fasta),
                                       engine: AlignerEngine.minibwa.rawValue, tool: "minibwa test", url: archive, bytes: InputScanner.size(archive),
                                       sha256: try IndexInstaller.sha256(of: archive), files: [".mbw": 4_096, ".l2b": 512])
        return (folder, fasta, archive, entry)
    }

    @Test func aDownloadedIndexIsCheckedThenPutBesideItsFasta() async throws {
        let (folder, fasta, archive, entry) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        // The list is read from JSON and offers the index by the FASTA's size and the aligner.
        let file = folder.appending(path: "catalog.json")
        try JSONEncoder().encode(IndexCatalog(indexes: [entry])).write(to: file)
        let catalog = IndexCatalog.load(from: file)
        #expect(catalog.entry(forFastaOfSize: entry.fastaBytes, engine: .minibwa) == entry)
        #expect(catalog.entry(forFastaOfSize: entry.fastaBytes, engine: .bwaMem) == nil)
        #expect(catalog.entry(forFastaOfSize: entry.fastaBytes + 1, engine: .minibwa) == nil)
        #expect(IndexCatalog.load(from: folder.appending(path: "none.json")).indexes.isEmpty)
        // While the Zenodo record is not published its addresses hold RECORD: nothing is offered, the index is built here.
        var unpublished = entry
        unpublished.url = URL(string: "https://zenodo.org/records/RECORD/files/tiny.fa.minibwa.tar.xz")!
        let draft = folder.appending(path: "draft.json")
        try JSONEncoder().encode(IndexCatalog(indexes: [unpublished])).write(to: draft)
        #expect(IndexCatalog.load(from: draft).indexes.isEmpty && IndexCatalog.load(from: draft, published: false).indexes.count == 1)
        #expect(try await IndexInstaller.matches(fasta, entry))

        // Under another name, the same FASTA still takes it; the index is named after the FASTA it lands beside.
        let renamed = folder.appending(path: "mine.fa")
        try FileManager.default.copyItem(at: fasta, to: renamed)
        try IndexInstaller.install(archive: archive, entry: entry, beside: renamed)
        #expect(InputScanner.size(URL(fileURLWithPath: renamed.path + ".mbw")) == 4_096)
        #expect(InputScanner.size(URL(fileURLWithPath: renamed.path + ".l2b")) == 512)
        #expect(ReferenceGuardian.inspect(fasta: renamed).hasMinibwaIndex)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!left.contains { $0.hasPrefix(".genacgt-index-") })
    }

    @Test func anIndexThatDoesNotCheckLeavesTheFolderAsItWas() async throws {
        let (folder, fasta, archive, entry) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Another FASTA of the same size: the MD5 tells.
        let other = folder.appending(path: "other.fa")
        try Data(">chr1\nACGTACGTACGA\n".utf8).write(to: other)
        #expect(try await IndexInstaller.matches(other, entry) == false)
        // An archive that is not the one listed.
        var wrongSum = entry
        wrongSum.sha256 = String(repeating: "0", count: 64)
        #expect(throws: IndexInstallError.damaged(archive.lastPathComponent)) {
            try IndexInstaller.install(archive: archive, entry: wrongSum, beside: fasta)
        }
        // An archive whose files are not the ones listed.
        var wrongFile = entry
        wrongFile.files[".mbw"] = 5_000
        #expect(throws: IndexInstallError.incomplete("index.mbw")) {
            try IndexInstaller.install(archive: archive, entry: wrongFile, beside: fasta)
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!left.contains { $0.hasSuffix(".mbw") || $0.hasSuffix(".l2b") || $0.hasPrefix(".genacgt-index-") })
        #expect(!ReferenceGuardian.inspect(fasta: fasta).hasMinibwaIndex)
    }

    /// The archives `tools/make_index_archives.sh` packed, taken as a download would be: each FASTA checked against
    /// the list, each archive checked and unpacked by `IndexInstaller`, each file compared byte for byte with the index
    /// it was packed from. Runs only when told where they are (about 15 GB of archives, ten minutes):
    ///   GENACGT_INDEX_ARCHIVES=<folder with catalog.json> GENACGT_INDEX_FASTAS=<folder with the FASTAs and indexes> tools/test.sh --filter packedArchives
    @Test func packedArchivesInstallAsListed() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let archives = env["GENACGT_INDEX_ARCHIVES"].map({ URL(fileURLWithPath: $0, isDirectory: true) }),
              let fastas = env["GENACGT_INDEX_FASTAS"].map({ URL(fileURLWithPath: $0, isDirectory: true) }) else { return }
        let catalog = IndexCatalog.load(from: archives.appending(path: "catalog.json"), published: false)
        #expect(!catalog.indexes.isEmpty, "no catalog.json in \(archives.path)")
        let fm = FileManager.default
        for entry in catalog.indexes {
            let fasta = fastas.appending(path: entry.fasta)
            let archive = archives.appending(path: entry.url.lastPathComponent)
            #expect(catalog.entry(forFastaOfSize: InputScanner.size(fasta), engine: try #require(entry.alignerEngine)) == entry)
            #expect(try await IndexInstaller.matches(fasta, entry), "\(entry.fasta) is not the FASTA the list names")
            // Beside a stand-in FASTA in a scratch folder on the archives' disk: the installer names the files after it.
            let scratch = archives.appending(path: ".check-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
            try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: scratch) }
            let standIn = scratch.appending(path: "reference.fa")
            let started = Date.now
            try IndexInstaller.install(archive: archive, entry: entry, beside: standIn)
            print("INDEX \(entry.id): checked and unpacked in \(Int(Date.now.timeIntervalSince(started))) s")
            for suffix in entry.files.keys.sorted() {
                #expect(fm.contentsEqual(atPath: standIn.path + suffix, andPath: fasta.path + suffix), "\(entry.id) \(suffix) differs from the index it was packed from")
            }
            #expect((try fm.contentsOfDirectory(atPath: scratch.path)).sorted() == entry.files.keys.map { "reference.fa" + $0 }.sorted())
        }
    }
}

/// samtools-rs' minibwa builds every minibwa index, in blocks (-l) below 64 GB: minibwa itself is built without that builder
/// (its GPL part, `make gpl=0`), and the files are the same byte for byte (docs/PERFORMANCE.md, 24 December 2026).
@Test func thePortBuildsTheMinibwaIndexInBlocksOnAMacWithLessMemory() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "index-step-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fasta = folder.appending(path: "tiny.fa")
    try Data(">chr1\nACGTACGT\n".utf8).write(to: fasta)
    let reference = ReferenceGuardian.inspect(fasta: fasta)
    func bin(_ name: String) -> URL { URL(fileURLWithPath: "/tools/\(name)") }
    let own = ToolSet(samtools: bin("samtools"), bcftools: bin("bcftools"), mem4: bin("bwa-mem4"), minibwa: bin("minibwa"), environment: [:])
    func command(_ tools: ToolSet, gigabytes: UInt64) throws -> ToolCommand {
        let step = try #require(Pipelines.referenceSteps(reference, tools: tools, engine: .minibwa, memory: gigabytes << 30).last)
        #expect(step.allowsSwap && step.title.hasPrefix("Build the minibwa index"))
        guard case .chains(let chains, _) = step.work else { throw CocoaError(.featureUnsupported) }
        return try #require(chains.first?.commands.first)
    }
    let port = bin("samtools-rs/minibwa")
    for on in [true, false] {   // whatever the switch for the mapping says
        let tools = own.with(minibwaRS: port, on: on)
        #expect(try command(tools, gigabytes: 24) == ToolCommand(port, ["index", "-l", fasta.path, fasta.path]))
        #expect(try command(tools, gigabytes: 128) == ToolCommand(port, ["index", fasta.path, fasta.path]))
    }
    // Without the port: minibwa's own builder, which has no -l and says so with "using swap".
    #expect(try command(own, gigabytes: 24) == ToolCommand(bin("minibwa"), ["index", fasta.path, fasta.path]))
    #expect(IndexTime.minibwaText(port: nil, memory: 24 << 30).hasSuffix("using swap") && !IndexTime.minibwaText(port: port, memory: 24 << 30).contains("swap"))
}
