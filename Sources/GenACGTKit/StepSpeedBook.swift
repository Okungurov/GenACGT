import Foundation

/// How long each step of a run that is not a build took on this Mac (an export's genome calls, a Y and MT cut, a health read),
/// kept in a file in Application Support so the next run's time left is measured, not guessed. A build keeps its own,
/// whole, in `SpeedBook`. A step's weight is its expected cost for the file (gigabytes times a constant), so seconds per
/// weight unit carries from a 30x kit to a 70x one. Entries are per chip and step title; the median is used.
public enum StepSpeedBook {
    public struct Entry: Codable, Sendable, Equatable {
        public var title: String
        public var chip: String
        public var rate: Double
        public var date: Date
        /// The Mac's cores when it was timed: what another chip's rate is scaled by when this chip has none of its own.
        public var cores: Int?
        /// "standard" (every core at a lower priority, every run since 26 November 2026), "turbo" (normal priority, before:
        /// never used), or none (timed before the two were told apart).
        public var mode: String?
    }

    /// The mode runs are timed in: its entries are used, else those that name none, never Turbo's.
    static let mode = "standard"

    static let keep = 400

    /// A step's title as the knowledge base keys it: the kit's file names and "(lane 2 of 3)" taken out, so "Realign
    /// PersonA_…_NAx.cram with minibwa (unsorted BAM)" and the same step of another kit are one step, and what one run
    /// taught is known to the next. The weight carries the size.
    public static func key(_ title: String) -> String {
        var key = title
        // A lane's or sample's name with no extension ("Align brg2 with minibwa", "Align ULGEDCB00002 to T2T…") goes too:
        // it is a kit's, and the book ships.
        key = key.replacingOccurrences(of: #"^((?:Re)?[Aa]lign) (?!part |the |every |all )\S+(?= (with|to) )"#, with: "$1 …", options: .regularExpression)
        for pattern in [#"\s*\(lane \d+ of \d+\)"#, #"\S+\.(bam|cram|crai|bai|fastq\.gz|fq\.gz|fastq|fa|vcf|vcf\.gz|txt|zip)\b"#, #"\s{2,}"#] {
            key = key.replacingOccurrences(of: pattern, with: pattern.hasPrefix(#"\s{2"#) ? " " : "…", options: .regularExpression)
        }
        return key.trimmingCharacters(in: .whitespaces)
    }

    /// A build's step as the book keeps it: with the kind of its source. A step's weight is the source's gigabytes, and a GB
    /// of CRAM holds two to three times the reads of a GB of BAM: a realign from a BAM timed by one from a CRAM said 38
    /// minutes left for a build of 5.6 (9 December 2026). Entries from before carry no source and are not used for builds.
    public static func buildTitle(_ title: String, source: String) -> String { "\(title) · from \(source)" }

    /// A build's step whose work went onto an external disk (Temp short of room): sorting and marking duplicates are
    /// write-bound, and on the 4 TB QLC disk a 70x kit's took 0.37 s a unit against 0.09–0.11 on the internal SSD
    /// (11 December 2026). Kept apart; a step never timed there takes the internal one's measure.
    public static func buildTitle(_ title: String, source: String, externalWork: Bool) -> String {
        buildTitle(title, source: source) + (externalWork ? externalSuffix : "")
    }
    public static let externalSuffix = " · work on an external disk"

    public static func read(_ url: URL) -> [Entry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Entry].self, from: data)) ?? []
    }

    /// Keeps the steps that ran for a minute or more... or any, when they carry a weight: a few seconds say little.
    public static func record(_ steps: [SpeedRun.StepTime], chip: String, cores: Int? = nil, in url: URL, date: Date = .now) {
        let fresh = steps.filter { $0.weight > 0 && $0.seconds >= 5 }.map { Entry(title: key($0.title), chip: chip, rate: $0.seconds / $0.weight, date: date, cores: cores, mode: mode) }
        guard !fresh.isEmpty else { return }
        let all = Array((read(url) + fresh).suffix(keep))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(all) { try? data.write(to: url, options: .atomic) }
    }

    /// The steps a newer one does at once, with the share of its weight each had: a build that writes its CRAM alone (23 December
    /// 2026) sorts, marks, and packs in one step. Until it is timed itself, it is timed by those, not by the aligner's pace
    /// (which said 38 minutes for 9).
    public static func replaced(_ title: String) -> [(title: String, share: Double)]? {
        let cram = Pipelines.Cost.cramPerGB
        switch title {
        case "Sort, mark duplicates, and write the CRAM":
            let sort = Pipelines.Cost.sortPerGB + Pipelines.Cost.markdupPerGB
            return [("Sort and mark duplicates", sort / (sort + cram)), ("Write the CRAM archive", cram / (sort + cram))]
        case "Sort by position and write the CRAM":
            let sort = Pipelines.Cost.sortPerGB
            return [("Sort by position", sort / (sort + cram)), ("Write the CRAM archive", cram / (sort + cram))]
        default: return nil
        }
    }

    /// `rates` for the titles, a step never timed taking the rates of the steps it replaced when all of them are known.
    public static func filled(titles: [String], rates: ([String]) -> [Double?]) -> [Double?] {
        zip(titles, rates(titles)).map { title, rate in
            if let rate { return rate }
            guard let parts = replaced(title) else { return nil }
            let known = rates(parts.map(\.title)).compactMap { $0 }
            return known.count == parts.count ? zip(parts, known).reduce(0) { $0 + $1.0.share * $1.1 } : nil
        }
    }

    /// Seconds per weight unit for each title on this chip: the median of what was measured, nil where nothing was. With `cores`, a step this chip
    /// never timed takes another chip's median scaled by the cores (only the processor and the file change, and the file is in the weight):
    /// a rate measured on 10 cores is 10/18 of that on 18.
    public static func learned(titles: [String], chip: String, cores: Int? = nil, entries: [Entry]) -> [Double?] {
        func median(_ rates: [Double]) -> Double? {
            let sorted = rates.sorted()
            return sorted.isEmpty ? nil : sorted[sorted.count / 2]
        }
        /// Measures made in this mode, else those that name none (made before the modes were told apart); never Turbo's.
        func sameMode(_ list: [Entry]) -> [Entry] {
            let exact = list.filter { $0.mode == mode }
            return exact.isEmpty ? list.filter { $0.mode == nil } : exact
        }
        /// Another chip's rate carried here: its cores and its cores' speed against this chip's (`ChipSpeed`).
        func carried(_ title: String) -> Double? {
            guard let cores, cores > 0 else { return nil }
            return median(sameMode(entries.filter { $0.title == title && $0.chip != chip }).compactMap { other in
                other.cores.map { other.rate * Double($0) / Double(cores) * ChipSpeed.factor(other.chip) / ChipSpeed.factor(chip) }
            })
        }
        // How this Mac runs against what other Macs' steps carried here say, from the steps it timed itself: a step it
        // never ran takes that correction too, so each run here sharpens every other step's estimate.
        let ownTitles = Set(entries.filter { $0.chip == chip }.map(\.title))
        let ratios = ownTitles.compactMap { title -> Double? in
            guard let own = median(sameMode(entries.filter { $0.title == title && $0.chip == chip }).map(\.rate)),
                  let other = carried(title), other > 0 else { return nil }
            return own / other
        }
        let macFactor = median(ratios) ?? 1
        return titles.map { title in
            let title = key(title)
            if let own = median(sameMode(entries.filter { $0.title == title && $0.chip == chip }).map(\.rate)) { return own }
            return carried(title).map { $0 * macFactor }
        }
    }
}

extension PipelinePlan {
    /// The run's work folder is on an external disk (Temp short of room, its work beside Results): its write-bound steps
    /// are timed apart (`StepSpeedBook.externalSuffix`). Asked of the folder's disk, or the nearest folder above that exists.
    public var worksOnExternalDisk: Bool { SpeedRun.Facts.isInternal(workingDirectory) == false }
}
