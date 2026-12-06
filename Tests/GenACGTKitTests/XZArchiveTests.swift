import Foundation
import Testing
@testable import GenACGTKit

@Suite struct XZArchiveTests {
    /// Packs two files with /usr/bin/tar (in one xz block, or in several with xz's threads) and unpacks them on every core.
    private func roundTrip(threads: Int?) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "xz-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        let pack = root.appending(path: "pack"), out = root.appending(path: "out")
        try fm.createDirectory(at: pack, withIntermediateDirectories: true)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        // 24 MB of bases that compress somewhat, so a threaded xz writes several blocks.
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        let bases = Array("ACGT".utf8)
        let big = Data((0..<(24 << 20)).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return bases[Int(state >> 62)]
        })
        let small = Data("index\n".utf8)
        try big.write(to: pack.appending(path: "index.mbw"))
        try small.write(to: pack.appending(path: "index.l2b"))
        let archive = root.appending(path: "index.tar.xz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-cJf", archive.path] + (threads.map { ["--options", "xz:threads=\($0)"] } ?? []) + ["-C", pack.path, "index.mbw", "index.l2b"]
        try tar.run()
        tar.waitUntilExit()
        #expect(tar.terminationStatus == 0)
        #expect(XZArchive.isXZ(archive))
        #expect(!XZArchive.isXZ(pack.appending(path: "index.l2b")))

        try XZArchive.extract(archive, into: out)
        #expect(try Data(contentsOf: out.appending(path: "index.mbw")) == big)
        #expect(try Data(contentsOf: out.appending(path: "index.l2b")) == small)

        // One member only, as a genome's archive is read.
        let one = root.appending(path: "one")
        try fm.createDirectory(at: one, withIntermediateDirectories: true)
        try XZArchive.extract(archive, into: one, members: ["index.l2b"])
        #expect(try Data(contentsOf: one.appending(path: "index.l2b")) == small)
        #expect(!fm.fileExists(atPath: one.appending(path: "index.mbw").path))
    }

    @Test func unpacksOneBlock() throws { try roundTrip(threads: nil) }
    @Test func unpacksManyBlocks() throws { try roundTrip(threads: 4) }

    @Test func macOSHasTheThreadedDecoder() { #expect(XZArchive.decodesOnEveryCore) }

    /// XZ_BENCH=<a .tar.xz>: unpacks it into the system's temporary folder and prints the time (not run otherwise).
    @Test func bench() throws {
        guard let path = ProcessInfo.processInfo.environment["XZ_BENCH"] else { return }
        let out = FileManager.default.temporaryDirectory.appending(path: "xz-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let clock = ContinuousClock()
        let took = try clock.measure { try XZArchive.extract(URL(fileURLWithPath: path), into: out) }
        let files = try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
        print("XZ_BENCH \(took) \(files.map { "\($0) \(InputScanner.size(out.appending(path: $0)))" })")
    }

    @Test func aCutArchiveFails() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "xz-cut-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = root.appending(path: "a.txt")
        try Data((0..<200_000).map { UInt8($0 % 251) }).write(to: file)
        let archive = root.appending(path: "a.tar.xz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-cJf", archive.path, "-C", root.path, "a.txt"]
        try tar.run()
        tar.waitUntilExit()
        let whole = try Data(contentsOf: archive)
        try whole.prefix(whole.count / 2).write(to: archive)
        let out = root.appending(path: "out")
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try XZArchive.extract(archive, into: out) }
    }
}
