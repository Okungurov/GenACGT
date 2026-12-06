import Foundation
import Testing
@testable import GenACGTKit

@Suite("Tools an earlier GenACGT left running")
struct OrphanToolsTests {
    @Test("A process's program and parent are read")
    func readsItself() {
        #expect(OrphanTools.path(of: getpid()) != nil)
        #expect(OrphanTools.parent(of: getpid()) == getppid())
    }

    @Test("No program asked for: nothing found")
    func nothingAsked() {
        #expect(OrphanTools.find(programs: []).isEmpty)
    }

    /// A tool whose parent is alive (this test, as a running GenACGT is to its tools) is never taken for an orphan.
    @Test("A tool with its parent alive is left alone")
    func childOfALiveParent() throws {
        let sleep = Process()
        sleep.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleep.arguments = ["30"]
        try sleep.run()
        defer { sleep.terminate(); sleep.waitUntilExit() }
        #expect(OrphanTools.parent(of: sleep.processIdentifier) == getpid())
        let found = OrphanTools.find(programs: [URL(fileURLWithPath: "/bin/sleep")])
        #expect(!found.contains { $0.pid == sleep.processIdentifier })
    }
}
