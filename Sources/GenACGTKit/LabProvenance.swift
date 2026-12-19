import Foundation

/// What the lab sent goes into every BAM and CRAM GenACGT makes, and each value says whose it is: the lab's file,
/// found by GenACGT, or entered by the person. Three parts of the header carry it:
/// - @RG CN (the lab), PM (the sequencer), DT (the day, only when the lab's file gave it): the SAM fields any tool reads;
/// - `@CO GenACGT-LabHeader: …`: the lab's own @RG, @PG and @CO lines word for word (tabs as spaces), carried from build
///   to build, so nothing the lab wrote is lost when a realign writes its own read group;
/// - `@CO GenACGT-Fact: key = value · whose (source)`: every fact of the kit card in plain words, readable without GenACGT.
/// The kit card (`@CO GenACGT-KitCard:{json}`) still holds the same facts for GenACGT to read back.
public enum LabProvenance {
    public static let factPrefix = "GenACGT-Fact:"
    public static let labHeaderPrefix = "GenACGT-LabHeader:"

    /// A line this module writes: replaced, never doubled, when the card is written again.
    public static func isProvenanceLine<S: StringProtocol>(_ line: S) -> Bool {
        line.hasPrefix("@CO\t" + factPrefix) || line.hasPrefix("@CO\t" + labHeaderPrefix)
    }

    /// Whose a fact is, in the words a header reader sees.
    public static func whose(_ fact: KitCard.Fact) -> String {
        switch fact.origin {
        case .typed: "entered by the person"
        case .session: "entered by the person (the kit's name and fields in GenACGT)"
        case .file: "from the lab's file (\(fact.source))"
        case .inferred: "found by GenACGT (\(fact.source))"
        case .statistics, .haplogroup, .split: "found by GenACGT (\(fact.source))"
        case .chip: "found by GenACGT from the chip's raw data (\(fact.source))"
        case .other: fact.source
        }
    }

    /// One `@CO GenACGT-Fact:` line per fact of the card as it goes into files (no Person).
    public static func factLines(_ card: KitCard) -> [String] {
        card.forFiles.facts.map { fact in
            "@CO\t" + factPrefix + " " + oneLine("\(fact.key.rawValue) = \(fact.value) · \(whose(fact))")
        }
    }

    /// The lab's header lines as `@CO GenACGT-LabHeader:` lines. A file GenACGT made already carries them: those are
    /// kept as they are, so a build of a build still names the lab's own header, not GenACGT's.
    /// Each line once: a build merged from lanes or parts carried every lane's copy (5 December 2026: a Dante GRCh38 BAM
    /// held its card six times), so a build of it, or its card written again, keeps one.
    public static func labHeaderLines(fromHeader text: String) -> [String] {
        let lines = text.split(separator: "\n").map(String.init)
        let carried = lines.filter { $0.hasPrefix("@CO\t" + labHeaderPrefix) }
        // Carried lines that are themselves one of this app's builds (`isAppBuild`) are not the lab's: dropped.
        if !carried.isEmpty { return isAppBuild(carried) ? [] : unique(carried) }
        // A build of this app that carries no lab lines has none to give: its @RG and @PG are the app's own.
        if isAppBuild(lines) { return [] }
        return unique(lines.filter { line in
            (line.hasPrefix("@RG\t") || line.hasPrefix("@PG\t") || line.hasPrefix("@CO\t"))
                && !KitCard.isCardLine(line) && !isProvenanceLine(line)
        }.map { "@CO\t" + labHeaderPrefix + " " + oneLine($0) })
    }

    /// Reads this app aligned, under any name it has had (6 December 2026: the app's old name left the code on 5 December,
    /// and a build made under it was then taken for the lab's file: PersonC's kit carried that build's @RG and @PG as the lab's
    /// header, and its minibwa and GRCh37 as the lab's aligner and build). Told by what the app's aligning writes, not by its
    /// name: `samtools fixmate` run from an app bundle's BundledResources/bin (fixmate is in the app's aligning pipe only),
    /// or an aligner given a header from a run's work folder (`-H …/<name>-<8 hex>/header.txt`). A lab's file the app only
    /// rewrote stays the lab's: Write Kit Card into Files adds no @PG, and a CRAM made of the lab's BAM adds a samtools view,
    /// not a fixmate; a kit card comment is no sign either (Write Kit Card puts one into the lab's own file). Kept lab lines
    /// (`@CO GenACGT-LabHeader: …`) are read as the lines they hold.
    ///
    /// Breaks when the aligning step runs as one process: samtools-rs's minibwa does `minibwa map | samtools fixmate -m
    /// -u | samtools view -b -1` itself with `map --rs-fixmate --rs-output-fmt bam,level=1` (samtools-rs PR #6), and its
    /// BAM then has no `samtools fixmate` @PG line, only minibwa's with those options in its CL. A build made that way
    /// without a kit header would be taken for the lab's file again. Before the pipeline passes `--rs-fixmate`, this
    /// has to know that line too (the bundled minibwa from BundledResources/bin with `--rs-fixmate` in its CL).
    public static func isAppBuild<S: StringProtocol>(_ lines: [S]) -> Bool {
        lines.contains { line in
            let line = String(line)
            if line.contains("/Contents/Resources/BundledResources/bin/samtools fixmate") { return true }
            return line.firstMatch(of: /-H \S*\/[a-z]+-[0-9A-F]{8}\/header\.txt/) != nil
        }
    }

    /// A header's lines with each @CO line once, in its first place: samtools merge copies every input's comments, so a
    /// build of N lanes or parts carried the card, the facts, and the lab's lines N times. Other lines stay as they are.
    public static func uniqueComments(_ lines: [String]) -> [String] {
        var seen = Set<String>()
        return lines.filter { !$0.hasPrefix("@CO\t") || seen.insert($0).inserted }
    }

    static func unique(_ lines: [String]) -> [String] {
        var seen = Set<String>()
        return lines.filter { seen.insert($0).inserted }
    }

    /// The lab's header lines as the database keeps them for a kit (one text, a line each), so a build from GenACGT's own
    /// FASTQ carries them when the lab's file is not here.
    public static func keptLines(_ text: String?) -> [String] {
        let lines = unique((text ?? "").split(separator: "\n").map(String.init).filter { $0.hasPrefix("@CO\t" + labHeaderPrefix) })
        // Lines kept from one of the app's own builds are not the lab's (`isAppBuild`): none.
        return isAppBuild(lines) ? [] : lines
    }

    /// @RG fields from the card: CN the lab (not the placeholder), PM the sequencer, DT the day the lab's files gave.
    /// Each one's source is said by its `GenACGT-Fact` line.
    public static func readGroupFields(_ card: KitCard) -> [String] {
        var fields: [String] = []
        if let lab = card.knownLab { fields.append("CN:" + oneLine(lab)) }
        if let instrument = card[.instrument] {
            fields.append("PM:" + oneLine(instrument))
            // PL follows the sequencer, so a file GenACGT wrote as ILLUMINA before is put right when its card is written again.
            let vendor = instrument.hasPrefix("Ultima") ? "Ultima" : instrument.hasPrefix("MGI") ? "MGI" : instrument.hasPrefix("Illumina") ? "Illumina" : nil
            if let vendor { fields.append("PL:" + Pipelines.platformTag(vendor)) }
        }
        if let date = card.fact(.testDate), isLabsOwnDate(date) {
            fields.append("DT:" + oneLine(date.value))
        }
        return fields
    }

    /// The day the reads were made, as the lab's own files give it: its BAM's @RG DT, its lane files (Biocampus), the
    /// sequencer's run table (MGI's report), its file names (Sequencing.com), an Illumina run folder. Not a file's date
    /// (the download's), a date found in some folder's name, or one the person typed: those stay in the Fact lines only.
    public static func isLabsOwnDate(_ fact: KitCard.Fact) -> Bool {
        fact.origin == .file || fact.source.hasPrefix("the sequencer's run table") || fact.source == "run folder name"
    }

    /// A file GenACGT made, its card written again: SM and LB the kit ID, and PU's sample part (flow cell.lane.sample) with it,
    /// so a build named before the kit ID was known carries it (1 December 2026: SM:personu, LB:personu, PU:HKAAADSX7.1.personu
    /// stayed after Dante's GFX0000001 was found). ID stays: every read's RG tag names it.
    public static func sampleFields(_ kitID: String, in readGroup: String) -> [String] {
        let kit = oneLine(kitID)
        guard !kit.isEmpty else { return [] }
        let parts = readGroup.components(separatedBy: "\t")
        let old = parts.first { $0.hasPrefix("SM:") }.map { String($0.dropFirst(3)) }
        var fields = ["SM:" + kit, "LB:" + kit]
        if let old, let unit = parts.first(where: { $0.hasPrefix("PU:") }).map({ String($0.dropFirst(3)) }), unit.hasSuffix("." + old) {
            fields.append("PU:" + unit.dropLast(old.count) + kit)
        }
        return fields
    }

    /// Adds the fields whose tags the read group lacks. `separator` is how the line separates its fields:
    /// "\\t" for an aligner's -R argument, "\t" for a header line.
    public static func adding(_ fields: [String], to readGroup: String, separator: String = "\\t") -> String {
        let parts = readGroup.components(separatedBy: separator)
        let tags = Set(parts.dropFirst().map { String($0.prefix(3)) })
        let missing = fields.filter { !tags.contains(String($0.prefix(3))) }
        return missing.isEmpty ? readGroup : (parts + missing).joined(separator: separator)
    }

    /// Sets the fields in a header's @RG line (a file GenACGT made, its card written again): CN, PM, DT replaced.
    public static func setting(_ fields: [String], in readGroup: String) -> String {
        let tags = Set(fields.map { String($0.prefix(3)) })
        let kept = readGroup.components(separatedBy: "\t").filter { !tags.contains(String($0.prefix(3))) }
        return (kept + fields).joined(separator: "\t")
    }

    /// No tabs or line breaks inside a header field or comment.
    static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }
}
