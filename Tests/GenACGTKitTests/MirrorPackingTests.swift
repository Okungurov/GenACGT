import Foundation
import Testing
@testable import GenACGTKit

@Suite("The mirror's packing")
struct MirrorPackingTests {
    /// Version 1 of the record holds gzip; version 2 a .tar.xz with the FASTA in it (17% smaller): told by the file's name.
    @Test func aTarXZMirrorIsUnpackedWithTarAndAGzipOneWithGzip() throws {
        var entry = try #require(ReferenceCatalog.main.first)
        entry.mirror = URL(string: "https://zenodo.org/records/1/files/\(entry.fileName).tar.xz")
        #expect(entry.mirrorPacking == "tar:" + entry.fileName)
        entry.mirror = URL(string: "https://zenodo.org/records/1/files/\(entry.fileName).gz")
        #expect(entry.mirrorPacking == "gz")
        entry.mirror = nil
        #expect(entry.mirrorPacking == "gz")
    }
}
