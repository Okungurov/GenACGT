import Foundation
import SQLite3
import Testing
@testable import GenACGTKit

/// A kit's history says each thing once, keeps no health finding, and leaves out GenACGT's decisions and failed tries.
@Suite struct KitHistoryTests {
    private let kit = UUID()
    private let start = Date(timeIntervalSince1970: 1_795_000_000)

    private func event(_ kind: JournalEvent.Kind, _ title: String, _ detail: String = "", at minutes: Double) -> JournalEvent {
        JournalEvent(sessionID: kit, at: start.addingTimeInterval(minutes * 60), kind: kind, title: title, detail: detail)
    }

    @Test func theLastLineWordForWordIsARepeat() {
        let earlier = [event(.problem, "Problem: x.bam", "more than one person's DNA", at: 0)]
        #expect(KitHistory.isRepeat(event(.problem, "Problem: x.bam", "more than one person's DNA", at: 5), after: earlier))
        #expect(!KitHistory.isRepeat(event(.problem, "Problem: x.bam", "mates out of step", at: 5), after: earlier))
    }

    /// A file that went and came back is history each time: only the kit's last line counts, not any line before.
    @Test func aFileThatCameBackIsWrittenAgain() {
        let earlier = [event(.added, "Added to Source: x.cram", at: 0), event(.gone, "Gone from Source: x.cram", at: 10)]
        #expect(!KitHistory.isRepeat(event(.added, "Added to Source: x.cram", at: 20), after: earlier))
    }

    /// The same branch read again (another file, another build) is no news; a new branch is, and so is going back.
    @Test func aHaplogroupIsWrittenWhenItsBranchChanges() {
        let first = event(.haplogroup, "Y R-Y601254 · GRCh37", "YFull tree v14.06.0, 5 derived on a.bam", at: 0)
        let mt = event(.haplogroup, "mtDNA H2a2a1 · GRCh37", at: 1)
        #expect(KitHistory.isRepeat(event(.haplogroup, "Y R-Y601254 · T2T", "7 derived on b.bam", at: 5), after: [first, mt]))
        let changed = event(.haplogroup, "Y R-Y533439 · new YTree", "Was R-Y601254.", at: 6)
        #expect(!KitHistory.isRepeat(changed, after: [first, mt]))
        #expect(!KitHistory.isRepeat(event(.haplogroup, "Y R-Y601254 · GRCh37", at: 9), after: [first, mt, changed]))
        #expect(KitHistory.isRepeat(event(.haplogroup, "mtDNA H2a2a1 · YFull MTree", at: 9), after: [first, mt, changed]))
    }

    /// A new database gives the room deletes free back without a full VACUUM, and keeps its write-ahead file small.
    @Test func roomFreedByDeletesGoesBackToTheDisk() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "room-\(UUID().uuidString).sqlite")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let vault = try SessionVault(url: url)
        func pragma(_ name: String) -> Int32 {
            var db: OpaquePointer?, statement: OpaquePointer?
            guard sqlite3_open(url.path, &db) == SQLITE_OK else { return -1 }
            defer { sqlite3_close(db) }
            sqlite3_prepare_v2(db, "PRAGMA \(name)", -1, &statement, nil)
            defer { sqlite3_finalize(statement) }
            return sqlite3_step(statement) == SQLITE_ROW ? sqlite3_column_int(statement, 0) : -1
        }
        #expect(pragma("auto_vacuum") == 2)
        var noise = Data(count: 3_000_000)
        _ = noise.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        try vault.setShared("ypileup", "orphan", noise)
        #expect(pragma("freelist_count") == 0)
        #expect(try vault.collectPileups(grace: 0) == 1)
        #expect(pragma("freelist_count") == 0)
    }

}
