import Testing
import Foundation
@testable import GenACGTKit

@Suite("Tools kept for the launch")
struct LaunchToolsTests {
    @Test("The bundle's tools are cloned for this launch, and an ended launch's copy goes")
    func snapshot() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appending(path: "launchtools-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: base) }
        let bundled = base.appending(path: "App/BundledResources/bin", directoryHint: .isDirectory)
        try fm.createDirectory(at: bundled, withIntermediateDirectories: true)
        try Data("tool".utf8).write(to: bundled.appending(path: "samtools"))
        let caches = base.appending(path: "Caches", directoryHint: .isDirectory)
        try fm.createDirectory(at: caches.appending(path: "launch-11"), withIntermediateDirectories: true)
        try fm.createDirectory(at: caches.appending(path: "launch-12"), withIntermediateDirectories: true)
        let copy = try #require(LaunchTools.snapshot(of: bundled.deletingLastPathComponent(), into: caches, pid: 10, isRunning: { $0 == 12 }))
        #expect(fm.fileExists(atPath: copy.appending(path: "bin/samtools").path))
        #expect(copy.path.hasSuffix("launch-10/BundledResources"))
        #expect(!fm.fileExists(atPath: caches.appending(path: "launch-11").path))
        #expect(fm.fileExists(atPath: caches.appending(path: "launch-12").path))
        // The app's own changes (brew upgrade) don't reach the copy.
        try Data("new".utf8).write(to: bundled.appending(path: "samtools"))
        #expect(try String(contentsOf: copy.appending(path: "bin/samtools"), encoding: .utf8) == "tool")
    }
}
