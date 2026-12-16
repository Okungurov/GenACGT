import Testing
import Foundation
@testable import GenACGTKit

/// One folder holding several people's kits loose side by side: each kit's reads into a folder of its own.
@Suite("Several kits in one folder")
struct KitSplitTests {
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "kitsplit-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func touch(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    @Test("One kit, or a BAM and its Y cut of one kit, is not several")
    func oneKit() {
        let a = URL(fileURLWithPath: "/k/a.bam"), b = URL(fileURLWithPath: "/k/a_Y.bam"), c = URL(fileURLWithPath: "/k/x.cram")
        let grouped = KitSplit.group([("GFX0000001", [a]), ("gfx0000001", [b]), (nil, [c])])
        #expect(!KitSplit.isSeveral(grouped.kits))
        #expect(grouped.kits.count == 1 && grouped.kits[0].reads == [a, b])
        #expect(grouped.left == [c])
    }

    @Test("Three people's CRAMs: each into its kit's folder with its index and MD5; the rest stays")
    func threeKits() throws {
        let base = try root()
        defer { try? FileManager.default.removeItem(at: base) }
        for name in ["NG11111111.cram", "NG11111111.cram.crai", "NG11111111.cram.md5", "DN000002.bam", "DN000002.bai",
                     "GRC000000003.cram", "GRC000000003.crai", "unknown.cram", "notes.txt"] {
            try touch(base.appending(path: name))
        }
        let grouped = KitSplit.group([
            ("NG11111111", [base.appending(path: "NG11111111.cram")]),
            ("DN000002", [base.appending(path: "DN000002.bam")]),
            ("GRC000000003", [base.appending(path: "GRC000000003.cram")]),
            (nil, [base.appending(path: "unknown.cram")]),
        ])
        #expect(KitSplit.isSeveral(grouped.kits))
        let plan = KitSplit.plan(root: base, kits: grouped.kits, left: grouped.left)
        #expect(plan.parts.map(\.kit) == ["DN000002", "GRC000000003", "NG11111111"])
        #expect(plan.parts[2].moves.map(\.from.lastPathComponent) == ["NG11111111.cram", "NG11111111.cram.crai", "NG11111111.cram.md5"])
        #expect(plan.left.map(\.lastPathComponent) == ["unknown.cram"])
        for part in plan.parts { try KitSplit.carry(part) }
        let fm = FileManager.default
        #expect(fm.fileExists(atPath: base.appending(path: "NG11111111/NG11111111.cram.crai").path))
        #expect(fm.fileExists(atPath: base.appending(path: "DN000002/DN000002.bai").path))
        #expect(fm.fileExists(atPath: base.appending(path: "notes.txt").path))
        #expect(fm.fileExists(atPath: base.appending(path: "unknown.cram").path))
        // The folder now holds several kits' folders: Open Kit keeps it as chosen, never guessing between them.
        #expect(SourceFolder.narrowed(base) == base)
    }

    @Test("A name taken in the kit's folder leaves that kit's files where they are")
    func nameTaken() throws {
        let base = try root()
        defer { try? FileManager.default.removeItem(at: base) }
        try touch(base.appending(path: "NG11111111.cram"))
        try touch(base.appending(path: "NG11111111/NG11111111.cram"))
        try touch(base.appending(path: "DN000002.bam"))
        let plan = KitSplit.plan(root: base, kits: [
            .init(id: "NG11111111", reads: [base.appending(path: "NG11111111.cram")]),
            .init(id: "DN000002", reads: [base.appending(path: "DN000002.bam")]),
        ])
        #expect(plan.parts.map(\.kit) == ["DN000002"])
        #expect(plan.left.map(\.lastPathComponent) == ["NG11111111.cram"])
    }
}
