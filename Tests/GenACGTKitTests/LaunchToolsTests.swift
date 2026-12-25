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

    /// samtools-rs' samtools: one file, which runs from anywhere.
    static let tool = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "BundledResources/samtools-rs/bin/samtools")

    /// A crash leaves the tools going with launchd as their parent (23 December 2026: eight samtools of a killed build stayed).
    @Test("What an ended launch left running is stopped before its copy goes; a running launch's is not",
          .enabled(if: FileManager.default.isExecutableFile(atPath: Self.tool.path)))
    func leftoversAreStopped() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appending(path: "launchtools-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: base) }
        let bundled = base.appending(path: "App/BundledResources", directoryHint: .isDirectory)
        try fm.createDirectory(at: bundled, withIntermediateDirectories: true)
        let caches = base.appending(path: "Caches", directoryHint: .isDirectory)
        /// samtools of that launch's copy waiting for a pipe nobody opens, its parent gone.
        func leaveRunning(_ launch: String) throws -> pid_t {
            let bin = caches.appending(path: launch, directoryHint: .isDirectory)
            try fm.createDirectory(at: bin, withIntermediateDirectories: true)
            let copy = bin.appending(path: "samtools"), pipe = bin.appending(path: "reads.fifo")
            try fm.copyItem(at: Self.tool, to: copy)
            #expect(mkfifo(pipe.path, 0o600) == 0)
            let shell = Process(), out = Pipe()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            shell.arguments = ["-c", "\"$0\" view \"$1\" >/dev/null 2>&1 & echo $!", copy.path, pipe.path]
            shell.standardOutput = out
            try shell.run()
            shell.waitUntilExit()
            return try #require(pid_t(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        let ended = try leaveRunning("launch-11"), running = try leaveRunning("launch-12")
        defer { kill(ended, SIGKILL); kill(running, SIGKILL) }
        #expect(OrphanTools.path(of: ended) != nil && OrphanTools.parent(of: ended) == 1)
        var told: [OrphanTools.Found] = []
        _ = try #require(LaunchTools.snapshot(of: bundled, into: caches, pid: 10, isRunning: { $0 == 12 }, leftovers: { told += $0 }))
        #expect(told.map(\.pid) == [ended])
        #expect(OrphanTools.parent(of: ended) == nil)
        #expect(OrphanTools.parent(of: running) == 1)
    }
}
