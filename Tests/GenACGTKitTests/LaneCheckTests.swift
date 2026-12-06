import Foundation
import Testing
@testable import GenACGTKit

@Suite struct LaneCheckTests {
    let a1 = URL(fileURLWithPath: "/k/a_1.fq.gz"), a2 = URL(fileURLWithPath: "/k/a_2.fq.gz"), b1 = URL(fileURLWithPath: "/k/b_1.fq.gz")

    @Test func allSumsMatchingIsGood() {
        let s = LaneCheck.evaluate(pairs: [[a1, a2]], labSum: { _ in String(repeating: "A", count: 32) }, actual: { _ in String(repeating: "a", count: 32) })
        #expect(s.verdict == .good && s.verified == 2 && s.text.contains("all 2 files match"))
    }
    @Test func aDifferingFileIsPoorAndNamed() {
        let s = LaneCheck.evaluate(pairs: [[a1, a2]], labSum: { _ in "aa" }, actual: { $0 == a1 ? "bb" : "aa" })
        #expect(s.verdict == .poor && s.differing.count == 1 && s.text.contains("1 of 2 files differ"))
    }
    @Test func aLaneWithOneMateIsPoor() {
        let s = LaneCheck.evaluate(pairs: [[a1, a2], [b1]], labSum: { _ in nil }, actual: { _ in nil })
        #expect(s.verdict == .poor && s.singleMates == ["b_1.fq.gz"])
    }
    @Test func unreadSumsArePendingAndNoSumsAreUnknown() {
        #expect(LaneCheck.evaluate(pairs: [[a1, a2]], labSum: { _ in "aa" }, actual: { _ in nil }).verdict == .pending)
        #expect(LaneCheck.evaluate(pairs: [[a1, a2]], labSum: { _ in nil }, actual: { _ in nil }).verdict == .unknown)
    }
}
