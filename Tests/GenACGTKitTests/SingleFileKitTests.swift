import Testing
import Foundation
@testable import GenACGTKit

/// One file of reads opened as a kit (#9): its folder when it is the kit's own, else a folder made for it.
@Suite("One file opened as a kit")
struct SingleFileKitTests {
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "singlefile-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func touch(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    @Test("A CRAM alone in its folder: that folder is the kit")
    func aloneInItsFolder() throws {
        let base = try root()
        defer { try? FileManager.default.removeItem(at: base) }
        let cram = base.appending(path: "Kit/lab.cram")
        try touch(cram)
        try touch(base.appending(path: "Kit/notes.txt"))
        #expect(SingleFileKit.plan(for: cram, home: base) == .folder(cram.deletingLastPathComponent()))
    }

    @Test("Two CRAMs in one folder: the one opened goes into a folder of its own with its index")
    func besideAnotherKit() throws {
        let base = try root()
        defer { try? FileManager.default.removeItem(at: base) }
        let cram = base.appending(path: "In/MyHeritage_full_sequencing.cram")
        try touch(cram)
        try touch(base.appending(path: "In/MyHeritage_full_sequencing.cram.crai"))
        try touch(base.appending(path: "In/other.cram"))
        try touch(base.appending(path: "In/tax.pdf"))
        guard case .separate(let folder, let moves) = SingleFileKit.plan(for: cram, home: base) else { Issue.record("not separated"); return }
        #expect(folder.lastPathComponent == "MyHeritage_full_sequencing")
        #expect(moves.map(\.from.lastPathComponent) == ["MyHeritage_full_sequencing.cram", "MyHeritage_full_sequencing.cram.crai"])
        try SingleFileKit.separate(folder: folder, moves: moves)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "MyHeritage_full_sequencing.cram").path))
        #expect(FileManager.default.fileExists(atPath: base.appending(path: "In/other.cram").path))
    }

    @Test("A CRAM alone in Downloads still gets a folder of its own")
    func downloads() throws {
        let base = try root()
        defer { try? FileManager.default.removeItem(at: base) }
        let cram = base.appending(path: "Downloads/lab.cram")
        try touch(cram)
        guard case .separate(let folder, let moves) = SingleFileKit.plan(for: cram, home: base) else { Issue.record("not separated"); return }
        #expect(folder.lastPathComponent == "lab")
        #expect(moves.count == 1)
    }

    @Test("A FASTQ's mate goes with it, and the folder is named without R1")
    func pair() throws {
        let base = try root()
        defer { try? FileManager.default.removeItem(at: base) }
        let r1 = base.appending(path: "Downloads/sample_R1.fastq.gz")
        try touch(r1)
        try touch(base.appending(path: "Downloads/sample_R2.fastq.gz"))
        guard case .separate(let folder, let moves) = SingleFileKit.plan(for: r1, home: base) else { Issue.record("not separated"); return }
        #expect(folder.lastPathComponent == "sample")
        #expect(moves.map(\.from.lastPathComponent) == ["sample_R1.fastq.gz", "sample_R2.fastq.gz"])
    }

    @Test("A file that is not reads is no kit")
    func notReads() throws {
        let base = try root()
        defer { try? FileManager.default.removeItem(at: base) }
        let pdf = base.appending(path: "Kit/report.pdf")
        try touch(pdf)
        #expect(SingleFileKit.plan(for: pdf, home: base) == .notReads)
    }
}
