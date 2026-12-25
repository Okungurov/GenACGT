// The SDK before macOS 27.3's has ActivityKit too, with every type of it unavailable on a Mac (module 268 in the 26.5 SDK, 313 in
// the 27.3 one): GenACGT compiles there without Live Activities (GitHub's tests, a Mac with Xcode 26).
#if canImport(ActivityKit, _version: 313)
import ActivityKit
import Foundation

/// What Active shows, as a Live Activity in the menu bar (macOS 27.3 and later; 16 December 2026, the person's wish).
/// The same file is compiled into the widget extension (`LiveActivity/`, built by `build.sh`), so both sides read one type.
@available(macOS 27.3, *)
nonisolated struct WorkAttributes: ActivityAttributes {
    nonisolated enum Outcome: String, Codable, Hashable {
        case running, paused, done, failed, stopped
    }

    /// A haplogroup in its place on the card: "Y" and its branch, nil while it is read.
    nonisolated struct Answer: Codable, Hashable {
        var name: String
        var value: String? = nil
        /// How far it has come out, in updates: with each some letters more land one after another (`atOnce`), while made-up names
        /// roll on in the place of the rest; after the `last` a light runs along it and back, and at `all` it just stands there.
        var out = 0
        /// False for the other line's, known before this work: it stands on the card, but is not this work's news.
        var asked = true

        /// The letters that land within one update, a second: not an update for each, for macOS takes 0.3 s to draw one (the M5)
        /// and drops it when the next comes meanwhile (23 December 2026: with three a second whole answers stood still, then
        /// jumped). A long name takes 5 s at most.
        var atOnce: Int { count <= 4 ? 2 : max(3, (count + 4) / 5) }
        private var count: Int { value?.count ?? 0 }
        /// The update its last letter comes with.
        var last: Int { (count + atOnce - 1) / atOnce }
        var all: Int { last + 3 }
        /// The update letter `i` comes with, and how far into it.
        func lands(_ i: Int) -> (update: Int, delay: Double) { (i / atOnce + 1, Double(i % atOnce) * 0.9 / Double(atOnce)) }
    }

    nonisolated struct ContentState: Codable, Hashable {
        /// Active's kind: "Run", "Download", "Analysis", "Haplogroup", "MD5", "Stats", "Move"…
        var kind: String
        /// What it is, in a few words without numbers: "Make 38 BAM", "Y haplogroup", "T2T genome" (`LiveGroup`).
        var title: String
        /// The pill's one word: "38", "Y", "MD5".
        var short: String? = nil
        /// "Step 3 of 7: Sort and mark duplicates", or Active's line when there are no steps.
        var step: String?
        /// The kit's ID, else its session's name.
        var kit: String?
        /// 0…1 when known.
        var fraction: Double?
        /// When it should end, for a countdown; nil when not known.
        var ends: Date?
        /// The build it writes or reads ("t2t", "grch38", `ReferenceBuild`'s raw value), for its colour.
        var build: String?
        var outcome: Outcome
        /// At the end: what went wrong in plain words.
        var message: String?
        /// Each kind of work has its own look (19 December 2026, the person's screenshot of Live Activities): a run's
        /// steps as sections of its strand (short words: "align", "sort") with the one it is at; a move's or download's
        /// From → To with its rate; anything else a ring and its time. Optional: an older app sends none of them.
        var stops: [String]? = nil
        var stopIndex: Int? = nil
        /// Where each step starts on the run's one line (0…1, by the time its step takes), and how far the line is lit.
        var stopShares: [Double]? = nil
        var trackFraction: Double? = nil
        var from: String? = nil
        var to: String? = nil
        var rate: String? = nil
        /// How many bases have flowed through the strand (22 December 2026: the Dock's flow in the Live Activity).
        var flow: Double? = nil
        /// Whether it flows now: at rest its light goes out.
        var flowing: Bool? = nil
        /// What the work looks for, each in its own place from the start: the Y's and the mtDNA's haplogroup.
        var answers: [Answer]? = nil
    }

    var started: Date
}
#endif
