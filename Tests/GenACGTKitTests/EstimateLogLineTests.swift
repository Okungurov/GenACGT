import Foundation
import Testing
@testable import GenACGTKit

struct EstimateLogLineTests {
    @Test func saysShownRawStepAndDetail() {
        let line = EstimateLogLine.line(at: Date(timeIntervalSince1970: 0), fraction: 0.68, shown: 12_900, raw: 11_760, stepLeft: 11_400,
                                        stepIndex: 3, stepCount: 6, stepElapsed: 240, stepFraction: 0.035,
                                        detail: "sorting: 22.7 GB of 234 GB read")
        #expect(line.hasPrefix("# "))
        #expect(line.contains("68%"))
        #expect(line.contains("step 4/6"))
        #expect(line.contains("4% of it"))
        #expect(line.contains("sorting: 22.7 GB of 234 GB read"))
        #expect(line.contains("estimate "))
    }

    @Test func unknownTimesSaySo() {
        let line = EstimateLogLine.line(at: .now, fraction: 0.1, shown: nil, raw: nil, stepLeft: nil,
                                        stepIndex: 0, stepCount: 2, stepElapsed: 31, stepFraction: nil, detail: nil)
        #expect(line.contains("unknown left"))
        #expect(!line.contains("of it"))
    }
}

struct StepStartTrustTests {
    /// The sort of 11 December 2026: its measure said about 23 minutes, its first 3.5% after 4 minutes said 1 h 50 min.
    @Test func earlyStepLeansOnItsMeasure() {
        let estimator = ProgressEstimator(weights: [27_000, 12_850], learned: [0.13, 0.11])
        let early = estimator.estimate(index: 1, stepElapsed: 240, stepFraction: 0.035, completedSeconds: 3_636)
        let pace = 240 / 0.035 - 240
        #expect(early.step! < pace / 2)
        #expect(early.step! > 0.11 * 12_850 - 240)
        // A third of the way through, its own pace alone.
        let later = estimator.estimate(index: 1, stepElapsed: 1_800, stepFraction: 0.4, completedSeconds: 3_636)
        #expect(abs(later.step! - (1_800 / 0.4 - 1_800)) < 1)
    }

    @Test func noMeasureKeepsOwnPace() {
        let estimator = ProgressEstimator(weights: [10, 10])
        let e = estimator.estimate(index: 1, stepElapsed: 100, stepFraction: 0.05, completedSeconds: 50)
        #expect(abs(e.step! - 1_900) < 1)
    }

    @Test func externalWorkIsKeptApart() {
        let plain = StepSpeedBook.key(StepSpeedBook.buildTitle("Sort and mark duplicates", source: "fastq"))
        let external = StepSpeedBook.key(StepSpeedBook.buildTitle("Sort and mark duplicates", source: "fastq", externalWork: true))
        #expect(plain != external)
        #expect(StepSpeedBook.buildTitle("Sort", source: "bam", externalWork: false) == StepSpeedBook.buildTitle("Sort", source: "bam"))
    }
}
