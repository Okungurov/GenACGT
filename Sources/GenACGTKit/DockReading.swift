import Foundation

/// The Dock icon while GenACGT works: the ladder is sequenced as a lab's sequencer reads DNA, by synthesis, and the strand
/// flows. It rises without stopping, a stream of bases coming in alone at the bottom; as each crosses the read line its
/// partner arrives and lights in its dye's colour (the flash a sequencer's camera reads the base by), and the pair rises
/// glowing, the light flickering and dying away towards the top, as sparks over a fire. The pairs keep the icon's own size
/// and its four rows (no narrowing since 5 December 2026, the person's wish). The icon comes alive and comes to rest (the
/// person's words): as the work starts the strand gathers speed from the icon as it is, and when the work ends or pauses
/// it slows to a standstill on the icon's own A C G T (`Landing`), so neither end is seen to jump. What flows are short
/// reads, an empty row between them: the kit's own, where a tool is reading them now, each one's first 10 to 15 bases as
/// the sequencer read them (`tape`, written in below the window, `unseen`; found by `LiveReads`); while no tool reads
/// reads, pieces of a real chromosome, the human mitochondrion (rCRS), 10 to 15 bases each (a real read is about 150),
/// each from a place of its own, about half of them off the other strand, as a sequencer reads a genome cut into short
/// pieces from everywhere at once (`reads`). Every flow starts with the icon's own A C G T. With Reduce Motion nothing moves: the icon's four pairs light by the work's share done, a quarter each,
/// the ones not read veiled.
///
/// Each pair is the icon's own, taken from the row that draws it (the left strand reads A, C, G, T down the rows, so the
/// pair with A on the left is row 0's, with C row 1's): the letters are macOS's own rendering of the icon, in the
/// person's icon style, never drawn again. Positions are in Icon Composer's canvas (1024 points, the icon's rounded
/// square, y down), the same as the icon's layers drawn by tools/icon_layers.py: keep the two in step.
public enum DockReading {
    public enum Geometry {
        public static let canvas = 1024.0
        /// The four base pairs' centres, top to bottom (icon_layers.py ROWS).
        public static let rows: [Double] = [218, 414, 610, 806]
        public static let pitch = 196.0
        /// The ladder's middle, where a pair's two halves meet, and the right strand's circles' centre (icon_layers.py
        /// LEFT, RIGHT).
        public static let middle = 512.0, rightBase = 658.0
        /// A base's circle (icon_layers.py RADIUS).
        public static let radius = 83.0
        /// Where a pair's halves are cut, out from the middle: past its circles' edges (283 and 741), with room for their
        /// shadow. The icon has no rails since 5 December 2026: the pairs alone.
        public static let left = 250.0, right = 774.0
        /// The pairs with their shadows (the art reaches 283–741 across, 135–909 down) and the plate round them: what the
        /// flow redraws.
        public static let ladder = (left: 222.0, right: 802.0, top: 100.0, bottom: 924.0)
        /// macOS draws an app icon's rounded square 824 of 1024 wide, centred: the canvas maps onto that body.
        public static let body = 824.0 / 1024.0

        /// The band row `index` takes, top and bottom: its pair, its bonds, and the plate round them.
        public static func band(_ index: Int) -> (top: Double, bottom: Double) {
            (rows[index] - pitch / 2, rows[index] + pitch / 2)
        }

        /// The window the strand flows through: the four rows' bands.
        public static var window: (top: Double, bottom: Double) { (band(0).top, band(rows.count - 1).bottom) }

        /// A canvas point in an icon image `size` wide, from its top-left corner.
        public static func inImage(_ x: Double, _ y: Double, size: Double) -> (x: Double, y: Double) {
            let scale = size * body / canvas, margin = size * (1 - body) / 2
            return (margin + x * scale, margin + y * scale)
        }
    }

    /// The bases by number, as the icon's left strand has them down its rows: 0 A, 1 C, 2 G, 3 T.
    public static let letters: [Character] = ["A", "C", "G", "T"]

    /// A base's partner: A with T, C with G.
    public static func partner(_ base: Int) -> Int { 3 - base }

    /// One base of the template in the window, with what is paired to it.
    public struct Rung: Equatable, Sendable {
        /// The template's base (0 A, 1 C, 2 G, 3 T): the icon's row that draws this pair.
        public var base: Int
        /// Its centre, canvas y.
        public var y: Double
        /// Coming in at the bottom or rising out at the top it fades.
        public var opacity: Double
        /// Its partner on the right strand: 0 not there yet, 1 bound.
        public var paired: Double
        /// The partner's dye: lit as it binds, dying away as the pair rises.
        public var glow: Double
        /// The light that runs across the pair as it is read, as a shimmer runs along a word: where it is (0 coming in at
        /// the left, 1 gone at the right) and how bright; 0 bright, none.
        public var sweep: Double, shine: Double

        public init(base: Int, y: Double, opacity: Double = 1, paired: Double = 1, glow: Double = 0, sweep: Double = 0, shine: Double = 0) {
            self.base = base
            self.y = y
            self.opacity = opacity
            self.paired = paired
            self.glow = glow
            self.sweep = sweep
            self.shine = shine
        }
    }

    /// One picture: the rungs in the window, at the icon's own size, and how veiled each of the icon's rows is (Reduce
    /// Motion's, 0 lit, 1 not read).
    public struct Frame: Equatable, Sendable {
        public var rungs: [Rung]
        public var veils: [Double]

        public init(rungs: [Rung], veils: [Double]) {
            self.rungs = rungs
            self.veils = veils
        }

        /// The icon as it is: A C G T in their rows, all paired, nothing moving, lit, or veiled.
        public var isPlain: Bool { rungs == DockReading.plainRungs && veils.allSatisfy { $0 <= 0 } }
        /// The ladder is drawn moved: only the icon's own four rows, veiled or not, need no redrawing.
        public var flows: Bool { rungs != DockReading.plainRungs }
    }

    static var plainRungs: [Rung] { Geometry.rows.indices.map { Rung(base: $0, y: Geometry.rows[$0]) } }

    /// The flow: this many bases a second once under way, the icon's four rows in the window.
    public static let basesPerSecond = 3.5
    /// The flow's pace follows how hard the Mac works (the person's idea): from `slowest` bases a second when it idles to
    /// `fastest` at full load, never so fast the letters blur nor so slow it seems stopped. The real speed of a tool is
    /// millions of bases a second and can't be shown. A multiple of `basesPerSecond`, the flow's own clock running at it.
    public static let slowest = 1.0, fastest = 8.0
    public static func tempo(cpuLoad: Double) -> Double {
        let load = min(1, max(0, cpuLoad))
        return (slowest + (fastest - slowest) * load) / basesPerSecond
    }

    /// The icon comes alive over this long: the strand gathers speed from rest, its speed rising smoothly (no jolt at the
    /// start or as it reaches full speed).
    public static let settle: TimeInterval = 1.6
    /// Frames a second: the flow glides at 1 to 8 bases a second. 30 until 15 December 2026, when the Dock's own process
    /// redrawing the tile was about 15% of a core on the M1 through a whole build; the app's frame costs about 0.2 ms.
    public static let framesPerSecond = 15.0
    /// The read line, in rows above the window's bottom: a base crossing it gets its partner.
    static let readLine = 0.85
    /// A partner arrives over this much of a row, and its dye dies away over about this many rows as it rises.
    static let arrival = 0.3, glowLength = 1.6
    /// The shimmer crosses a pair while it rises this many rows from the moment its partner arrives (about half a second).
    static let sweepRows = 1.8
    /// Rungs fade over this much of a row as they come in and rise out; at rest (the icon) half a row, so its four rows
    /// stand whole.
    static let edgeFade = 0.7, restFade = 0.5
    /// How strongly a pair not read yet is veiled (Reduce Motion): still there to see, plainly not read.
    public static let veilStrength = 0.62
    /// rCRS's first bases, read when the bundled rCRS can't be: the reading needs some real sequence.
    public static let fallbackSequence = "GATCACAGGTCTATCACCCTATTAACCACTCACGGGAGCTCTCCATGCATTTGGTATTTTCGTCTGGGGG"

    /// A read's length here: a sequencer's short read (about 150 bases), scaled down to what a Dock tile shows.
    public static let readLengths = 10...15
    /// What the Dock reads, round and round: reads one after another, nil the empty row between two. The first is the
    /// icon's own A C G T and the sequence's first 8 bases; each after it `readLengths` long from a place of its own in the
    /// sequence, about half of them off the other strand (its reverse complement, as a sequencer reads both). Bases other
    /// than A C G T (rCRS's N) are left out. The same reads each time: chosen by a fixed seed.
    public static func reads(_ sequence: String, count: Int = 200) -> [Int?] {
        var bases = sequence.uppercased().compactMap { letters.firstIndex(of: $0) }
        if bases.count <= readLengths.upperBound { bases = fallbackSequence.compactMap { letters.firstIndex(of: $0) } }
        var random = Random(seed: 0x5EED_AC67)
        var reads: [Int?] = Array(letters.indices) + bases.prefix(8).map { $0 } + [nil]
        for _ in 1..<max(1, count) {
            let length = readLengths.lowerBound + Int(random.next() % UInt64(readLengths.count))
            let start = Int(random.next() % UInt64(bases.count - length + 1))
            let piece = bases[start..<(start + length)]
            let read = random.next() % 2 == 0 ? Array(piece) : piece.reversed().map(partner)
            reads += read.map { $0 } + [nil]
        }
        return reads
    }

    /// The kit's own reads as the strand shows them (`LiveReads`): an empty row before each, then its first bases, as the
    /// sequencer read them first, `readLengths` long by turns (a whole read, about 150, would take 40 seconds to pass).
    public static func tape(_ reads: [[Int]]) -> [Int?] {
        reads.enumerated().flatMap { index, read -> [Int?] in
            let length = readLengths.lowerBound + (index * 7 + read.count) % readLengths.count
            return [nil] + read.prefix(length).map { $0 }
        }
    }

    /// The first place in the strand, `elapsed` seconds into the flow, that is not yet in the picture, with a row to spare:
    /// what is written there from now on shows without a visible base changing.
    public static func unseen(at elapsed: TimeInterval) -> Int {
        Int(flowed(at: elapsed) + Double(Geometry.rows.count)) + 2
    }

    /// SplitMix64: the same numbers for the same seed.
    struct Random {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Rows flowed by `t` seconds in: the speed rises as smoothstep over the settle (its integral, u³ − u⁴/2), then stays.
    static func flowed(at t: TimeInterval) -> Double {
        guard t < settle else { return basesPerSecond * (t - settle / 2) }
        let u = max(0, t) / settle
        return basesPerSecond * settle * (u * u * u - u * u * u * u / 2)
    }

    /// Rows a second at `t`.
    static func speed(at t: TimeInterval) -> Double { basesPerSecond * smooth(min(1, max(0, t) / settle)) }

    /// The icon coming to rest when the work ends (or pauses): from `stop` the strand slows to a standstill over about
    /// four seconds, its speed falling as smootherstep (no jolt as it begins to slow, and it creeps the last of the way),
    /// and what it stops on is the icon itself, its own A C G T coming in at the bottom as the last four bases and standing
    /// in their rows, paired, their light gone, so the Dock's own icon takes over with nothing seen to change.
    public struct Landing: Equatable, Sendable {
        /// When it began, seconds into the flow, and the rows flowed by then.
        public var stop: TimeInterval, from: Double
        /// The strand's index of the icon's A: two rows below the window when the landing begins (a longer, softer
        /// landing), it ends in the top row.
        public var rest: Int
        /// The speed it slows from, and how long it takes.
        public var speed: Double, duration: TimeInterval
        /// When it stands still on the icon, seconds into the flow.
        public var ends: TimeInterval { stop + duration }

        public init(stoppingAt stop: TimeInterval) {
            let count = Double(Geometry.rows.count)
            self.stop = max(0, stop)
            from = DockReading.flowed(at: self.stop)
            // Two after the first base not yet in the window: the icon's A takes its place in the strand.
            rest = Int((from + count - 1e-9).rounded(.up)) + 2
            // Slowing as the smootherstep falls covers half what the starting speed would: the duration that lands it there.
            // (A landing begun in the first moments of the flow slows from no less than half speed.)
            speed = max(DockReading.speed(at: self.stop), basesPerSecond / 2)
            duration = 2 * (Double(rest) - from) / speed
        }

        /// How far it has come, 0 at `stop`, 1 at rest, and the rows flowed by `t`.
        func progress(at t: TimeInterval) -> (landed: Double, flowed: Double) {
            let u = min(1, max(0, (t - stop) / duration))
            // The speed is speed · (1 − smootherstep(u)); its integral, smootherstep's being u⁶ − 3u⁵ + 2.5u⁴.
            let u4 = u * u * u * u
            return (u, from + speed * duration * (u - (u4 * u * u - 3 * u4 * u + 2.5 * u4)))
        }
    }

    /// The picture `elapsed` seconds into the work, reading `strand` (`reads`: nil an empty row); with `landing`, coming
    /// to rest on the icon from its stop on. Row k's centre sits k + ½ − s rows below the window's top, s the rows flowed
    /// by; the icon's own four are paired from the start, every later base as it crosses the read line.
    public static func frame(at elapsed: TimeInterval, strand: [Int?], landing: Landing? = nil) -> Frame {
        let count = Geometry.rows.count
        guard !strand.isEmpty else { return Frame(rungs: plainRungs, veils: Array(repeating: 0, count: count)) }
        let t = max(0, elapsed)
        let settled = smooth(min(1, t / settle))
        let rows = Double(count), pitch = Geometry.pitch
        var position = flowed(at: t), landed = 0.0, rest = Int.max
        if let landing, t > landing.stop {
            let progress = landing.progress(at: t)
            // At rest: the icon as it is (from its end on, whatever the rounding of the progress).
            guard t < landing.ends, progress.landed < 1 else { return Frame(rungs: plainRungs, veils: Array(repeating: 0, count: count)) }
            (position, landed, rest) = (progress.flowed, smooth(progress.landed), landing.rest)
        }
        // The rows' edges fade as the strand moves, not while it stands as the icon.
        let edge = restFade + (edgeFade - restFade) * settled * (1 - landed)
        let read = rows - readLine
        var rungs: [Rung] = []
        let first = Int((position - 1).rounded(.up)), last = Int((position + rows).rounded(.down))
        for k in max(0, first)...max(0, last) {
            let row = Double(k) + 0.5 - position
            // Wholly above the window's top or below its bottom: not in the picture.
            guard row + 0.5 > 0, row - 0.5 < rows else { continue }
            let fade = smooth(clamp(row / edge)) * smooth(clamp((rows - row) / edge))
            let passed = read - row
            var paired = k < count ? 1 : smooth(clamp(passed / arrival + 0.5))
            var glow = 0.0, sweep = 0.0, shine = 0.0
            if k >= count {
                glow = passed < -arrival / 2 ? 0 : passed < 0 ? smooth(clamp((passed + arrival / 2) / (arrival / 2))) : exp(-passed / (glowLength / 2))
                // Flickering as a flame does, each pair at its own beat; the light goes as the strand comes to rest.
                glow *= (0.84 + 0.16 * sin(t * 19 + Double(k) * 2.1)) * (1 - landed)
                // The shimmer, once across the pair, from its partner's arrival on.
                let crossing = (passed + arrival / 2) / sweepRows
                if crossing > 0, crossing < 1 { (sweep, shine) = (crossing, 1 - landed) }
            }
            // The icon's own bases, last in: A in the top row down to T, which rests below the read line and gets its
            // partner as the strand stops.
            let base: Int?
            if k >= rest {
                guard k - rest < count else { continue }
                base = k - rest
                paired = max(paired, landed)
            } else if k < count {
                // The icon's own four, whatever the strand now holds there.
                base = k
            } else {
                base = strand[k % strand.count]
            }
            guard let base else { continue }
            rungs.append(Rung(base: base, y: Geometry.window.top + row * pitch, opacity: fade, paired: paired, glow: glow,
                              sweep: sweep, shine: shine))
        }
        return Frame(rungs: rungs, veils: Array(repeating: 0, count: count))
    }

    /// Reduce Motion (and a paused run): nothing moves, the icon's pairs lit by the share done (the first as the work
    /// starts reading it, all four at the end); a share not known leaves the icon as it is.
    public static func still(fraction: Double?) -> Frame {
        let count = Geometry.rows.count
        guard let fraction else { return Frame(rungs: plainRungs, veils: Array(repeating: 0, count: count)) }
        let done = clamp(fraction) * Double(count)
        return Frame(rungs: plainRungs, veils: (0..<count).map { 1 - clamp(done - Double($0)) })
    }

    private static func clamp(_ value: Double) -> Double { min(1, max(0, value)) }
    private static func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
}
