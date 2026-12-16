import Testing
import Foundation
@testable import GenACGTKit

/// The lab's files put in a folder (`LabFolder`): what moves, what never does, and a move that cannot be made.
@Suite("Lab files put in a folder: only the lab's, all or nothing, and why not")
struct LabFolderTuckTests {
    private let later = Date.now.addingTimeInterval(300)

    private func folder(_ name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "labtuck-\(UUID().uuidString.prefix(8))/\(name)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func big(_ url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 60_000_000)
        try handle.close()
    }

    private func lock(_ url: URL, _ on: Bool) throws {
        try FileManager.default.setAttributes([.immutable: on], ofItemAtPath: url.path)
    }

    private func names(_ root: URL) -> Set<String> {
        Set(((try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []).filter { !$0.hasSuffix(".DS_Store") })
    }

    @Test("A Downloads folder as Source: the reads and their index move, nothing else")
    func onlyTheLabsFiles() throws {
        let root = try folder("Downloads")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try big(root.appending(path: "MyHeritage_full_sequencing.cram"))
        try Data("i".utf8).write(to: root.appending(path: "MyHeritage_full_sequencing.cram.crai"))
        for other in ["tax-return-2025.pdf", "passport-scan.jpeg", "recovery-codes.txt"] {
            try Data("x".utf8).write(to: root.appending(path: other))
        }
        let moves = LabFolder.moves(in: root, name: "MyHeritage-504630", now: later)
        #expect(moves.map { $0.from.lastPathComponent } == ["MyHeritage_full_sequencing.cram", "MyHeritage_full_sequencing.cram.crai"])
    }

    @Test("A name already taken in the kit's folder: nothing moves, so the CRAM and its index stay together")
    func allOrNothing() throws {
        let root = try folder("Delivery")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try big(root.appending(path: "lab.cram"))
        try Data("i".utf8).write(to: root.appending(path: "lab.cram.crai"))
        try FileManager.default.createDirectory(at: root.appending(path: "Kit"), withIntermediateDirectories: true)
        try big(root.appending(path: "Kit/lab.cram"))
        #expect(LabFolder.moves(in: root, name: "Kit", now: later).isEmpty)
    }

    @Test("A locked file: nothing moves, the kit's folder is not left behind, and the reason names the lock")
    func lockedFile() throws {
        let root = try folder("Delivery")
        let cram = root.appending(path: "lab.cram")
        try big(cram)
        try lock(cram, true)
        defer {
            try? lock(cram, false)
            try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
        }
        let outcome = LabFolder.tuck(in: root, name: "Kit", now: later)
        #expect(outcome.moved.isEmpty)
        #expect(outcome.failure?.file.lastPathComponent == "lab.cram")
        #expect(outcome.failure?.reason.contains("locked") == true)
        #expect(names(root) == ["lab.cram"])
    }

    @Test("A move that fails halfway puts back the files already moved")
    func halfwayGoesBack() throws {
        let root = try folder("Delivery")
        let r1 = root.appending(path: "sample_R1.fastq.gz"), r2 = root.appending(path: "sample_R2.fastq.gz")
        try big(r1)
        try big(r2)
        try lock(r2, true)
        defer {
            try? lock(r2, false)
            try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
        }
        let outcome = LabFolder.tuck(in: root, name: "Kit", now: later)
        #expect(outcome.failure?.file.lastPathComponent == "sample_R2.fastq.gz")
        #expect(names(root) == ["sample_R1.fastq.gz", "sample_R2.fastq.gz"])
    }

    @Test("A tuck that works moves the reads and names where they went")
    func tuckMoves() throws {
        let root = try folder("Delivery")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try big(root.appending(path: "lab.cram"))
        let outcome = LabFolder.tuck(in: root, name: "Kit", now: later)
        #expect(outcome.failure == nil)
        #expect(outcome.moved.map { $0.to.path } == [root.appending(path: "Kit/lab.cram").path])
        #expect(names(root) == ["Kit", "Kit/lab.cram"])
    }

    @Test("After a tuck, Open Kit on the Source narrows to the kit's folder for the lab's files")
    func narrowedIsTheTuckFolder() throws {
        // Why `loadReads` keeps the kit at its Source for that folder: taken as Source, the next tuck would nest the files again.
        let root = try folder("Downloaded")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try big(root.appending(path: "MyHeritage_full_sequencing.cram"))
        _ = LabFolder.tuck(in: root, name: "MyHeritage-504630", now: later)
        let tucked = try #require(LabFolder.folder(in: root, name: "MyHeritage-504630"))
        #expect(SourceFolder.narrowed(root).standardizedFileURL.resolvingSymlinksInPath().path
                == tucked.standardizedFileURL.resolvingSymlinksInPath().path)
    }
}
