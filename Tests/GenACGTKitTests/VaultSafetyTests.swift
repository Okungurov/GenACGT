import Foundation
import SQLite3
import Testing
@testable import GenACGTKit

/// The kits database keeps a person's health data only while the kit is there, copies it before a schema change, and
/// lets several threads write to it without one thread's transaction taking another's writes.
@Suite("The kits database keeps health data only as long as the kit")
struct VaultSafetyTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "GenACGTVault-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A raw statement on the file, outside the vault (to set what a test needs: an older schema, an auto_vacuum mode).
    private func raw(_ url: URL, _ sql: String) {
        var db: OpaquePointer?
        sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close_v2(db) }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    @Test func deletingAKitRemovesItsHealthDataAndKeepsTheRest() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = try SessionVault(url: dir.appending(path: "db.sqlite"))
        let reads = dir.appending(path: "reads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: reads, withIntermediateDirectories: true)
        let file = reads.appending(path: "genome.bam")
        try Data("x".utf8).write(to: file)

        let session = try vault.createSession(name: "Kit")
        try vault.setFolder(reads, role: .input, for: session.id)
        try vault.setFileResult("health", Data("findings".utf8), for: file)
        try vault.setFileResult("healthreads", Data("reads".utf8), for: file)
        try vault.setFileResult("stats", Data("stats".utf8), for: file)

        try vault.delete(session.id)

        #expect(try vault.fileResult("health", for: file) == nil)
        #expect(try vault.fileResult("healthreads", for: file) == nil)
        #expect(try vault.fileResult("stats", for: file) == Data("stats".utf8))
    }

    @Test func withdrawingConsentRemovesHealthDataOfEveryFileOfTheKit() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = try SessionVault(url: dir.appending(path: "db.sqlite"))
        let reads = dir.appending(path: "reads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: reads, withIntermediateDirectories: true)
        let bam = reads.appending(path: "a.bam"), cram = reads.appending(path: "a.cram")
        try Data("b".utf8).write(to: bam)
        try Data("c".utf8).write(to: cram)

        let session = try vault.createSession(name: "Kit")
        try vault.setFolder(reads, role: .input, for: session.id)
        try vault.setFileResult("health", Data("h1".utf8), for: bam)
        try vault.setFileResult("pharmcat", Data("p".utf8), for: cram)
        try vault.setFileResult("haplogroups", Data("y".utf8), for: cram)

        try vault.removeHealthResults(for: session.id)

        #expect(try vault.fileResult("health", for: bam) == nil)
        #expect(try vault.fileResult("pharmcat", for: cram) == nil)
        #expect(try vault.fileResult("haplogroups", for: cram) == Data("y".utf8))
    }

    /// Two kits with the shared Results of Settings: one's withdrawal, and a blank session dropped, leave the other's findings.
    @Test func theSharedResultsFolderIsNotOneKitsOwn() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = try SessionVault(url: dir.appending(path: "db.sqlite"))
        let results = dir.appending(path: "Results", directoryHint: .isDirectory)
        func kit(_ name: String, in parent: URL) throws -> (WGSSession, URL) {
            let source = parent.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            let file = source.appending(path: "\(name).cram")
            try Data(name.utf8).write(to: file)
            let session = try vault.createSession(name: name)
            try vault.setFolder(source, role: .input, for: session.id)
            try vault.setFolder(results, role: .output, for: session.id)
            try vault.setFileResult("health", Data(name.utf8), for: file)
            return (session, file)
        }
        let (one, a) = try kit("one", in: results), (_, b) = try kit("two", in: results)

        let blank = try vault.createSession(name: "Blank")
        try vault.setFolder(results, role: .output, for: blank.id)
        try vault.delete(blank.id)
        #expect(try vault.fileResult("health", for: a) != nil)
        #expect(try vault.fileResult("health", for: b) != nil)

        try vault.removeHealthResults(for: one.id)
        #expect(try vault.fileResult("health", for: a) == nil)
        #expect(try vault.fileResult("health", for: b) != nil)
    }

    /// Findings of a file outside Source go with the kit: in the folder chosen for its results, recorded anywhere, or read
    /// before the kit moved to another disk. Another kit's in the same chosen folder stay.
    @Test func findingsOutsideSourceGoWithTheKit() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = try SessionVault(url: dir.appending(path: "db.sqlite"))
        func made(_ path: String) throws -> URL {
            let file = dir.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: file)
            try vault.setFileResult("health", Data(path.utf8), for: file)
            return file
        }
        let one = try vault.createSession(name: "One"), two = try vault.createSession(name: "Two")
        try vault.setFolder(dir.appending(path: "one"), role: .input, for: one.id)
        try vault.setFolder(dir.appending(path: "two"), role: .input, for: two.id)
        for id in [one.id, two.id] {
            try vault.setOverride(id, key: WGSSession.resultsPlaceKey, value: dir.appending(path: "chosen").standardizedFileURL.path)
        }
        let loose = try made("chosen/loose.cram"), others = try made("chosen/two.cram"), apart = try made("apart/one.bam")
        let moved = try made("old/one.T2T.cram")
        for (id, file) in [(two.id, others), (one.id, apart), (one.id, dir.appending(path: "new/one.T2T.cram"))] {
            try vault.addArtifact(ArtifactRecord(sessionID: id, runID: nil, stage: .cram, assembly: "GRCh38", path: file.path, coverage: nil, size: 1))
        }
        try FileManager.default.removeItem(at: moved)

        try vault.delete(one.id)
        #expect(try vault.fileResult("health", for: loose) == nil)
        #expect(try vault.fileResult("health", for: apart) == nil)
        #expect(try vault.fileResult("health", named: "one.T2T.cram") == nil)
        #expect(try vault.fileResult("health", for: others) != nil)
    }

    @Test func aMovedKitsResultsFollowItAndOneFileHasOneRecord() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = try SessionVault(url: dir.appending(path: "db.sqlite"))
        let old = dir.appending(path: "old"), new = dir.appending(path: "new")
        for folder in [old, new] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let before = old.appending(path: "a.cram"), after = new.appending(path: "a.cram")
        try Data("a".utf8).write(to: before)
        try vault.setFileResult("health", Data("h".utf8), for: before)
        // Another disk: a new file with the same bytes, the old one gone.
        try Data("a".utf8).write(to: after)
        try FileManager.default.removeItem(at: before)
        try vault.repointResults(from: old.path, to: new.path)
        #expect(try vault.fileResults(kind: "health", under: new.path).map(\.path) == [after.path])
        #expect(try vault.fileResult("health", for: after) == Data("h".utf8))

        let session = try vault.createSession(name: "Kit")
        for (path, size) in [(before.path, Int64(1)), (after.path, 2)] {
            try vault.addArtifact(ArtifactRecord(sessionID: session.id, runID: nil, stage: .cram, assembly: "GRCh38", path: path, coverage: nil, size: size,
                                                 createdAt: Date(timeIntervalSince1970: TimeInterval(size))))
        }
        for record in try vault.artifacts(for: session.id) { try vault.updateArtifactPaths(record.id, path: after.path, companions: []) }
        #expect(try vault.mergeRepeatedArtifacts() == 1)
        #expect(try vault.artifacts(for: session.id).map(\.size) == [2])
    }

    @Test func removingOneFilesResultLeavesAnotherKitsFileOfTheSameName() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = try SessionVault(url: dir.appending(path: "db.sqlite"))
        let first = dir.appending(path: "one", directoryHint: .isDirectory), second = dir.appending(path: "two", directoryHint: .isDirectory)
        for folder in [first, second] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let a = first.appending(path: "AncestryDNA.txt"), b = second.appending(path: "AncestryDNA.txt")
        try Data("same size".utf8).write(to: a)
        try Data("same size".utf8).write(to: b)
        try vault.setFileResult("chip", Data("A".utf8), for: a)
        try vault.setFileResult("chip", Data("B".utf8), for: b)

        // The file is gone: its result goes by its path only, not by its name.
        try FileManager.default.removeItem(at: a)
        try vault.removeFileResult("chip", for: a)

        #expect(try vault.fileResult("chip", for: b) == Data("B".utf8))
    }

    @Test func twoKitsFilesOfOneNameAndSizeKeepTheirOwnResults() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = try SessionVault(url: dir.appending(path: "db.sqlite"))
        let first = dir.appending(path: "A", directoryHint: .isDirectory), second = dir.appending(path: "B", directoryHint: .isDirectory)
        for folder in [first, second] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let a = first.appending(path: "sample.bam"), b = second.appending(path: "sample.bam")
        try Data("one hundred".utf8).write(to: a)
        try Data("one hundred".utf8).write(to: b)
        try vault.setFileResult("health", Data("A".utf8), for: a)

        // B has none of its own yet: A's is not B's.
        #expect(try vault.fileResult("health", for: b) == nil)
        try vault.setFileResult("health", Data("B".utf8), for: b)
        #expect(try vault.fileResult("health", for: a) == Data("A".utf8))
        #expect(try vault.fileResult("health", for: b) == Data("B".utf8))
        // A gone file's result by name is its own, never that of the file still on the disk.
        try FileManager.default.removeItem(at: a)
        #expect(try vault.fileResult("health", named: "sample.bam", path: a.path) == Data("A".utf8))
        // Back from cold storage (a new inode, the old one gone): its row is found by name and size and taken over.
        try Data("one hundred".utf8).write(to: a)
        #expect(try vault.fileResult("health", for: a) == Data("A".utf8))
    }

    @Test func aSchema14FileKeysResultsByInode() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "GenACGTAllkitsinfo.sqlite")
        let file = dir.appending(path: "x.bam")
        try Data("x".utf8).write(to: file)
        try SessionVault(url: url).setFileResult("stats", Data("s".utf8), for: file)
        raw(url, "PRAGMA user_version = 14")

        let vault = try SessionVault(url: url)
        #expect(try vault.fileResult("stats", for: file) == Data("s".utf8))
    }

    @Test func aFileMadeBeforeSchemaChangeIsCopiedFirst() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "GenACGTAllkitsinfo.sqlite")
        _ = try SessionVault(url: url).createSession(name: "Kit before")
        raw(url, "PRAGMA user_version = 13")

        _ = try SessionVault(url: url)

        let snapshot = dir.appending(path: "Backups").appending(path: SessionVault.snapshotName)
        #expect(FileManager.default.fileExists(atPath: snapshot.path))
        // The copy holds the kit as it was.
        #expect(try SessionVault(url: snapshot).allSessions().map(\.name) == ["Kit before"])
    }

    @Test func theSnapshotIsOneFileWrittenOverAtEachSchemaChange() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "GenACGTAllkitsinfo.sqlite")
        _ = try SessionVault(url: url)
        for version in ["13", "13"] {
            raw(url, "PRAGMA user_version = \(version)")
            _ = try SessionVault(url: url)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.appending(path: "Backups").path)
        #expect(names == [SessionVault.snapshotName])
    }

    /// A file older than schema 13 was made before the first release, whose migrations are gone: refused, and left as it was.
    @Test func aDatabaseOlderThanSchema13IsRefusedUnchanged() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "GenACGTAllkitsinfo.sqlite")
        _ = try SessionVault(url: url).createSession(name: "Kit of then")
        raw(url, "PRAGMA user_version = 12")
        #expect(throws: VaultError.self) { try SessionVault(url: url) }
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "Backups").path))
        raw(url, "PRAGMA user_version = 13")
        #expect(try SessionVault(url: url).allSessions().map(\.name) == ["Kit of then"])
    }

    @Test func aDatabaseWithoutIncrementalVacuumGetsItAtOpening() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "db.sqlite")
        _ = try SessionVault(url: url)
        raw(url, "PRAGMA auto_vacuum = NONE; VACUUM;")

        _ = try SessionVault(url: url)

        var db: OpaquePointer?
        sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close_v2(db) }
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "PRAGMA auto_vacuum", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        #expect(sqlite3_step(statement) == SQLITE_ROW)
        #expect(sqlite3_column_int(statement, 0) == 2)
    }

    @Test func writesFromSeveralThreadsAllLand() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = try SessionVault(url: dir.appending(path: "db.sqlite"))
        let session = try vault.createSession(name: "Busy")
        let files = try (0..<40).map { index -> URL in
            let file = dir.appending(path: "file\(index).txt")
            try Data("\(index)".utf8).write(to: file)
            return file
        }

        // The vault is used from several threads on purpose: that is what the lock is for.
        nonisolated(unsafe) let shared = vault
        DispatchQueue.concurrentPerform(iterations: files.count) { index in
            try? shared.setFileResult("stats", Data("\(index)".utf8), for: files[index])
            _ = try? shared.addEvent(JournalEvent(sessionID: session.id, kind: .check, title: "Check \(index)"))
        }

        #expect(try files.indices.allSatisfy { try vault.fileResult("stats", for: files[$0]) == Data("\($0)".utf8) })
        #expect(try vault.events(for: session.id).count == files.count)
    }

    @Test func aResultFollowsItsFileWhenItIsMovedOnTheSameDisk() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = try SessionVault(url: dir.appending(path: "db.sqlite"))
        let before = dir.appending(path: "Source", directoryHint: .isDirectory), after = dir.appending(path: "Moved", directoryHint: .isDirectory)
        for folder in [before, after] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let file = before.appending(path: "lab.bam")
        try Data("reads".utf8).write(to: file)
        try vault.setFileResult("stats", Data("s".utf8), for: file)

        try FileManager.default.moveItem(at: file, to: after.appending(path: "lab.bam"))
        let missing = try vault.missingResults(under: [before])
        #expect(missing.count == 1)

        let moves = MovedResults.locate(missing, under: [after])
        try vault.repointResults(moves)

        #expect(try vault.missingResults(under: [before]).isEmpty)
        #expect(try vault.fileResultFiles(under: after.path).keys.contains("lab.bam"))
    }

    @Test func aCopyBeforeASchemaChangeHoldsNoHealthData() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "GenACGTAllkitsinfo.sqlite")
        let vault = try SessionVault(url: url)
        let session = try vault.createSession(name: "Kit with findings")
        let reads = dir.appending(path: "reads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: reads, withIntermediateDirectories: true)
        let file = reads.appending(path: "genome.bam")
        try Data("g".utf8).write(to: file)
        try vault.setFolder(reads, role: .input, for: session.id)
        try vault.setFileResult("health", Data("findings".utf8), for: file)
        try vault.setFileResult("stats", Data("stats".utf8), for: file)
        raw(url, "PRAGMA user_version = 13")

        _ = try SessionVault(url: url)

        let copy = try SessionVault(url: dir.appending(path: "Backups").appending(path: SessionVault.snapshotName))
        #expect(try copy.fileResult("health", for: file) == nil)
        #expect(try copy.fileResult("stats", for: file) == Data("stats".utf8))
        #expect(try copy.allSessions().map(\.name) == ["Kit with findings"])
    }
}
