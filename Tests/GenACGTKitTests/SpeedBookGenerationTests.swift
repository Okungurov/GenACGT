import Foundation
import Testing
@testable import GenACGTKit

/// 19 December 2026: November's C-tools builds (0.6-0.8 min/Gbp) and a samtools-rs build (0.26) in one book made a 40 min
/// build say 73 at its start. Runs of the generation asked for go first; a book with none of it is used whole, as before.
@Suite("Speed book generations")
struct SpeedBookGenerationTests {
    let m5 = HardwareProfile(chip: "Apple M5 Pro", model: "Mac", totalCores: 18, performanceCores: 12, efficiencyCores: 6,
                             physicalMemory: 24 << 30)

    func run(minutes: Double, generation: String?, days: Double = 1) -> SpeedRun {
        var facts = SpeedRun.Facts(builtOn: "GRCh38")
        facts.generation = generation
        return SpeedRun(chip: "Apple M5 Pro", totalCores: 18, memoryGB: 24, engine: .minibwa, target: "GRCh37", source: "fastq",
                        threads: 18, gigabases: 154, seconds: minutes * 60, date: .now - days * 86_400, steps: nil, facts: facts)
    }

    @Test func runsOfTheSameGenerationDecide() {
        let book = [run(minutes: 130, generation: "minibwa+samtools+sort", days: 30), run(minutes: 110, generation: "minibwa+samtools+sort", days: 28),
                    run(minutes: 40, generation: "minibwa-rs+samtools-rs+bins")]
        let estimate = SpeedBook.estimate(gigabases: 154, engine: .minibwa, target: "GRCh37", source: "fastq", threads: 18,
                                          profile: m5, local: book, bundled: [], generation: "minibwa-rs+samtools-rs+bins")
        #expect(abs(estimate.seconds / 60 - 40) < 1, "\(estimate.seconds / 60) min")
        if case .thisMac(let runs) = estimate.basis { #expect(runs == 1) } else { Issue.record("basis \(estimate.basis)") }
    }

    @Test func aBookWithoutTheGenerationIsUsedWhole() {
        let book = [run(minutes: 120, generation: nil), run(minutes: 60, generation: "minibwa+samtools+bins")]
        let all = SpeedBook.estimate(gigabases: 154, engine: .minibwa, target: "GRCh37", source: "fastq", threads: 18,
                                     profile: m5, local: book, bundled: [])
        let other = SpeedBook.estimate(gigabases: 154, engine: .minibwa, target: "GRCh37", source: "fastq", threads: 18,
                                       profile: m5, local: book, bundled: [], generation: "minibwa-rs+samtools-rs+bins")
        #expect(abs(all.seconds - other.seconds) < 1)
    }

    /// The first build after an update: this Mac's older builds do not tell it when the app ships builds of the new tools.
    @Test func afterAnUpdateTheShippedBuildsTellTheTime() {
        let today = "minibwa-rs+samtools-rs+bins"
        let own = [run(minutes: 94, generation: "minibwa+samtools+bins", days: 5)]
        let shipped = [run(minutes: 90, generation: nil, days: 30), run(minutes: 31, generation: today)]
        func estimate(_ target: String, _ asked: String) -> SpeedBook.Estimate {
            SpeedBook.estimate(gigabases: 154, engine: .minibwa, target: target, source: "fastq", threads: 18, profile: m5,
                               local: own, bundled: shipped, generation: asked)
        }
        #expect(abs(estimate("GRCh37", today).seconds / 60 - 31) < 1)
        // T2T was not timed with these tools: carried from GRCh38's time with them, a tenth more.
        #expect(abs(estimate("T2T", today).seconds / 60 - 34) < 2, "\(estimate("T2T", today).seconds / 60) min")
        // The tools of the older build asked for: that build tells.
        #expect(abs(estimate("GRCh37", "minibwa+samtools+bins").seconds / 60 - 94) < 1)
    }

    @Test func theGenerationNamesTheTools() {
        let tools = ToolSet(samtools: URL(fileURLWithPath: "/s"), bcftools: URL(fileURLWithPath: "/b"), mem4: URL(fileURLWithPath: "/w"),
                            environment: [:])
        #expect(SpeedBook.generation(tools: tools) == "minibwa+samtools+sort")
    }
}
