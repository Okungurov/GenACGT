import Foundation

/// The Health Report's sections, in the order they are read. Each finding sits in exactly one (`HealthFinding.section`).
/// Medicines (PharmCAT), Carrier Status (by the condition's inheritance), and Other Known Variants come as their data
/// does; until then a pathogenic or likely pathogenic ClinVar variant read clearly is one to discuss with a doctor, and
/// the meaning says what one copy or two can mean.
public enum HealthReportSection: String, CaseIterable, Sendable, Codable {
    case discuss, medicines, carrier, other, predicted, uncertain

    public var title: String {
        switch self {
        case .discuss: "Discuss with a Doctor"
        case .medicines: "Medicines"
        case .carrier: "Carrier Status"
        case .other: "Other Known Variants"
        case .predicted: "AI Predictions (AlphaMissense)"
        case .uncertain: "Uncertain Findings"
        }
    }

    /// Where its findings come from, in a few words.
    public var sourceName: String {
        switch self {
        case .discuss, .other, .uncertain: "ClinVar"
        case .medicines: "PharmCAT (CPIC and DPWG guidelines)"
        case .carrier: "ClinVar and Orphanet"
        case .predicted: "AlphaMissense"
        }
    }

    /// One line under the title: what the section holds.
    public var subtitle: String {
        switch self {
        case .discuss: "From ClinVar, a public list of DNA changes that doctors link to health conditions. These are in your DNA and were read clearly. Show them to your GP."
        case .medicines: "What the CPIC and DPWG prescribing guidelines say for your genes, matched by PharmCAT (CYP2D6 by Cyrius). These are the guidelines' words, not GenACGT's advice. Do not start, stop, or change any medicine because of this page: take it to your GP or pharmacist."
        case .carrier: "From ClinVar, with Orphanet saying how each condition is passed on. You have one changed copy of a gene for a condition that needs two. Carriers usually have no symptoms; it can matter for children."
        case .other: "From ClinVar. Changes that raise a risk a little, only sometimes cause a condition, or that experts do not agree about."
        case .predicted: "From AlphaMissense (Google DeepMind), not from ClinVar. A computer’s guess that a change may harm a protein, in genes linked to disease. A prediction, not a diagnosis."
        case .uncertain: "From ClinVar. These could not be read well enough to trust, each with the reason. They are listed so that nothing is hidden."
        }
    }
}

/// How each gene's diseases are inherited (Orphanet, CC BY 4.0; `scripts/build_inheritance.py` writes the table GenACGT
/// ships, BundledResources/health/orphanet_inheritance.tsv): AR, AD, XLR, XLD, MT, Y per gene.
public struct HealthInheritance: Sendable, Equatable {
    public var genes: [String: Set<String>]
    /// "Orphanet 2026-06-23".
    public var release: String

    public init(genes: [String: Set<String>], release: String) { self.genes = genes; self.release = release }

    public static func parse(_ text: String) -> HealthInheritance {
        var genes: [String: Set<String>] = [:]
        var release = "Orphanet"
        for line in text.split(separator: "\n") {
            if line.hasPrefix("#") {
                if let date = line.firstMatch(of: /Orphanet (\d{4}-\d{2}-\d{2})/) { release = "Orphanet \(date.1)" }
                continue
            }
            let fields = line.split(separator: "\t")
            if fields.count == 2 { genes[String(fields[0])] = Set(fields[1].split(separator: ",").map(String.init)) }
        }
        return HealthInheritance(genes: genes, release: release)
    }

    public static func load(_ url: URL) -> HealthInheritance? {
        (try? String(contentsOf: url, encoding: .utf8)).map(parse).flatMap { $0.genes.isEmpty ? nil : $0 }
    }

    public func modes(_ gene: String?) -> Set<String>? { gene.flatMap { genes[$0] } }
}

extension HealthFinding {
    /// The section without inheritance data: a clear call is one to discuss with a doctor.
    public var section: HealthReportSection { doubt == nil ? .discuss : .uncertain }

    /// The section by how the gene's diseases are inherited and, on X, by sex: Carrier Status only when every disease
    /// Orphanet links the gene to is recessive and the person has one copy (a woman's one X copy of an X-linked recessive
    /// one too); a man's X variant, any dominant disease, two copies, or the mitochondrion stay to discuss with a doctor.
    public func section(inheritance: HealthInheritance?, male: Bool?) -> HealthReportSection {
        guard doubt == nil else { return .uncertain }
        guard let modes = inheritance?.modes(site.gene), !modes.isEmpty, site.chrom != "MT", copies == 1 else { return .discuss }
        if site.chrom == "X" {
            return male == false && modes.isSubset(of: ["XLR", "AR"]) ? .carrier : .discuss
        }
        return modes == ["AR"] ? .carrier : .discuss
    }

    /// What the finding means, told by the gene's inheritance when it is known.
    public func meaning(inheritance: HealthInheritance?, male: Bool?) -> String {
        guard doubt == nil, let modes = inheritance?.modes(site.gene), site.chrom != "MT" else { return meaning }
        let classed = site.significance.lowercased()
        switch section(inheritance: inheritance, male: male) {
        case .carrier:
            return "One of your two copies of this gene has a change ClinVar lists as \(classed). The conditions of this gene need two changed copies (\(inheritance?.release ?? "Orphanet")). Carriers of one changed copy usually have no symptoms of such a condition; a child gets it only if both parents pass a copy on."
        default:
            let dominant = modes.contains("AD") || modes.contains("XLD")
            if copies == 2 { return "Both copies of this gene have a change ClinVar lists as \(classed)" + (modes.contains("AR") ? ". For conditions that need two changed copies, this is the pattern that can cause the condition." : ".") }
            if site.chrom == "X", male == true { return "A change on the X chromosome that ClinVar lists as \(classed). A man has only one X, so this is his only copy. What it means depends on the condition." }
            if dominant { return "One of your two copies of this gene has a change ClinVar lists as \(classed). Some conditions of this gene need only one changed copy (\(inheritance?.release ?? "Orphanet")), so it can raise your own risk. A genetics doctor can tell which applies." }
            return meaning
        }
    }

    public func nextStep(inheritance: HealthInheritance?, male: Bool?) -> String {
        guard section(inheritance: inheritance, male: male) == .carrier else { return nextStep }
        return "Worth knowing before having children: your partner can be tested for the same gene. Ask your GP or a genetics service what a carrier result means for you."
    }

    /// "One copy", "Two copies", "On the mitochondrion".
    public var copiesText: String {
        if site.chrom == "MT" { return "On the mitochondrion" }
        return copies == 2 ? "Two copies" : "One copy"
    }

    /// "21 of 40 reads carry it", nil for a chip.
    public var readsText: String? {
        guard let depth else { return fromChip ? "Read on a DNA chip" : nil }
        guard let alt = altReads else { return "\(depth) read\(depth == 1 ? "" : "s") at the site" }
        return depth == 1 ? "\(alt) of 1 read carries it" : "\(alt) of \(depth) reads carry it"
    }

    /// ClinVar's conditions without its placeholders, at most three: "Hereditary breast ovarian cancer syndrome, Fanconi anemia".
    public var conditionText: String {
        let names = site.condition.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !["not provided", "not specified", "see cases"].contains($0.lowercased()) }
        guard !names.isEmpty else { return "Condition not named by the submitters" }
        return names.prefix(3).joined(separator: ", ") + (names.count > 3 ? ", and \(names.count - 3) more" : "")
    }

    /// ClinVar's review status in words.
    public var starsText: String {
        let meaning = switch site.stars {
        case 4: "an official medical guideline"
        case 3: "checked by an expert panel"
        case 2: "several labs agree"
        default: "one lab, with its reasons"
        }
        return "\(site.stars) of 4 review stars (\(meaning))"
    }

    /// What the finding means, in plain words.
    public var meaning: String {
        // The reason is said once, beside the call (`doubt`).
        if doubt != nil { return "This result is not reliable enough to act on." }
        let classed = site.significance.lowercased()
        if site.chrom == "MT" {
            let share = depth.flatMap { d in altReads.map { d > 0 ? Double($0) / Double(d) : 0 } }
            return "Your mitochondria (the cell’s power units, passed down from your mother) carry a change ClinVar lists as \(classed)" + (share.map { String(format: ", found in %.0f%% of the reads. How many of your mitochondria have it affects what it does", $0 * 100) } ?? "") + "."
        }
        if site.chrom == "X" {
            return "A change on the X chromosome that ClinVar lists as \(classed). A man has one X and a woman two, so what it means depends on sex and on how the condition is passed on."
        }
        if copies == 2 {
            return "Both copies of this gene have a change ClinVar lists as \(classed). For conditions that need two changed copies this is the pattern that can cause the condition; for others it can raise the risk."
        }
        return "One of your two copies of this gene has a change ClinVar lists as \(classed). For many conditions this only makes you a carrier who stays well, which matters for children; for some, one copy raises your own risk. A genetics doctor can tell which applies."
    }

    public var nextStep: String {
        doubt == nil
            ? "Show this to your GP and ask if a referral to NHS clinical genetics makes sense. A medical lab test should confirm it before any decision."
            : "Nothing to do about this result alone. It is listed so that a doctor who wants everything can see it."
    }

    /// "chr13:20763686 CG>C": no thousands separators, so it pastes into a genome browser or a lab's search.
    public var positionText: String { "chr\(site.chrom == "MT" ? "M" : site.chrom):\(site.position) \(site.ref)>\(site.alt)" }

    public var clinVarURL: URL? { URL(string: "https://www.ncbi.nlm.nih.gov/clinvar/variation/\(site.variation)/") }
    public var dbSNPURL: URL? { site.rsid.flatMap { URL(string: "https://www.ncbi.nlm.nih.gov/snp/\($0)") } }
    /// GeneReviews (NCBI Bookshelf), searched for the gene: what the condition is and how it is managed.
    public var geneReviewsURL: URL? {
        site.gene.flatMap { gene in URL(string: "https://www.ncbi.nlm.nih.gov/books/NBK1116/?term=\(gene.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? gene)") }
    }
}

/// Everything the Health Report's PDF says, gathered by the app from the kit, its file, and the report (Kit
/// `HealthReportPDF` draws it). Plain values, so it is tested without the app.
public struct HealthReportDocument: Sendable {
    public var person: String
    public var lab: String?
    public var kitID: String?
    /// "Whole genome · 35.2x", "Microarray · 638,466 SNPs".
    public var test: String
    public var coverage: Double?
    public var file: String
    public var report: HealthReport
    /// Source Quality's one line ("Good · 14 good"), when the file was measured.
    public var quality: String?
    /// The aligner that made the file, from its header ("minibwa 0.7-r421"), and the caller GenACGT ran.
    public var aligner: String?
    public var caller: String
    public var appVersion: String
    public var preparedOn: Date
    /// PharmCAT's reading of the same file (GRCh38 genomes), when it was made.
    public var medicines: MedicinesReport?
    /// How the genes' diseases are inherited, and the person's sex (X-linked findings): Carrier Status needs both.
    public var inheritance: HealthInheritance?
    public var male: Bool?
    /// AlphaMissense's reading of the same file, and the gene of each protein it names.
    public var predictions: PredictionsReport?
    public var proteinGenes: ProteinGenes?
    /// ClinVar's benign and common single-base changes: no AI prediction is shown for them.
    public var benign: ClinVarBenign? = nil

    public init(person: String, lab: String?, kitID: String?, test: String, coverage: Double?, file: String, report: HealthReport,
                quality: String?, aligner: String?, caller: String, appVersion: String, preparedOn: Date = .now, medicines: MedicinesReport? = nil,
                inheritance: HealthInheritance? = nil, male: Bool? = nil, predictions: PredictionsReport? = nil, proteinGenes: ProteinGenes? = nil) {
        self.person = person; self.lab = lab; self.kitID = kitID; self.test = test; self.coverage = coverage; self.file = file
        self.report = report; self.quality = quality; self.aligner = aligner; self.caller = caller; self.appVersion = appVersion
        self.preparedOn = preparedOn; self.medicines = medicines; self.inheritance = inheritance; self.male = male
        self.predictions = predictions; self.proteinGenes = proteinGenes
    }

    /// The AI predictions shown: scored 0.9 or more, read clearly, in a gene linked to disease (Orphanet), and not a
    /// variant ClinVar already classed (that finding is in its own section). Dominant genes first, then by score.
    public var shownPredictions: [(hit: PredictionsReport.Hit, gene: String)] {
        guard let predictions else { return [] }
        // The same change, not the same place: another amino acid change at a ClinVar finding's base is its own.
        let classed = Set(report.findings.map { "\($0.site.chrom):\($0.site.position):\($0.site.ref.uppercased()):\($0.site.alt.uppercased())" })
        return predictions.hits.compactMap { hit -> (PredictionsReport.Hit, String)? in
            guard hit.score >= AlphaMissense.shownFrom, hit.isClear, let gene = proteinGenes?.genes[hit.uniprot],
                  inheritance.map({ $0.modes(gene) != nil }) ?? true,
                  benign?.contains(chrom: hit.chrom, position: hit.position, ref: hit.ref, alt: hit.alt) != true,
                  !classed.contains("\(BuildDetector.canonical(hit.chrom)):\(hit.position):\(hit.ref.uppercased()):\(hit.alt.uppercased())") else { return nil }
            return (hit, gene)
        }.sorted { a, b in
            let da = inheritance?.modes(a.1)?.contains("AD") == true, db = inheritance?.modes(b.1)?.contains("AD") == true
            return da != db ? da : a.0.score > b.0.score
        }
    }

    /// What a prediction means, by its gene's inheritance.
    public func meaning(of hit: PredictionsReport.Hit, gene: String) -> String {
        let base = "AlphaMissense predicts this change in the \(gene) protein (\(hit.protein)) is likely to harm it (score \(String(format: "%.3f", hit.score)) of 1). It is only a prediction: many such changes in healthy adults cause nothing."
        guard let modes = inheritance?.modes(gene) else { return base }
        if hit.chrom == "chrX", male == true { return base + " \(gene) is on the X chromosome, and a man has only one copy." }
        if modes == ["AR"] || (modes.isSubset(of: ["AR", "XLR"]) && hit.copies == 1) {
            return base + (hit.copies == 2 ? " \(gene)’s conditions need two changed copies and both of yours have it: worth a genetics doctor’s look." : " \(gene)’s conditions need two changed copies (\(inheritance?.release ?? "Orphanet")): one copy would at most make you a carrier.")
        }
        return base + " Some of \(gene)’s conditions need only one changed copy (\(inheritance?.release ?? "Orphanet")): it would matter only if you or your family show signs of them."
    }

    /// Two or more clear one-copy findings at different places in one gene: each alone would be a carrier's, but together
    /// they may be one on each copy (compound heterozygous), which can cause a recessive condition. Short reads can't tell
    /// whether they sit on one copy or on both, so they are for a doctor, not Carrier Status.
    public func sharesGene(_ finding: HealthFinding) -> Bool {
        guard finding.doubt == nil, finding.copies == 1, finding.site.chrom != "MT", let gene = finding.site.gene else { return false }
        return report.findings.contains {
            $0.doubt == nil && $0.copies == 1 && $0.site.gene == gene && ($0.site.chrom, $0.site.position) != (finding.site.chrom, finding.site.position)
        }
    }

    public func section(of finding: HealthFinding) -> HealthReportSection {
        let section = finding.section(inheritance: inheritance, male: male)
        return section == .carrier && sharesGene(finding) ? .discuss : section
    }
    public func meaning(of finding: HealthFinding) -> String {
        guard sharesGene(finding), finding.section(inheritance: inheritance, male: male) == .carrier, let gene = finding.site.gene else {
            return finding.meaning(inheritance: inheritance, male: male)
        }
        return "One copy of \(gene) has a change ClinVar lists as \(finding.site.significance.lowercased()), and another change in \(gene) was found too. The conditions of this gene need two changed copies. If the two changes sit on different copies (one from each parent), that is the pattern that can cause the condition; if both sit on the same copy, you are a carrier. A genome read in short pieces can't tell which."
    }
    public func nextStep(of finding: HealthFinding) -> String {
        guard sharesGene(finding), finding.section(inheritance: inheritance, male: male) == .carrier else {
            return finding.nextStep(inheritance: inheritance, male: male)
        }
        return "Show both changes to a genetics service: testing your parents, or a test that reads long stretches, tells whether they are on the same copy."
    }

    /// Under this a genome's calls are too thin for health findings (most sites read by a few reads).
    public static let thinCoverage = 15.0
    public var isThin: Bool { !report.fromChip && (coverage ?? 30) < Self.thinCoverage }

    /// The sections that hold findings, in their order, findings by gene within each.
    public var sections: [(section: HealthReportSection, findings: [HealthFinding])] {
        HealthReportSection.allCases.compactMap { section in
            let found = report.findings.filter { self.section(of: $0) == section }.sorted { ($0.site.gene ?? "~", $0.site.position) < ($1.site.gene ?? "~", $1.site.position) }
            return found.isEmpty ? nil : (section, found)
        }
    }

    /// "1 to discuss with a doctor · 2 uncertain", or what nothing found means.
    public var summary: String {
        var parts = sections.map { section, findings in
            let n = findings.count
            return switch section {
            case .discuss: "\(n) to discuss with a doctor"
            case .uncertain: n == 1 ? "1 uncertain finding" : "\(n) uncertain findings"
            case .medicines: n == 1 ? "1 medicine to note" : "\(n) medicines to note"
            case .carrier: n == 1 ? "1 carrier finding" : "\(n) carrier findings"
            case .other: n == 1 ? "1 other known variant" : "\(n) other known variants"
            case .predicted: n == 1 ? "1 AI prediction" : "\(n) AI predictions"
            }
        }
        let predicted = shownPredictions.count
        if predicted > 0 { parts.append(predicted == 1 ? "1 AI prediction" : "\(predicted) AI predictions") }
        if let notable = medicines?.notable.count, notable > 0 {
            parts.insert(notable == 1 ? "1 gene that changes how medicines work" : "\(notable) genes that change how medicines work",
                         at: min(1, parts.count))
        }
        if parts.isEmpty {
            return "None of ClinVar’s \(report.checked.formatted()) pathogenic or likely pathogenic variants was found among the \(report.read.formatted()) sites read. That rules out only those sites, not every condition."
        }
        return parts.joined(separator: " · ")
    }

    /// "A. PersonI Health Report 2026-11-11.pdf": no finding in a file name.
    public var fileName: String {
        let day = ISO8601DateFormatter.string(from: preparedOn, timeZone: .current, formatOptions: [.withFullDate])
        let who = person.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        return "\(who.isEmpty ? "Kit" : who) Health Report \(day).pdf"
    }

    public static let notADiagnosis = "Not a diagnosis. Confirm with an NHS clinical test through your GP before any decision."
    /// What the Health Report is for, said where it is read (the window, the PDF, README): the person's choice of 2 December 2026.
    public static let purpose = "For research and education: it shows what public databases say about your genome. Not for medical decisions."
    /// Whose act a report is (the person's position, 2 December 2026): GenACGT comes without the health databases; the person
    /// turns the module on, downloads them, and runs them on their own genome. Said with the purpose wherever that stands.
    public static let yourChoice = "GenACGT is a tool and comes without ClinVar, PharmCAT, or AlphaMissense. You choose to turn Health Reports on, to download these public databases, and to run them on your own genome, on your own Mac. GenACGT runs the tools you choose and shows what they report."

    /// The methods, line by line.
    public var methods: [String] {
        let sample = [lab, kitID.map { "kit \($0)" }].compactMap { $0 }.joined(separator: ", ")
        var lines = ["Sample: \(sample.isEmpty ? "" : sample + " · ")\(test)", "File read: \(file), on \(report.build)"]
        if let quality { lines.append("File quality (GenACGT Source Quality): \(quality)") }
        if let aligner { lines.append("Aligned with: \(aligner)") }
        lines.append(report.fromChip ? "Genotypes: read from the chip's raw data at ClinVar's positions (A/T and C/G sites left out: a raw-data file states no strand)" : "Variant calls: \(caller)")
        lines.append("ClinVar release \(report.clinvar) (NCBI, public domain): germline variants classed pathogenic or likely pathogenic, with at least one review star; \(report.checked.formatted()) sites on \(report.build), \(report.read.formatted()) of them read in this file")
        if let medicines {
            if let cyp2d6 = medicines.cyp2d6 { lines.append("CYP2D6: \(cyp2d6.text), from the BAM's copies of CYP2D6 and CYP2D7; a confident call is handed to PharmCAT") }
            lines.append("Medicines: PharmCAT \(medicines.pharmcatVersion) (PharmGKB/ClinPGx; data \(medicines.dataVersion)) at its \(1226.formatted()) positions on GRCh38, genotyped by GenACGT with bcftools constrained to PharmCAT's alleles (positions under \(HealthFinding.fewestReads) reads left uncalled); advice from CPIC's and DPWG's guidelines")
        }
        if let inheritance {
            lines.append("Inheritance: \(inheritance.release) (CC BY 4.0), the diseases germline mutations in each gene cause; Carrier Status only for a gene whose every such disease is recessive")
        }
        if predictions != nil {
            lines.append("AI predictions: \(AlphaMissense.source); the genome read at the coding bases it covers (bcftools, single-base variants), each looked up on this Mac; shown from \(AlphaMissense.shownFrom) of 1, in Orphanet's disease genes, ClinVar's classed variants left to their sections; gene names from UniProt (CC BY 4.0)")
        }
        lines.append("Doubt: a site read by fewer than \(HealthFinding.fewestReads) reads, one copy on under 30% of the reads, two copies on under 80%, or a rare variant on a chip")
        lines.append("Prepared with GenACGT \(appVersion) on \(preparedOn.formatted(date: .long, time: .omitted)), on this Mac only: no data was sent anywhere")
        return lines
    }

    public static let validation = "GenACGT's variant calls were checked against the Genome in a Bottle truth set for HG002 (NIST, v4.2.1, GRCh37, chromosome 20 at 30x, confident regions): single-nucleotide variants 99.43% precision and 99.26% recall; insertions and deletions 95.6% and 93.8%. An insertion or deletion is therefore worth confirming more than a single-base change."

    public var limitations: [String] {
        var lines = [
            "Only ClinVar's known pathogenic and likely pathogenic variants are looked at: a variant ClinVar has not classified, a new one, or one of uncertain significance is not reported.",
            "Short reads do not show repeat expansions (Huntington's, fragile X), large deletions or duplications, or genes with close copies elsewhere (SMN1, CYP2D6, PMS2 in part).",
            medicines == nil ? "Medicines (pharmacogenomics) are not in this report: PharmCAT reads a genome on GRCh38." : "Medicines: " + (medicines?.notCalled.map(\.gene).joined(separator: ", ") ?? "") + " are not determined from a genome read this way; a medicine guided by them is not covered.",
            inheritance == nil ? "Carrier status by inheritance is not separated here: one copy of a recessive condition's variant is under Discuss with a Doctor." : "A gene with any dominant disease stays under Discuss with a Doctor even when its variant's own condition is recessive: a clinical geneticist can tell which condition the variant belongs to.",
            "Nothing found does not mean no risk: family history still counts.",
        ]
        if isThin, let coverage { lines.insert(String(format: "This genome was read at %.1fx: most sites have few reads, so most calls are uncertain. A genome of 30x is the usual floor for health findings.", coverage), at: 0) }
        if report.fromChip { lines.insert("A microarray chip reads a few hundred thousand positions; a rare variant called on a chip is more often a chip error than real (Weedon et al., BMJ 2021).", at: 0) }
        return lines
    }

    public static let glossary: [(String, String)] = [
        ("Pathogenic", "ClinVar's submitters judge the variant to cause the condition."),
        ("Likely pathogenic", "Judged to cause it with high confidence, though short of certain."),
        ("One copy / two copies", "Each gene comes in two copies, one from each parent; a variant can be on one (heterozygous) or both (homozygous)."),
        ("Reads", "Short pieces of DNA the sequencer read at the position; more reads, surer call."),
        ("Review stars", "How well ClinVar's classification is supported: 1 one submitter with criteria, 2 several agreeing, 3 an expert panel, 4 a practice guideline."),
        ("GRCh38, GRCh37", "The editions of the human reference genome the positions are given on."),
        ("Metabolizer, function", "How fast a gene's enzyme clears a medicine (poor, intermediate, normal, rapid, ultrarapid), or how well a transporter works: it changes the dose or the choice of medicine."),
        ("CPIC, DPWG", "The Clinical Pharmacogenetics Implementation Consortium and the Dutch Pharmacogenetics Working Group: they write the guidelines PharmCAT applies. Strong, moderate, optional: how sure CPIC's advice is."),
    ]

    public static let sources: [(String, String)] = [
        ("ClinVar (NCBI, public domain)", "https://www.ncbi.nlm.nih.gov/clinvar/"),
        ("dbSNP (NCBI)", "https://www.ncbi.nlm.nih.gov/snp/"),
        ("GeneReviews (NCBI Bookshelf)", "https://www.ncbi.nlm.nih.gov/books/NBK1116/"),
        ("Genome in a Bottle (NIST)", "https://www.nist.gov/programs-projects/genome-bottle"),
        ("Orphanet (inheritance, CC BY 4.0)", "https://www.orpha.net/"),
        ("AlphaMissense (Google DeepMind, CC BY 4.0)", "https://zenodo.org/records/10813168"),
        ("UniProt (gene names, CC BY 4.0)", "https://www.uniprot.org/"),
        ("samtools and bcftools, the reading and the calls (the samtools team; Danecek et al., GigaScience 2021)", "https://www.htslib.org/"),
        ("PharmCAT (PharmGKB/ClinPGx; Sangkuhl et al., Clin Pharmacol Ther 2020; MPL-2.0)", "https://pharmcat.org/"),
        ("Cyrius, CYP2D6 (Illumina; Chen et al., Pharmacogenomics J 2021; PolyForm Strict 1.0.0)", "https://github.com/Illumina/Cyrius"),
        ("CPIC guidelines (CC0 1.0)", "https://cpicpgx.org/guidelines/"),
        ("ClinPGx (PharmGKB; its data and DPWG’s guidance through it, CC BY-SA 4.0)", "https://www.clinpgx.org/"),
    ]
}
