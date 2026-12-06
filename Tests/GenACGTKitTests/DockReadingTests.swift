import Foundation
import Testing
@testable import GenACGTKit

@Suite struct DockReadingTests {
    /// The flow's workings, on a strand with no gaps: A C G T, then the same twelve bases over and over.
    private let strand: [Int?] = [0, 1, 2, 3] + Array(repeating: [2, 0, 3, 1, 0, 1, 0, 2, 2, 3, 3, 0], count: 10).flatMap { $0 }
    private var underWay: TimeInterval { DockReading.settle + 2 }
    /// The window the strand flows through, four of the icon's rows tall.
    private let window = DockReading.Geometry.window.bottom - DockReading.Geometry.window.top

    @Test func theReadsAreShortPiecesFromAllOverTheSequenceOffBothStrands() {
        let sequence = "GATCN acag" + String(repeating: "GATTACACCGGTTAAC", count: 40)
        let reads = DockReading.reads(sequence, count: 60)
        // The first: the icon's A C G T and the sequence's first 8 bases (an N is no base), then an empty row.
        #expect(Array(reads.prefix(13)) == [0, 1, 2, 3, 2, 0, 3, 1, 0, 1, 0, 2, nil])
        let bases = String(sequence.uppercased().filter { "ACGT".contains($0) })
        let pieces = reads.dropFirst(13).split(separator: nil, omittingEmptySubsequences: false).dropLast()
        #expect(pieces.count == 59)
        var other = 0
        for piece in pieces {
            // One empty row between reads (no empty piece), each 10 to 15 bases, off one strand or the other.
            #expect(DockReading.readLengths.contains(piece.count))
            let text = String(piece.map { DockReading.letters[$0!] })
            let reverse = String(piece.reversed().map { DockReading.letters[DockReading.partner($0!)] })
            #expect(bases.contains(text) || bases.contains(reverse))
            if !bases.contains(text) { other += 1 }
        }
        #expect(other > 10 && other < 50)
        #expect(DockReading.reads(sequence) == DockReading.reads(sequence))
        #expect(DockReading.reads("NNNN").count > 100)
        #expect(DockReading.partner(0) == 3 && DockReading.partner(1) == 2)
    }

    @Test func theEmptyRowBetweenReadsHasNoRung() {
        let gapless = DockReading.frame(at: underWay, strand: strand)
        let gappy = DockReading.frame(at: underWay, strand: [0, 1, 2, 3, nil])
        #expect(gappy.rungs.count == gapless.rungs.count - 1)
    }

    @Test func theReadingStartsFromTheIconAsItIs() {
        #expect(DockReading.frame(at: 0, strand: strand).isPlain)
        #expect(!DockReading.frame(at: 0, strand: strand).flows)
        #expect(DockReading.still(fraction: nil).isPlain)
        // A moment on, the ladder already begins to move.
        #expect(DockReading.frame(at: 0.1, strand: strand).flows)
    }

    @Test func theFlowsPaceFollowsTheLoadWithinReadableBounds() {
        #expect(abs(DockReading.tempo(cpuLoad: 0) * DockReading.basesPerSecond - 1) < 1e-9)
        #expect(abs(DockReading.tempo(cpuLoad: 1) * DockReading.basesPerSecond - 8) < 1e-9)
        #expect(DockReading.tempo(cpuLoad: 2) == DockReading.tempo(cpuLoad: 1) && DockReading.tempo(cpuLoad: -1) == DockReading.tempo(cpuLoad: 0))
        #expect(DockReading.tempo(cpuLoad: 0.3) < DockReading.tempo(cpuLoad: 0.7))
    }

    @Test func theIconComesAliveSmoothly() {
        // The first frame barely moves; the speed rises to full with no jump where the settle ends.
        let first = DockReading.flowed(at: 1 / DockReading.framesPerSecond)
        #expect(first > 0 && first < 0.001)
        let dt = 0.0001, end = DockReading.settle
        let before = (DockReading.flowed(at: end) - DockReading.flowed(at: end - dt)) / dt
        let after = (DockReading.flowed(at: end + dt) - DockReading.flowed(at: end)) / dt
        #expect(abs(before - DockReading.basesPerSecond) < 0.01 && abs(after - DockReading.basesPerSecond) < 0.01)
    }

    @Test func theIconComesToRestOnItself() {
        for stop in [1.0, 3.0, 3.2, 10.0] {
            let landing = DockReading.Landing(stoppingAt: stop)
            // The icon's A is two rows below the window when the work ends: it comes in at the bottom as the last bases do.
            #expect(Double(landing.rest) - landing.from >= 6 && Double(landing.rest) - landing.from < 7)
            // About four seconds once under way, never so short it lurches.
            #expect(landing.duration > 3)
            // No jolt as it begins to slow: it goes on at the speed it had.
            let dt = 0.0001
            let was = (DockReading.flowed(at: stop) - DockReading.flowed(at: stop - dt)) / dt
            let goes = (landing.progress(at: stop + dt).flowed - landing.from) / dt
            #expect(abs(was - goes) < 0.01)
            // It never moves back, and stands where the icon's A C G T fill the four rows.
            var last = landing.from
            for step in 1...50 {
                let flowed = landing.progress(at: stop + landing.duration * Double(step) / 50).flowed
                #expect(flowed >= last)
                last = flowed
            }
            #expect(abs(last - Double(landing.rest)) < 1e-9)
            // A moment before it stands: A C G T in their rows, paired, their light gone.
            let almost = DockReading.frame(at: landing.ends - 0.02, strand: strand, landing: landing)
            let shown = almost.rungs.filter { $0.opacity > 0.5 }
            #expect(shown.map(\.base) == [0, 1, 2, 3])
            #expect(zip(shown.map(\.y), DockReading.Geometry.rows).allSatisfy { abs($0 - $1) < 1 })
            #expect(shown.allSatisfy { $0.paired > 0.99 && $0.glow < 0.01 })
            // At rest it is the icon as it is, and stays so.
            #expect(DockReading.frame(at: landing.ends, strand: strand, landing: landing).isPlain)
            #expect(DockReading.frame(at: landing.ends + 60, strand: strand, landing: landing).isPlain)
            // Before the stop the landing changes nothing.
            #expect(DockReading.frame(at: stop - 0.1, strand: strand, landing: landing) == DockReading.frame(at: stop - 0.1, strand: strand))
        }
    }

    @Test func aShimmerCrossesEachPairOnceAsItIsRead() {
        let frame = DockReading.frame(at: underWay, strand: strand)
        let readY = DockReading.Geometry.window.bottom - 0.85 * window / 4
        for rung in frame.rungs {
            // Rows above the read line it has risen: the shimmer runs over it from its partner's arrival for 1.8 rows.
            let risen = (readY - rung.y) / (window / 4)
            if risen > -0.1 && risen < 1.6 { #expect(rung.shine == 1 && rung.sweep > 0 && rung.sweep < 1) }
            if risen < -0.2 || risen > 1.7 { #expect(rung.shine == 0) }
        }
        // It runs left to right as the pair rises.
        let lit = frame.rungs.filter { $0.shine > 0 }.sorted { $0.y > $1.y }
        #expect(!lit.isEmpty && zip(lit, lit.dropFirst()).allSatisfy { $0.sweep < $1.sweep })
        // The icon as it is has none.
        #expect(DockReading.frame(at: 0, strand: strand).rungs.allSatisfy { $0.shine == 0 })
    }

    @Test func theKitsReadsGoInBelowTheWindowFirstBasesFirst() {
        // Each read's first 10 to 15 bases, as sequenced first, after an empty row.
        let reads = (0..<6).map { i in Array(repeating: i % 4, count: 150) }
        let tape = DockReading.tape(reads)
        let pieces = tape.split(separator: nil, omittingEmptySubsequences: false).dropFirst()
        #expect(tape.first == .some(nil) && pieces.count == 6)
        #expect(pieces.allSatisfy { DockReading.readLengths.contains($0.count) })
        // Written from `unseen` on, nothing in the picture changes; and the icon's own four start it whatever the strand holds.
        var changed = strand
        let elapsed = underWay
        let from = DockReading.unseen(at: elapsed)
        for k in from..<(from + 40) { changed[k % changed.count] = 3 - (changed[k % changed.count] ?? 0) }
        #expect(DockReading.frame(at: elapsed, strand: changed) == DockReading.frame(at: elapsed, strand: strand))
        var scrambled = strand
        for k in 0..<4 { scrambled[k] = 3 }
        #expect(DockReading.frame(at: 0, strand: scrambled).isPlain)
    }

    @Test func theLadderFlowsEvenlyAtTheIconsOwnSize() {
        let frame = DockReading.frame(at: underWay, strand: strand)
        // The icon's four rows in the window, each the next base, a quarter of the window apart: no narrowing.
        let ys = frame.rungs.map(\.y)
        #expect(zip(ys, ys.dropFirst()).allSatisfy { abs($1 - $0 - window / 4) < 0.001 })
        #expect(frame.rungs.count >= 4 && frame.rungs.count <= 5)
        // A base's time later every rung stands where the one below it stood, the strand one base on.
        let next = DockReading.frame(at: underWay + 1 / DockReading.basesPerSecond, strand: strand)
        #expect(zip(next.rungs.map(\.y), ys).allSatisfy { abs($0 - $1) < 0.001 })
        #expect(Array(next.rungs.map(\.base).dropLast()) == Array(frame.rungs.map(\.base).dropFirst()))
        // From frame to frame it moves a little, never jumps.
        let step = window / 4 * DockReading.basesPerSecond / DockReading.framesPerSecond
        let later = DockReading.frame(at: underWay + 1 / DockReading.framesPerSecond, strand: strand)
        #expect(abs((frame.rungs.first!.y - later.rungs.first!.y) - step) < 0.001 || later.rungs.first!.y > frame.rungs.first!.y)
    }

    @Test func aBaseIsPairedAsItCrossesTheReadLineAndItsDyeDiesAwayAsItRises() {
        let frame = DockReading.frame(at: underWay, strand: strand)
        let bottom = frame.rungs.max { $0.y < $1.y }!
        let readY = DockReading.Geometry.window.bottom - 0.85 * window / 4
        // Below the read line: alone, unlit.
        if bottom.y > readY + 0.15 * window / 4 { #expect(bottom.paired == 0 && bottom.glow == 0) }
        // Above it: paired, the light weaker the higher the pair has risen.
        let above = frame.rungs.filter { $0.y < readY - 0.2 * window / 4 }.sorted { $0.y > $1.y }
        #expect(above.allSatisfy { $0.paired == 1 })
        #expect(above.count >= 3 && above.first!.glow > above.last!.glow)
        // The rung leaving at the top fades out.
        #expect(frame.rungs.first!.opacity < 1 || frame.rungs.first!.y > DockReading.Geometry.window.top + 0.7 * window / 4)
    }

    @Test func theStrandGoesRoundAgainAndHoursOnCostNothing() {
        let hours = DockReading.frame(at: 6 * 3600 + 0.05, strand: DockReading.reads(DockReading.fallbackSequence))
        #expect(hours.rungs.count >= 4 && hours.rungs.count <= 6)
        #expect(hours.rungs.allSatisfy { (0...3).contains($0.base) })
    }

    @Test func reduceMotionLightsThePairsByTheShareDone() {
        #expect(DockReading.still(fraction: 0).veils == [1, 1, 1, 1])
        #expect(DockReading.still(fraction: 0.5).veils == [0, 0, 1, 1])
        #expect(DockReading.still(fraction: 0.625).veils == [0, 0, 0.5, 1])
        #expect(DockReading.still(fraction: 1).isPlain)
        #expect(!DockReading.still(fraction: 0.5).flows)
    }

    @Test func theCanvasMapsOntoTheIconsBody() {
        // The canvas's corners are the rounded square's: 100 of 1024 in from the image's edge.
        let corner = DockReading.Geometry.inImage(0, 0, size: 1024)
        #expect(corner.x == 100 && corner.y == 100)
        let far = DockReading.Geometry.inImage(1024, 1024, size: 1024)
        #expect(far.x == 924 && far.y == 924)
        #expect(DockReading.Geometry.window == (120, 904))
        #expect(window == 4 * DockReading.Geometry.pitch)
        // A pair's halves are cut past its circles: the left base's circle and the right's lie inside the cut.
        let g = DockReading.Geometry.self
        #expect(g.left < 2 * g.middle - g.rightBase - g.radius && g.right > g.rightBase + g.radius)
    }
}
