import Foundation
import Testing
@testable import GenACGTKit

@Suite("Speed book: steps run once per reference")
struct SpeedBookOnceStepTests {
    /// An M1's first build held minibwa's index (41 min): its next build was told 3 h 6 min for 1 h 52 min.
    @Test func anIndexBuiltInARunIsNoPartOfItsTime() throws {
        let steps = [SpeedRun.StepTime(title: "Build the minibwa index (about 40 minutes)", weight: 2282, seconds: 2484),
                     SpeedRun.StepTime(title: "Align X with minibwa (lane 1 of 1)", weight: 14787, seconds: 7834),
                     SpeedRun.StepTime(title: "Sort and mark duplicates", weight: 900, seconds: 760)]
        let run = SpeedRun(chip: "Apple M1 Pro", totalCores: 10, memoryGB: 16, engine: .minibwa, target: "GRCh37", source: "fastq",
                           threads: 10, gigabases: 104, seconds: 11078, steps: steps)
        #expect(run.withoutOnceSteps.seconds == 11078 - 2484)
        #expect(run.withoutOnceSteps.steps?.count == 2)
        // Kept as it was in an older book, read without the index.
        let url = FileManager.default.temporaryDirectory.appending(path: "speedbook-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try SpeedBook.write([run], to: url)
        let back = SpeedBook.read(url)
        #expect(back.count == 1 && abs(back[0].seconds - 8594) < 0.5)
        #expect(SpeedBook.isOnceStep("Index the reference (samtools faidx)") && !SpeedBook.isOnceStep("Sort and mark duplicates"))
    }
}
