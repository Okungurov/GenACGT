import Foundation
import Testing
@testable import GenACGTKit

@Suite("A build's step speeds are kept by the kind of its source")
struct StepSpeedSourceTests {
    @Test("A step timed from a CRAM never times the same step from a BAM")
    func bySource() {
        let title = "Align part 2 of 6 of the unpacked reads with minibwa, sorting part 1 beside it"
        let bam = StepSpeedBook.key(StepSpeedBook.buildTitle(title, source: "bam"))
        let cram = StepSpeedBook.key(StepSpeedBook.buildTitle(title, source: "cram"))
        #expect(bam != cram && bam.hasSuffix("· from bam") && cram.hasSuffix("· from cram"))
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let entries = [StepSpeedBook.Entry(title: cram, chip: "Apple M5 Pro", rate: 7.65, date: date, cores: 18, mode: "standard"),
                       StepSpeedBook.Entry(title: StepSpeedBook.key(title), chip: "Apple M5 Pro", rate: 3.35, date: date, cores: 18, mode: "standard")]
        #expect(StepSpeedBook.learned(titles: [StepSpeedBook.buildTitle(title, source: "bam")], chip: "Apple M5 Pro", entries: entries) == [nil])
        #expect(StepSpeedBook.learned(titles: [StepSpeedBook.buildTitle(title, source: "cram")], chip: "Apple M5 Pro", entries: entries) == [7.65])
    }
}
