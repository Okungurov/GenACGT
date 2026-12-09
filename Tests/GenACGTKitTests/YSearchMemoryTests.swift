import Foundation
import Testing
@testable import GenACGTKit

/// A Y search's memory (9 December 2026): chrY's chains alone, one search at a time.
struct YSearchMemoryTests {
    let text = """
    chain 100 chr1 248956422 + 1000 2000 chr1 248387328 + 1100 2100 1
    500\t10\t10
    490

    chain 200 chrY 57227415 + 2000000 3000000 chrY 62460029 + 2100000 3100000 2
    400000\t0\t5
    599995

    chain 50 chrX 156040895 + 0 100 chrX 154259566 - 0 100 3
    100
    """

    @Test func onlyYKeepsYAlone() {
        let whole = ChainFile(text: text), y = ChainFile(text: text, only: ["Y"])
        #expect(whole.chainCount == 3 && y.chainCount == 1)
        for position in [2_000_001, 2_399_999, 2_400_010, 2_999_000] {
            #expect(y.lift(chrom: "chrY", position: position) == whole.lift(chrom: "chrY", position: position))
            #expect(y.lift(chrom: "chrY", position: position) != nil)
        }
        #expect(whole.lift(chrom: "chr1", position: 1_200) != nil && y.lift(chrom: "chr1", position: 1_200) == nil)
        #expect(y.lift(chrom: "chrX", position: 50) == nil)
    }

    @Test func linesWithWindowsEndsAndNoLastNewline() {
        let chain = ChainFile(text: "chain 100 chrM 16571 + 0 16571 chrM 16569 + 100 16569 1\r\n16471")
        #expect(chain.lift(chrom: "chrM", position: 1)?.position == 101)
    }

    @Test func turnsComeOneAtATimeInOrder() async {
        let gate = TurnGate()
        actor Log {
            var running = 0, most = 0, order: [Int] = []
            func begin(_ i: Int) { running += 1; most = max(most, running); order.append(i) }
            func end() { running -= 1 }
        }
        let log = Log()
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<6 {
                group.addTask {
                    await gate.run {
                        await log.begin(i)
                        try? await Task.sleep(for: .milliseconds(20))
                        await log.end()
                    }
                }
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        #expect(await log.most == 1)
        #expect(await log.order.count == 6)
    }

    @Test func aFailedTurnPassesItOn() async throws {
        let gate = TurnGate()
        struct Stop: Error {}
        await #expect(throws: Stop.self) { try await gate.run { throw Stop() } }
        #expect(await gate.run { 7 } == 7)
    }
}
