import Foundation
import Testing
@testable import GenACGTKit

@Suite("Other apps' memory before a build")
struct MemoryAdviceTests {
    let gb: Int64 = 1_000_000_000

    @Test("A 16 GB Mac with Safari and Claude open is told, the biggest first, with the measured slowdown")
    func smallMacIsTold() throws {
        let text = try #require(MemoryAdvice.advice(memory: 16 << 30, others: [
            AppMemory(name: "Claude", bytes: 2 * gb), AppMemory(name: "Safari", bytes: 4 * gb), AppMemory(name: "Notes", bytes: 100_000_000),
        ]))
        #expect(text.contains("Safari"))
        #expect(text.range(of: "Safari")!.lowerBound < text.range(of: "Claude")!.lowerBound)
        #expect(!text.contains("Notes"))
        #expect(text.contains("60% longer"))
    }

    @Test("Little held, or a Mac with 32 GB or more, says nothing")
    func nothingToSay() {
        #expect(MemoryAdvice.advice(memory: 16 << 30, others: [AppMemory(name: "Safari", bytes: gb)]) == nil)
        #expect(MemoryAdvice.advice(memory: 48 << 30, others: [AppMemory(name: "Safari", bytes: 8 * gb)]) == nil)
        // 24 GB has room for the build beside 2.8 GB of other apps (the M5 Pro's Terminal, Safari, Finder, Telegram), not beside 12.
        #expect(MemoryAdvice.advice(memory: 24 << 30, others: [AppMemory(name: "Safari", bytes: 2_800_000_000)]) == nil)
        #expect(MemoryAdvice.advice(memory: 24 << 30, others: [AppMemory(name: "Safari", bytes: 12 * gb)]) != nil)
    }
}
