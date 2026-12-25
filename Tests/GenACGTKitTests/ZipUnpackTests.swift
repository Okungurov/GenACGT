import Foundation
import Testing
@testable import GenACGTKit

@Suite struct ZipUnpackTests {
    /// A ZIP never changes a file that is already in the kit's folder, brings the rest, and follows no link.
    @Test func aZIPLeavesWhatIsThere() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "genacgt-labzip-" + UUID().uuidString, directoryHint: .isDirectory)
        let outside = fm.temporaryDirectory.appending(path: "genacgt-labzip-outside-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: folder); try? fm.removeItem(at: outside) }
        let work = ZipUnpack.workFolder(in: folder)
        try fm.createDirectory(at: work.appending(path: "lane1"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: folder.appending(path: "report.txt"))
        try Data("same".utf8).write(to: folder.appending(path: "same.txt"))
        try Data("the ZIP's".utf8).write(to: work.appending(path: "report.txt"))
        try Data("same".utf8).write(to: work.appending(path: "same.txt"))
        try Data("new".utf8).write(to: work.appending(path: "lane1/reads.txt"))
        try fm.createSymbolicLink(at: work.appending(path: "link"), withDestinationURL: outside)

        let result = try ZipUnpack.moveIn(from: work, to: folder)
        #expect(result.moved.map(\.lastPathComponent) == ["reads.txt"])
        #expect(result.kept == ["report.txt"])
        #expect(try String(contentsOf: folder.appending(path: "report.txt"), encoding: .utf8) == "mine")
        #expect(try String(contentsOf: folder.appending(path: "lane1/reads.txt"), encoding: .utf8) == "new")
        #expect(!fm.fileExists(atPath: folder.appending(path: "link").path))

        ZipUnpack.removeLeftovers(in: folder)
        #expect(!fm.fileExists(atPath: work.path))
        #expect(fm.fileExists(atPath: folder.appending(path: "report.txt").path))
    }
}
