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

    /// tellmeGen's CRAM on the M5, 23 December 2026: ten and a half minutes in, 16% aligned, the first six minutes only unpacking.
    /// It had about 30 minutes left and said 1 h 12 min.
    @Test func unpackingBeforeTheFirstReadIsNoPace() {
        let estimator = ProgressEstimator(weights: [10_000, 8_000], learned: [0.2211, 0.0583])
        let e = estimator.estimate(index: 0, stepElapsed: 632, stepFraction: 0.16, completedSeconds: 0, movedAt: 360)
        #expect(e.step! > 20 * 60 && e.step! < 28 * 60)
        #expect(e.total! > 28 * 60 && e.total! < 36 * 60)
        // Not timed before: its own pace since the first read.
        let bare = ProgressEstimator(weights: [10_000, 8_000]).estimate(index: 0, stepElapsed: 632, stepFraction: 0.16, completedSeconds: 0, movedAt: 360)
        #expect(abs(bare.step! - 272 / 0.16 * 0.84) < 1)
        // The first report already stood at some progress: only what was done since counts.
        let later = ProgressEstimator(weights: [10, 10]).estimate(index: 0, stepElapsed: 160, stepFraction: 0.3, completedSeconds: 0, movedAt: 60, movedFrom: 0.1)
        #expect(abs(later.step! - 100 / 0.2 * 0.7) < 1)
    }

    @Test func aStepThatReplacedTwoIsTimedByThem() {
        let title = "Sort, mark duplicates, and write the CRAM"
        let book = ["Sort and mark duplicates": 0.0675, "Write the CRAM archive": 0.0454]
        let rate = StepSpeedBook.filled(titles: ["Align", title]) { $0.map { book[$0] } }
        #expect(rate[0] == nil)
        // 70 of its 120 weight units per GB were the sort's and the marking's, 50 the CRAM's.
        #expect(abs(rate[1]! - (0.0675 * 70 + 0.0454 * 50) / 120) < 0.000_1)
        #expect(StepSpeedBook.filled(titles: [title]) { $0.map { $0 == "Write the CRAM archive" ? 0.05 : nil } } == [nil])
        #expect(StepSpeedBook.filled(titles: [title]) { $0.map { _ in 0.02 } } == [0.02])
    }

    @Test func externalWorkIsKeptApart() {
        let plain = StepSpeedBook.key(StepSpeedBook.buildTitle("Sort and mark duplicates", source: "fastq"))
        let external = StepSpeedBook.key(StepSpeedBook.buildTitle("Sort and mark duplicates", source: "fastq", externalWork: true))
        #expect(plain != external)
        #expect(StepSpeedBook.buildTitle("Sort", source: "bam", externalWork: false) == StepSpeedBook.buildTitle("Sort", source: "bam"))
    }
}
