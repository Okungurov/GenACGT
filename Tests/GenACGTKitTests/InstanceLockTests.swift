import Testing
import Foundation
@testable import GenACGTKit

/// One copy per database (`InstanceLock`): a second taker is refused, another process's lock counts, and the lock goes
/// with whoever held it, never with a tool started meanwhile.
@Suite("One copy per database")
struct InstanceLockTests {
    private func lockFile() -> URL {
        let database = FileManager.default.temporaryDirectory.appending(path: "instancelock-\(UUID().uuidString.prefix(8)).sqlite")
        return InstanceLock.file(for: database)
    }

    @Test("A second taker is refused while the first holds it, and gets it once the first lets go")
    func secondTakerRefused() throws {
        let file = lockFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let taken = InstanceLock.acquire(file)
        guard case .held(let first) = taken else { Issue.record("not held: \(taken)"); return }
        #expect(InstanceLock.acquire(file) == .taken)
        close(first)
        guard case .held(let again) = InstanceLock.acquire(file) else { Issue.record("not held after the first let go"); return }
        close(again)
        #expect(file.lastPathComponent.hasPrefix("."))
    }

    @Test("Another process's lock counts, and goes when that process ends")
    func anotherProcess() async throws {
        let file = lockFile()
        defer { try? FileManager.default.removeItem(at: file) }
        FileManager.default.createFile(atPath: file.path, contents: nil)
        // lockf(1) holds an exclusive flock on the file while its command runs.
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
        let marker = file.path + ".holding"
        holder.arguments = ["-t", "0", file.path, "/bin/sh", "-c", "touch '\(marker)'; sleep 30"]
        try holder.run()
        // lockf holds the lock once its command runs: waited for, since under the other tests' load it can take a while.
        let start = ContinuousClock.now
        while !FileManager.default.fileExists(atPath: marker), ContinuousClock.now - start < .seconds(10) { try await Task.sleep(for: .milliseconds(50)) }
        defer { try? FileManager.default.removeItem(atPath: marker) }
        let seen = InstanceLock.acquire(file)
        if case .held(let fd) = seen { close(fd) }
        #expect(seen == .taken, "marker \(FileManager.default.fileExists(atPath: marker)), holder running \(holder.isRunning) status \(holder.isRunning ? 0 : holder.terminationStatus)")
        holder.terminate()
        holder.waitUntilExit()
        guard case .held(let fd) = InstanceLock.acquire(file) else { Issue.record("not held after the other process ended"); return }
        close(fd)
    }

    @Test("A tool started while the lock is held doesn't keep it")
    func toolsDontInheritIt() throws {
        let file = lockFile()
        defer { try? FileManager.default.removeItem(at: file) }
        guard case .held(let fd) = InstanceLock.acquire(file) else { Issue.record("not held"); return }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/bin/sleep")
        tool.arguments = ["3"]
        try tool.run()
        close(fd)
        // The tool still runs; the lock went with the descriptor that held it.
        #expect(tool.isRunning)
        guard case .held(let again) = InstanceLock.acquire(file) else { Issue.record("the tool kept the lock"); return }
        close(again)
        tool.terminate()
    }
}
