import Foundation
import Testing
@testable import GenACGTKit

@Suite("A kit moved by hand")
struct KitMovedByHandTests {
    /// A kit's folder moved to another disk in the Finder: its recorded CRAM, in its GenACGT-CRAM folder, names the old place.
    @Test func itsRecordedFilesNameTheOldFolder() throws {
        let fm = FileManager.default
        let disk = fm.temporaryDirectory.appending(path: "moved-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: disk) }
        let kit = disk.appending(path: "PersonA-NG1", directoryHint: .isDirectory)
        let crams = kit.appending(path: "PersonA-NG1-GenACGT-CRAM", directoryHint: .isDirectory)
        try fm.createDirectory(at: crams, withIntermediateDirectories: true)
        let cram = crams.appending(path: "PersonA_NG1_GRCh38_30x.cram")
        fm.createFile(atPath: cram.path, contents: nil)
        let handle = try FileHandle(forWritingTo: cram)
        try handle.truncate(atOffset: UInt64(KitRelocation.bigFile) + 7)   // sparse: no 50 MB written
        try handle.close()
        let size = Int64(KitRelocation.bigFile) + 7
        let old = "/Volumes/Disk/KIT/PersonA-NG1"
        let records = [(path: old + "/PersonA-NG1-GenACGT-CRAM/PersonA_NG1_GRCh38_30x.cram", size: size),
                       (path: old + "/PersonA-NG1-GenACGT-Microarray/small.txt", size: Int64(100))]
        #expect(KitRelocation.movedRoot(records: records, in: kit) == old)
        // Another size, or a record already at this folder, is no move.
        #expect(KitRelocation.movedRoot(records: [(path: records[0].path, size: size + 1)], in: kit) == nil)
        #expect(KitRelocation.movedRoot(records: [(path: cram.path, size: size)], in: kit) == nil)
    }
}
