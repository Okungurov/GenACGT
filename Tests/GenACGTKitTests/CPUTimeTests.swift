import Foundation
import Testing
@testable import GenACGTKit

@Suite("The processor time of a run's tools")
struct CPUTimeTests {
    @Test("A run's time is the difference of two readings, never negative")
    func differenceOfReadings() {
        let start = CPUTime(user: 10, system: 2)
        let end = CPUTime(user: 3610, system: 602)
        #expect(end.since(start) == CPUTime(user: 3600, system: 600))
        #expect(start.since(end) == CPUTime(user: 0, system: 0))
    }

    @Test("The app's children have used some time by now, never less than before")
    func readingsGrow() {
        let before = CPUTime.children()
        let spawn = Process()
        spawn.executableURL = URL(fileURLWithPath: "/bin/sh")
        spawn.arguments = ["-c", "i=0; while [ $i -lt 20000 ]; do i=$((i+1)); done"]
        try? spawn.run()
        spawn.waitUntilExit()
        let after = CPUTime.children()
        #expect(after.user >= before.user)
        #expect(after.system >= before.system)
        #expect(after.since(before).user > 0 || after.since(before).system > 0)
    }

    @Test("The log line names user time, system time, and the system share")
    func logLine() {
        let line = CPUTime(user: 3720, system: 900).logLine
        #expect(line.hasPrefix("# CPU of the run's tools:"))
        #expect(line.contains("user"))
        #expect(line.contains("system"))
        #expect(line.contains("(system 19% of the processor time)"))
    }
}
