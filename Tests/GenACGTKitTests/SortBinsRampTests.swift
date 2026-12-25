import Foundation
import os
import Testing
@testable import GenACGTKit

/// How many bins sort side by side (24 December 2026): all the memory holds, from the first second; what a sort just started has
/// yet to take counts as taken, so they do not all start on the same free memory (the jump of 17-18 December).
@Suite struct SortLevelTests {
    static let gb: UInt64 = 1 << 30
    /// What a Mac says in the middle of a build: little not in use, the kernel's own level high (it counts what macOS could compress).
    func free(_ gigabytes: Double, level: Int = 1) -> MemorySnapshot {
        MemorySnapshot(physical: 24 * Self.gb, used: 24 * Self.gb - UInt64(gigabytes * Double(Self.gb)), systemPressureLevel: level, freePercent: 80)
    }

    @Test func allStartAtOnceWhenTheMemoryHoldsThem() {
        let level = SortBins.SortLevel()
        for running in 0..<9 {
            #expect(level.allow(planned: 9, ages: Array(repeating: 0, count: running), perSort: 2 * Self.gb, memory: free(20.5)) == 9)
        }
    }

    @Test func whatTheYoungHaveYetToTakeCounts() {
        let level = SortBins.SortLevel(settle: 5)
        func allow(_ ages: [TimeInterval], _ gigabytes: Double) -> Int { level.allow(planned: 9, ages: ages, perSort: 2 * Self.gb, memory: free(gigabytes)) }
        #expect(allow([], 10.5) == 4)                       // 2 GB kept, four of 2 GB
        #expect(allow([0, 0, 0, 0], 10.5) == 4)             // the same instant: their memory still looks free
        #expect(allow([2.5, 2.5, 2.5, 2.5], 7.5) == 4)      // half taken, half promised
        #expect(allow([5, 5, 5, 5], 6.5) == 6)              // each took 1 GB, not 2: two more fit
    }

    @Test func aFinishedOneIsReplacedAtOnce() {
        let level = SortBins.SortLevel(settle: 5)
        #expect(level.allow(planned: 9, ages: [], perSort: Self.gb, memory: free(12)) == 9)
        // Eight young ones promised 8 GB of the 6 free; the ninth's memory came free with its end.
        #expect(level.allow(planned: 9, ages: Array(repeating: 0, count: 8), perSort: Self.gb, memory: free(6)) == 9)
    }

    @Test func lessMemoryLowersAtOnceAndOneAlwaysRuns() {
        let level = SortBins.SortLevel(settle: 5)
        #expect(level.allow(planned: 4, ages: [], perSort: Self.gb, memory: free(12)) == 4)
        #expect(level.allow(planned: 4, ages: [9, 9], perSort: Self.gb, memory: free(1)) == 2)            // memory got short: down at once
        #expect(level.allow(planned: 4, ages: [9, 9], perSort: Self.gb, memory: free(1, level: 4)) == 1)   // critical: one runs
        #expect(level.allow(planned: 4, ages: [9], perSort: Self.gb, memory: free(3.5)) == 2)              // and up again as it comes free
    }
}

/// `room` is asked again while chains wait, not only when one ends.
@Suite struct RoomClockTests {
    private func ended(_ seconds: [String], parallel: Int, room: @escaping @Sendable ([Int: Date]) -> Int) async throws -> [Int] {
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-room-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let chains = seconds.map { CommandChain([ToolCommand(URL(fileURLWithPath: "/bin/sleep"), [$0])]) }
        let order = OSAllocatedUnfairLock(initialState: [Int]())
        let plan = PipelinePlan(kind: .prepare, title: "room", steps: [
            PipelineStep("room", .task { context in
                try await context.runByRoom(chains, parallel: parallel, room: room, onPieces: { pieces in
                    order.withLock { list in list += pieces.done.subtracting(list).sorted() }
                })
            }, weight: 1),
        ], outputs: [], environment: [:], workingDirectory: folder, logURL: folder.appending(path: "log.txt"))
        #expect(await PipelineRunner(plan: plan).run() == .succeeded)
        return order.withLock { $0 }
    }

    @Test func roomThatComesLaterIsTakenBeforeTheFirstPieceEnds() async throws {
        let start = Date.now
        let order = try await ended(["12", "0.1", "0.1", "0.1"], parallel: 4) { _ in Date.now.timeIntervalSince(start) < 0.5 ? 1 : 4 }
        #expect(order.count == 4 && order.last == 0, "asked only when a piece ends, the first, longest one ran alone")
    }

    @Test func itSaysWhichPiecesRunAndSinceWhen() async throws {
        let seen = OSAllocatedUnfairLock(initialState: [[Int]]())
        _ = try await ended(["0.1", "0.1", "0.1"], parallel: 1) { running in
            seen.withLock { $0.append(running.keys.sorted()) }
            return running.values.allSatisfy { $0 <= .now } ? 1 : 0
        }
        #expect(seen.withLock { $0 }.allSatisfy { $0.count <= 1 })
        #expect(seen.withLock { $0 }.first == [])
    }
}
