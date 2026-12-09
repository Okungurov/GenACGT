import Foundation

/// Work that takes turns: one at a time, the others waiting in the order they came. For work that holds much memory
/// while it waits on a tool (9 December 2026: a Y search holds YFull's tree and markers, about 120 MB, while samtools
/// reads chrY; six kits opened one after another ran six at once, and GenACGT reached 552 MB during a build).
public actor TurnGate {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init() {}

    /// Runs `work` once no other work of this gate runs.
    public func run<T: Sendable>(_ work: @Sendable () async throws -> T) async rethrows -> T {
        if busy {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            busy = true
        }
        defer { next() }
        return try await work()
    }

    /// The turn passes to the first waiting, or the gate is free.
    private func next() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}
