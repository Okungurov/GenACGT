import Foundation
import Synchronization

/// How fast one core of an Apple chip aligns, against an M1's: what lets a time measured on one Mac say how long the same
/// work takes on another before that Mac has run anything (27 November 2026, the person's rule: a Mac the app is opened on
/// for the first time must estimate roughly, then learn from every run).
///
/// The factors follow each generation's single-core speed (Geekbench 6: M1 about 2,400, M2 2,650, M3 3,050, M4 3,750,
/// M5 4,200), checked on our own runs: the same Dante kit (104 Gbp) built on GRCh38 with minibwa took an M1 Pro 10,980 s on
/// 10 threads and an M5 Pro 3,043-4,373 s on 17, which is 1.8 times the work per core, where the table says 1.75. Pro,
/// Max, and Ultra share their generation's cores. A chip not named here counts as the newest one known.
public enum ChipSpeed {
    static let byGeneration: [Int: Double] = [1: 1.0, 2: 1.1, 3: 1.27, 4: 1.56, 5: 1.75]

    /// The generation in "Apple M5 Pro", nil for a name without one.
    static func generation(_ chip: String) -> Int? {
        guard let range = chip.range(of: #"\bM(\d+)\b"#, options: .regularExpression) else { return nil }
        return Int(chip[range].dropFirst())
    }

    /// Per-core speed against an M1's: measured by the speed test (`Calibration`) where a chip has a score, else the table.
    public static func factor(_ chip: String) -> Double {
        if let scored = scoredHere { return scored[chip] ?? tableFactor(chip) }
        return measured.withLock { $0[chip] } ?? tableFactor(chip)
    }

    /// Factors for this task alone (a test that asks what scores would estimate, beside tests that read the table).
    @TaskLocal public static var scoredHere: [String: Double]?

    /// The table's factor for a chip, by its generation.
    public static func tableFactor(_ chip: String) -> Double {
        guard let generation = generation(chip) else { return byGeneration[5]! }
        return byGeneration[generation] ?? (generation > 5 ? byGeneration[5]! * pow(1.1, Double(generation - 5)) : 1)
    }

    /// The factors the speed test measured, set at launch from this Mac's score and the shipped ones, and after a test.
    static let measured = Mutex<[String: Double]>([:])

    /// Takes the factors of these scores in place of the table's for the chips they name.
    public static func calibrate(with scores: [CalibrationScore]) {
        let factors = Calibration.factors(scores)
        measured.withLock { $0 = factors }
    }
}
