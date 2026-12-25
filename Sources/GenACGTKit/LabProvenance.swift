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
    /// Lines a tool wrote between the lab and GenACGT (22 December 2026, the person: a Wegen kit's header carried WGS
    /// Extract's realign, `@RG ID:1 SM:WGSE` and its bwa mem, as "the lab's header"; every hand that touched the reads must
    /// say who it was): `@CO GenACGT-Earlier: WGS Extract · <line>`.
    public static let earlierPrefix = "GenACGT-Earlier:"

    /// A line this module writes: replaced, never doubled, when the card is written again.
    public static func isProvenanceLine<S: StringProtocol>(_ line: S) -> Bool {
        line.hasPrefix("@CO\t" + factPrefix) || isCarried(line)
    }

    /// A carried line of what came before GenACGT: the lab's own, or an earlier tool's.
    public static func isCarried<S: StringProtocol>(_ line: S) -> Bool {
        line.hasPrefix("@CO\t" + labHeaderPrefix) || line.hasPrefix("@CO\t" + earlierPrefix)
    }

    /// Who wrote a header line before GenACGT.
    public enum Hand: String, Sendable, CaseIterable {
        case lab = "Lab"
        case wgsExtract = "WGS Extract"
        case personal = "the person's own tools"
    }

    /// The header line a carried line holds (tabs as spaces), without its prefix and its hand.
    public static func carriedContent(_ line: String) -> String {
        if line.hasPrefix("@CO\t" + labHeaderPrefix) { return String(line.dropFirst(4 + labHeaderPrefix.count)).trimmingCharacters(in: .whitespaces) }
        if line.hasPrefix("@CO\t" + earlierPrefix) {
            let rest = line.dropFirst(4 + earlierPrefix.count).trimmingCharacters(in: .whitespaces)
            if let dot = rest.range(of: " · ") { return String(rest[dot.upperBound...]) }
            return rest
        }
        return line
    }

    /// The hand of each line of one header's pre-GenACGT lines. WGS Extract tells itself by its folder in a command
    /// (WGSExtract…) or by its read group's placeholders (SM WGSE, LB lb); a command run on a Mac (/Users/, Homebrew,
    /// MacPorts, an external disk) is the person's own, and WGS Extract's when WGS Extract is in the same header (its
    /// samtools sort and markdup name no WGS Extract folder). Lab pipelines run on Linux servers: the rest is the lab's.
    public static func hands(_ contents: [String]) -> [Hand] {
        let wgse = contents.contains(where: isWGSExtractLine)
        return contents.map { line in
            if isWGSExtractLine(line) { return .wgsExtract }
            if isMacCommand(line) { return wgse ? .wgsExtract : .personal }
            return .lab
        }
    }

    static func isWGSExtractLine(_ line: String) -> Bool {
        if line.contains("WGSExtract") { return true }
        guard line.hasPrefix("@RG") else { return false }
        let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        return fields.contains("SM:WGSE") || fields.contains("LB:lb") && fields.contains("ID:1")
    }

    static func isMacCommand(_ line: String) -> Bool {
        guard line.hasPrefix("@PG") else { return false }
        return ["/Users/", "/opt/homebrew/", "/opt/local/", "/Volumes/", "/Applications/"].contains { line.contains($0) }
    }

    /// Carried or raw lines written again with their hand: the lab's as `GenACGT-LabHeader`, the others as `GenACGT-Earlier`.
    static func withHands(_ contents: [String]) -> [String] {
        zip(contents, hands(contents)).map { content, hand in
            hand == .lab ? "@CO\t" + labHeaderPrefix + " " + content : "@CO\t" + earlierPrefix + " " + hand.rawValue + " · " + content
        }
    }

    /// The tools that realigned the reads before GenACGT: "WGS Extract · BWA-MEM 0.7.17-r1188 · hg38.fa.gz", from the
    /// first earlier aligner's @PG.
    public static func earlierAligner(_ carried: [String]) -> (hand: Hand, label: String, fastq: [String])? {
        let contents = carried.filter(isCarried).map(carriedContent)
        for (line, hand) in zip(contents, hands(contents)) where hand != .lab && line.hasPrefix("@PG") {
            let fields = line.split(separator: " ").map(String.init)
            func tag(_ t: String) -> String? { fields.first { $0.hasPrefix(t + ":") }.map { String($0.dropFirst(t.count + 1)) } }
            guard let name = tag("PN") ?? tag("ID"), ["bwa", "minibwa", "bwa-mem2", "bwa-mem4", "minimap2", "bowtie2"].contains(name.lowercased()) else { continue }
            let reference = fields.first { $0.hasSuffix(".fa") || $0.hasSuffix(".fa.gz") || $0.hasSuffix(".fasta") || $0.hasSuffix(".fna") || $0.hasSuffix(".fasta.gz") }
            let fastq = fields.filter { f in [".fastq.gz", ".fq.gz", ".fastq", ".fq"].contains { f.hasSuffix($0) } }.map { URL(fileURLWithPath: $0).lastPathComponent }
            let tool = name == "bwa" ? "BWA-MEM" : name
            let label = [hand.rawValue, [tool, tag("VN")].compactMap { $0 }.joined(separator: " "), reference.map { URL(fileURLWithPath: $0).lastPathComponent }]
                .compactMap { $0 }.joined(separator: " · ")
            return (hand, label, fastq)
        }
        return nil
    }

    /// A kit ID from the lab's FASTQ names ("12345678901234_R1.fastq.gz" → 12345678901234): the name without its read and
    /// lane marks, kept when it has a digit and six characters or more.
    public static func kitID(fromFASTQNames names: [String]) -> String? {
        let stems = Set(names.map { name -> String in
            var stem = name
            for ext in [".fastq.gz", ".fq.gz", ".fastq", ".fq"] where stem.hasSuffix(ext) { stem = String(stem.dropLast(ext.count)); break }
            if let mark = stem.firstMatch(of: /([._-](L0?\d))?[._-]R?[12](_001)?$/) { stem = String(stem[..<mark.range.lowerBound]) }
            return stem
        })
        guard stems.count == 1, let stem = stems.first, stem.count >= 6, stem.contains(where: \.isNumber) else { return nil }
        return stem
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
        let carried = lines.filter(isCarried)
        // Carried lines that are themselves one of this app's builds (`isAppBuild`) are not the lab's: dropped. Each is
        // given its hand again, so a file carried before the hands were told (WGS Extract's lines as the lab's) says it now.
        if !carried.isEmpty { return isAppBuild(carried) ? [] : withHands(unique(carried.map(carriedContent))) }
        // A build of this app that carries no lab lines has none to give: its @RG and @PG are the app's own.
        if isAppBuild(lines) { return [] }
        return withHands(unique(lines.filter { line in
            (line.hasPrefix("@RG\t") || line.hasPrefix("@PG\t") || line.hasPrefix("@CO\t"))
                && !KitCard.isCardLine(line) && !isProvenanceLine(line)
        }.map(oneLine)))
    }

    /// Reads this app aligned, under any name it has had (6 December 2026: the app's old name left the code on 5 December,
    /// and a build made under it was then taken for the lab's file: PersonC's kit carried that build's @RG and @PG as the lab's
    /// header, and its minibwa and GRCh37 as the lab's aligner and build). Told by what the app's aligning writes, not by its
    /// name: `samtools fixmate` run from an app bundle's BundledResources/bin (fixmate is in the app's aligning pipe only),
    /// or an aligner given a header from a run's work folder (`-H …/<name>-<8 hex>/header.txt`). A lab's file the app only
    /// rewrote stays the lab's: Write Kit Card into Files adds no @PG, and a CRAM made of the lab's BAM adds a samtools view,
    /// not a fixmate; a kit card comment is no sign either (Write Kit Card puts one into the lab's own file). Kept lab lines
    /// (`@CO GenACGT-LabHeader: …`) are read as the lines they hold.
    public static func isAppBuild<S: StringProtocol>(_ lines: [S]) -> Bool {
        lines.contains { line in
            let line = String(line)
            if line.contains("/Contents/Resources/BundledResources/bin/samtools fixmate") { return true }
            // samtools-rs runs every command since 19 December 2026: its fixmate from the bundle's samtools-rs folder; and
            // since 0.1.8 its minibwa does fixmate itself, leaving one @PG, minibwa's, with --rs-fixmate in its command
            // (20 December 2026, George's note: the app's aligning is the only place it is used).
            if line.contains("/Contents/Resources/BundledResources/samtools-rs/bin/samtools fixmate") { return true }
            if line.hasPrefix("@PG\t"), line.contains("\tID:minibwa"), line.contains("--rs-fixmate") { return true }
            // bwa-mem4 with the option only GenACGT's build of it has.
            if line.hasPrefix("@PG\t"), line.contains("\tID:bwa-mem4"), line.contains(BWAMem4.fixmateOption) { return true }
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
        let lines = unique((text ?? "").split(separator: "\n").map(String.init).filter(isCarried))
        // Lines kept from one of the app's own builds are not the lab's (`isAppBuild`): none.
        return isAppBuild(lines) ? [] : withHands(lines.map(carriedContent))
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
