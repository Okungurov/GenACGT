import Testing
import Foundation
@testable import GenACGTKit

@Suite("Source folder: the folder above a kit's folder")
struct SourceFolderTests {
    /// A folder tree in a temporary place: `paths` are folders, files are the names ending in a file extension.
    private func tree(_ files: [String], folders: [String] = []) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "SourceFolder-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for folder in folders { try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true) }
        for file in files {
            let url = root.appending(path: file)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: Data())
        }
        return root
    }

    @Test("A root whose one kit folder holds the reads is that kit's folder")
    func kitReadsInOneSubfolder() throws {
        let root = try tree(["personu/PersonU_reads.bam"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(SourceFolder.narrowed(root).lastPathComponent == "personu")
    }

    @Test("A root whose one kit folder holds only GenACGT's result folders is that kit's folder")
    func kitResultsOnly() throws {
        let outer = try tree([], folders: ["2TB/personu/PersonU-GenACGT-BAM", "2TB/2TB-GenACGT-FASTQ"])
        defer { try? FileManager.default.removeItem(at: outer) }
        let root = outer.appending(path: "2TB")
        // The root's own results folder (2TB-GenACGT-FASTQ, named for the root) is never a kit's folder.
        #expect(SourceFolder.narrowed(root).lastPathComponent == "personu")
    }

    @Test("A kit's folder with Cram and its own GenACGT folders beside stays as chosen")
    func kitFolderWithItsResultsStays() throws {
        let root = try tree(["Cram/PersonA_T2T.cram"], folders: ["PersonA-GenACGT-BAM", "PersonA-GenACGT-Microarray"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(SourceFolder.narrowed(root) == root)
    }

    @Test("A folder with reads of its own stays as chosen")
    func ownReadsStay() throws {
        let root = try tree(["own.bam", "personu/PersonU_reads.bam"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(SourceFolder.narrowed(root) == root)
    }

    @Test("Two kits' folders are not guessed between: the root stays")
    func twoKitsStay() throws {
        let root = try tree(["personu/PersonU_reads.bam", "persons/PersonS_reads.bam"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(SourceFolder.narrowed(root) == root)
    }

    @Test("A kit folder itself stays as chosen (no subfolder holds a kit)")
    func kitFolderStays() throws {
        let root = try tree(["PersonU_reads.bam"], folders: ["empty"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(SourceFolder.narrowed(root) == root)
    }

    @Test("A root whose only subfolders are GenACGT's own stays as chosen")
    func onlyResultsStay() throws {
        let root = try tree([], folders: ["2TB-GenACGT-BAM", "GenACGT-FASTQ"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(SourceFolder.narrowed(root) == root)
    }
}
