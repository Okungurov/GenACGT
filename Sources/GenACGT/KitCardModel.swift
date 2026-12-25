import AppKit
import Foundation
import GenACGTKit
import SwiftUI

/// The session's kit card: what its files say, corrected by hand, kept in the database (sessions.kit_card).
extension AppModel {
    // MARK: Lab and kit

    /// Lab and kit that name the files: typed values, else @RG CN and SM, else file and session names.
    func kit(for session: WGSSession) -> KitIdentity {
        let automatic = automaticKit(for: session)
        // The name the session is given; a blank session's placeholder names nobody.
        let name = session.name == "New Session" ? "" : session.name
        return KitIdentity(lab: session.lab ?? automatic.lab, kitID: session.kitID ?? automatic.kitID, name: name)
    }

    func automaticKit(for session: WGSSession) -> KitIdentity {
        let card = kitCard(for: session)
        // The lab's sample name when it is a kit ID of a known lab (Dante's GFX0000001 in @RG SM): the kit ID, and its lab, before
        // the folder's name and the placeholder Lab (1 December 2026: a build from GenACGT's FASTQ, its database gone with an
        // Uninstall, read SM:personu and the lab "Lab" though the card held sample = GFX0000001).
        let sampleKit = card[.sample].flatMap { KitCard.lab(forKitID: $0) != nil ? $0 : nil }
        // A kit ID a file carries with source "session" is the identity GenACGT wrote: the folder's name when nothing better was
        // known ("personu" stood above the lab's GFX0000001 for good). The lab's own kit ID in SM comes before it.
        let kitID = (card.fact(.kitID)?.source == "session" ? sampleKit : nil) ?? card[.kitID] ?? sampleKit
        return KitIdentity(lab: card[.lab] ?? kitID.flatMap { KitCard.lab(forKitID: $0) } ?? KitCard.placeholderLab,
                           kitID: kitID ?? KitIdentity.clean(session.name))
    }

    /// Facts ("key=value", a line each) once taken from GenACGT's own build as the lab's, never shown as the lab's again.
    static let notLabKey = "card.notLab"
    static func notLabFacts(_ session: WGSSession) -> Set<String> {
        Set((session.overrides[notLabKey] ?? "").split(separator: "\n").map(String.init))
    }

    /// Where the kit's haplogroups came from (build, coverage, file): kept with the session, so a worse file never
    /// overwrites calls from a better one, even after that one is gone.
    static let haploSourceKey = "haplo.source"

    func storedHaploRank(_ session: WGSSession) -> HaploRank? {
        session.overrides[Self.haploSourceKey].flatMap { try? JSONDecoder().decode(HaploRank.self, from: Data($0.utf8)) }
    }

    func keepHaploRank(_ rank: HaploRank, for id: UUID) {
        guard let data = try? JSONEncoder().encode(rank), let text = String(data: data, encoding: .utf8) else { return }
        try? vault.setOverride(id, key: Self.haploSourceKey, value: text)
        cacheOverride(id, key: Self.haploSourceKey, value: text)
    }

    /// The share of bases at Q30 or better, counted over every read while GenACGT built the genome from them.
    private static let countedQ30Key = "counted.q30"

    func keepCountedQ30(_ share: Double, for id: UUID) {
        let text = String(format: "%.1f%%", 100 * share)
        try? vault.setOverride(id, key: Self.countedQ30Key, value: text)
        cacheOverride(id, key: Self.countedQ30Key, value: text)
    }

    /// The kit card: facts corrected by hand first, then typed Lab and Kit ID, then what the files say.
    /// found: the files' card when the caller has it already (the header reads it once for all its fields).
    func kitCard(for session: WGSSession, found: KitCard? = nil) -> KitCard {
        var card = KitCard()
        for key in KitCard.Key.allCases { card.add(key, session.overrides[key.rawValue], source: "typed") }
        card.add(.lab, session.lab, source: "typed")
        card.add(.kitID, session.kitID, source: "typed")
        card.merge(found ?? foundCard(for: session))
        // The lab's own number stands first where it gives one.
        card.add(.q30, session.overrides[Self.countedQ30Key], source: "counted over every read in GenACGT’s build")
        // A closed session: what was found while it was open (coverage, Y coverage, haplogroups) comes from the database.
        if workspace?.sessionID != session.id, let stored = session.kitCard { card.merge(stored.withoutPlaceholders) }
        // A kit with the lab's own report: a file's date is the download's, not the sequencing day (the stored card may hold one).
        if card[.labReport] != nil { card.facts.removeAll { $0.key == .testDate && $0.source.hasPrefix("file date") } }
        // Facts once read from one of GenACGT's own builds as the lab's (`dropAppBuildLabHeader`): the builds made since carry
        // them in their embedded cards, so they are left out wherever they come from.
        let notLab = Self.notLabFacts(session)
        if !notLab.isEmpty { card.facts.removeAll { $0.origin == .file && notLab.contains("\($0.key.rawValue)=\($0.value)") } }
        // A kit ID a file carries with source "session" is the identity GenACGT wrote, the folder's name when nothing better was
        // known: the lab's own kit ID in @RG SM takes its place (1 December 2026: "personu" stood above Dante's GFX0000001).
        return card.preferringLabKitID()
    }

    /// What the files say, without hand corrections (shown as the hint in each field).
    func foundCard(for session: WGSSession) -> KitCard {
        var card = (workspace?.sessionID == session.id ? workspace!.kitCard(stored: nil) : KitCard()).preferringLabKitID()
        if let workspace, workspace.sessionID == session.id {
            // Whose kit: the name around the kit ID in the Reads folder, its parent, or a file ("PersonA-GFX0000001").
            if let kit = session.kitID ?? card[.kitID], let reads = session.folders[.input]?.url {
                let names = [reads.lastPathComponent, reads.deletingLastPathComponent().lastPathComponent]
                    + workspace.inputs.flatMap(\.files).map(\.lastPathComponent)
                card.add(.person, KitCard.person(around: kit, in: names), source: "folder or file name around the kit ID")
            }
            let size = workspace.inputs.map(\.size).reduce(0, +)
            if size > 0 { card.add(.size, size.formatted(.byteCount(style: .file)), source: "input files") }
            if let lab = workspace.labBAM {
                // The reference the lab aligned to, told by its @SQ lines (`KnownReferences`), not the FASTA here that reads the
                // file: a larger analysis set reads a smaller one's files, so hs38DH here would have named a no-ALT lab file hs38DH.
                let known = lab.forensics.knownReference
                let reference = workspace.reference(matching: lab.forensics)?.fasta.lastPathComponent
                let build = lab.forensics.identity.isHg19 ? "hg19" : lab.forensics.identity.build?.rawValue ?? "unknown build"
                card.add(.reference, known ?? reference.map { "\(build) · \($0)" } ?? build, source: "@SQ")
            }
            if let coverage = workspace.latest(.bam37)?.coverage ?? workspace.latest(.bamLab)?.coverage {
                card.replace(.coverage, ArtifactNaming.coverageText(coverage), source: "measured (idxstats)")
            }
            // Haplogroups of the file the statistics show, once found.
            // A file that is gone (deleted, or freed by Optimize) leaves its results in the database.
            // The calls of the best file here, unless the kit's calls came from a better one (kept in the database).
            let haplo = StatsSource.forHaplogroups(workspace)
            let rank = haplo.map { HaploRank(of: $0) }
            let stored = storedHaploRank(session)
            let shownResults = haploStore.shown(workspace)
            let keepStored = stored != nil && session.kitCard != nil
                && (shownResults?.isKept == true || (rank.map { $0 < stored! && $0.file != stored!.file } ?? true))
            if keepStored, let kept = session.kitCard {
                for key in [KitCard.Key.yHaplogroup, .yChip, .mtHaplogroup, .mtChip, .haploBuild, .mtBuild, .haploFrom] {
                    if let fact = kept.fact(key) { card.facts.removeAll { $0.key == key }; card.facts.append(fact) }
                }
                // The mtDNA follows its own rule (the Y's file, else GRCh38) even while the Y stays with a better file that is gone.
                if !card.mtIsFromSplit, let mt = StatsSource.forMT(workspace), let found = haploStore.results[mt.id], found.mt != nil {
                    card.takeMT(found, file: mt.url.lastPathComponent, build: (found.genomeBuild ?? mt.build)?.short)
                }
            } else if let shown = shownResults {
                let name = shown.isKept ? "\(shown.file) (kept; the file is gone)" : shown.file
                // A mixed sample taken apart (its split kept with the file): the header shows its main person, man 1.
                // The split of the file the calls came from, else of the mixed lab file (a build made from mixed reads).
                // Each split read once: a database read and a decode, on every drawing of the header.
                let haploSplit = haplo.flatMap { personSplit(for: $0.url) }
                let splitFile = haploSplit != nil ? haplo?.url : mixedLabFile?.files[0]
                let split = haploSplit ?? splitFile.flatMap { personSplit(for: $0) }
                card.takeHaplogroups(shown.results, file: shown.file, name: name, build: shown.build, split: split,
                                     splitFile: splitFile?.lastPathComponent)
                // The mtDNA from its own file (`StatsSource.forMT`) when that is another than the Y's; a split sample's stays the split's.
                if split == nil, let mt = haploStore.shownMT(workspace), mt.file != shown.file {
                    card.takeMT(mt.results, file: mt.file, build: mt.build)
                }
                // The lab's original file (Original), or one GenACGT made or an earlier build of yours (Yours). A file that
                // is gone counts by its record: GenACGT made it when an artifact record names it, else it is the lab's.
                let input = workspace.inputs.first { $0.files.first?.lastPathComponent == shown.file }
                // A CRAM checked against the lab's BAM holds the lab's reads: Original, though GenACGT wrote it.
                let made = workspace.artifacts.first { !$0.isDeleted && $0.url.lastPathComponent == shown.file }
                let madeHere = made.map { !Pipelines.isLabCopy($0.url) } ?? false
                let yours = input.map { isPersonal($0, in: workspace, session: session) } ?? madeHere
                card.replace(.haploFrom, yours ? "Yours" : "Original", source: shown.file, origin: .haplogroup, file: shown.file)
            }
            if let vcf = StatsSource.genomeVCF(workspace), let sex = vcfSex(of: vcf.url) {
                card.add(.sex, sex, source: "X’s heterozygous SNPs in the lab’s VCF (\(vcf.url.lastPathComponent))")
            }
            // A chip test: what its raw data says (no reads, so no coverage or BAM statistics).
            if workspace.isChipSession, let chip = workspace.chip {
                let name = chip.file.url.lastPathComponent
                card.replace(.testType, "Microarray · \(chip.summary.snps.formatted()) SNPs", source: "\(chip.file.lab) raw data (\(name)): a chip test, not a genome")
                card.add(.lab, chip.file.lab, source: "chip raw data")
                // Genotek names its file by the kit ("ez1234_…"); MyHeritage, AncestryDNA, and 23andMe by themselves.
                if let stem = chip.file.url.deletingPathExtension().lastPathComponent.split(separator: "_").first,
                   !KitCard.isChipFileWord(String(stem)), String(stem).lowercased() != chip.file.lab.lowercased() {
                    card.add(.kitID, String(stem), source: "file name")
                }
                if let sex = chip.summary.sex { card.replace(.sex, sex.title, source: "chip: \(chip.summary.yCalled) of \(chip.summary.ySites) Y SNPs called, \(chip.summary.xHeterozygous) heterozygous X SNPs") }
                if let mt = chip.summary.mt {
                    card.replace(.mtHaplogroup, mt.haplogroup + (mt.quality >= 0.8 ? "" : "?"),
                                 source: String(format: "YFull MTree on %@ (chip, %d mtDNA variants): %.0f%% of the path’s read mutations carried", name, mt.variants, mt.quality * 100), origin: .chip, file: name)
                    card.replace(.haploBuild, chip.file.build ?? "GRCh37", source: "the chip's build", origin: .chip, file: name)
                }
                if let y = chip.summary.y {
                    card.replace(.yHaplogroup, y.branch + (y.isConfident ? "" : "?"), source: "\(y.treeVersion.isEmpty ? "ISOGG’s tree" : "YFull tree v" + y.treeVersion) on \(name)'s Y SNPs",
                                 origin: .chip, file: name, tree: y.treeVersion.isEmpty ? nil : y.treeVersion)
                    // A chip without mtDNA SNPs (MyHeritage's) still read its Y on its build.
                    card.add(.haploBuild, chip.file.build ?? "GRCh37", source: "the chip's build", origin: .chip)
                }
                // Read from the chip's own raw data: the lab's, unless marked as yours.
                if card[.mtHaplogroup] != nil || card[.yHaplogroup] != nil {
                    card.replace(.haploFrom, session.overrides["origin:" + name] == "personal" ? "Yours" : "Original", source: name)
                }
                card.replace(.size, InputScanner.size(chip.file.url).formatted(.byteCount(style: .file)), source: "chip raw data")
                card.replace(.health, ChipQuality.report(chip.summary, lab: chip.file.lab, isVCF: chip.file.isVCF).summary,
                             source: "Source Quality of the chip (\(name))")
            }
            // FTDNA's Big Y VCF with no BAM: a man's Y test, which the BED's size tells apart.
            if workspace.isBigYVCFSession, let vcf = workspace.bigYVCF {
                let mb = workspace.bigYRegionBases.map { String(format: "%.1f Mb", Double($0) / 1_000_000) }
                card.replace(.testType, BigYVCF.test(regionBases: workspace.bigYRegionBases),
                             source: "FTDNA’s Big Y VCF (\(vcf.lastPathComponent))" + (mb.map { ", regions.bed \($0) of Y read (Big Y-700 about 15 Mb, Big Y-500 about 10–12)" } ?? ""))
                card.add(.lab, "FTDNA", source: "its Big Y VCF (##source=aengine)")
                card.add(.sex, ChromosomalSex.male.title, source: "a Big Y: a test of the Y")
                card.replace(.size, InputScanner.size(vcf).formatted(.byteCount(style: .file)), source: "Big Y VCF")
            }
            // What kind of test: a genome when the lab sent reads.
            if !workspace.inputs.isEmpty {
                let measured = workspace.alignedInputs.compactMap { statsStore.stats[$0.files[0].path] }
                // A whole genome of the kit's own (the CRAM that replaced the lab's BAM, a build from the lab's reads) makes
                // it a genome, though the lab's file left here is a Y and MT cut (PersonA-NG00000003: Nebula 35x).
                let ownGenome = StatsSource.all(workspace).contains { !$0.isPartBuild && statsStore.stats[$0.id]?.coversGenome == true }
                let yOnly = workspace.fastqInputs.isEmpty && !ownGenome && !measured.isEmpty
                    && measured.allSatisfy { !$0.coversGenome && ($0.isYMTCut || ($0.yDepth ?? 0) > 1) }
                if yOnly {
                    // Y only: FTDNA's Big Y (Y-700 reads 150 bp, the older Y-500 100 bp), else a Y and MT cut of a genome.
                    let names = workspace.inputs.flatMap(\.files).map { $0.lastPathComponent.lowercased() }
                    let ftdna = (card[.lab] ?? "").lowercased().contains("ftdna") || (card[.lab] ?? "").lowercased().contains("family")
                        || names.contains { $0.contains("bigy") || $0.contains("big_y") || $0.contains("big-y") }
                    if ftdna {
                        let length = measured.compactMap { $0.sample?.meanReadLength }.max() ?? 150
                        card.replace(.testType, length >= 130 ? "Big Y-700" : "Big Y-500", source: String(format: "a Y-only BAM from FTDNA, reads %.0f bp", length))
                    } else {
                        card.replace(.testType, "Y and MT cut", source: "a BAM of Y (and MT) only, cut from a genome")
                    }
                    // A cut tells no genome coverage (the 0.0x a record's idxstats gave), so no low pass either.
                    card.facts.removeAll { $0.key == .coverage }
                } else {
                    // What the test is; what is wrong with the sample (mixed) is Health's.
                    // A Y capture (Genopoisk's Strelka) reads Y many times deeper than the rest: a Y test, not a low-pass genome.
                    if !card.isCapture, let genome = measured.first(where: \.coversGenome), let y = genome.yDepth,
                       let depth = genome.meanDepth, depth > 0, y / depth >= KitCard.yCaptureRatio {
                        // A kit whose ID tells no lab (Strelka00) still says Strelka in its library (@RG LB): that is Genopoisk's.
                        if card[.lab] == nil, let lab = LabCatalog.shared.lab(forYCaptureLibrary: card[.library]) {
                            card.add(.lab, lab, source: "the library name in @RG LB (\(card[.library] ?? ""))")
                        }
                        card.replace(.testType, KitCard.yCaptureTest(lab: card[.lab]),
                                     source: String(format: "chrY read at %.1fx against %.1fx over the genome: a library enriched for the Y", y, depth))
                    } else if !card.isCapture {
                        card.replace(.testType, "Whole genome", source: "the lab's reads (FASTQ, BAM, or CRAM)")
                    }
                }
            }
            // Statistics of the session's files: the lab's file first, then GenACGT's builds.
            // A build of part of the reads (T2T-hg, a Y and MT cut) gives Y depth only when nothing else does.
            let sources = StatsSource.all(workspace)
            let all = (sources.filter { !$0.isPartBuild } + sources.filter(\.isPartBuild)).compactMap { statsStore.stats[$0.id] }
            let whole = sources.filter { !$0.isPartBuild }.compactMap { statsStore.stats[$0.id] }
            // A Y and MT cut (for YFull) gives Y depth only: genome coverage and sex need a whole-genome file.
            if let y = whole.first(where: \.coversGenome)?.yDepth ?? all.first?.yDepth {
                card.replace(.yCoverage, String(format: "%.1fx", y), source: "statistics (chrY)")
            }
            // A cut without the autosomes has nothing to compare Y with, but Y read at 1x or more is male for sure
            // (a female's Y holds only stray reads from X-like stretches, far below 1x). A thin Y says nothing.
            if !whole.contains(where: \.coversGenome), let y = all.first?.yDepth, y >= 1 {
                card.add(.sex, ChromosomalSex.male.title, source: String(format: "chrY read at %.1fx in a Y and MT cut", y))
            }
            // A thinner Y still makes a man when it holds a Y lineage: a confident call with many derived markers
            // on its path. A woman's stray Y reads give a few that disagree.
            if !whole.contains(where: \.coversGenome), all.contains(where: \.isYMTCut),
               let y = shownResults?.results.yfull, y.isConfident, let derived = y.pathDerived, derived >= KitCard.cutMaleDerivedMarkers {
                card.add(.sex, ChromosomalSex.male.title,
                         source: "a Y lineage in a Y and MT cut: \(derived) derived Y markers down to \(y.branch)", origin: .haplogroup)
            }
            let measured = whole.filter(\.coversGenome)
            if let stats = measured.first(where: \.isFull) ?? measured.first {
                if let depth = stats.meanDepth {
                    // A full measurement beats everything; quick statistics beat the FASTQ estimate.
                    if stats.isFull || workspace.latest(.bam37)?.coverage == nil && workspace.latest(.bamLab)?.coverage == nil {
                        card.replace(.coverage, String(format: "%.1fx", depth), source: stats.isFull ? "Full Statistics (samtools coverage)" : "statistics (idxstats and read length)")
                    }
                }
                if let y = stats.yDepth {
                    card.replace(.yCoverage, String(format: "%.1fx", y), source: stats.isFull ? "Full Statistics (samtools coverage, chrY)" : "statistics (chrY reads × read length)")
                }
                if let sex = stats.sex {
                    card.add(.sex, sex.sex.title, source: stats.cutOut.contains("Y")
                        ? String(format: "statistics: X at %.2f of autosome depth (Y cut out, so X alone)", sex.xRatio)
                        : String(format: "statistics: Y at %.2f, X at %.2f of autosome depth", sex.yRatio, sex.xRatio))
                }
                if !stats.cutOut.isEmpty {
                    card.replace(.cutOut, KitCard.cutOutText(stats.cutOut), source: "statistics: no read on \(KitCard.cutOutText(stats.cutOut)) in the genome")
                }
            }
            // Source Health in one line, kept with the card so it outlives the files. A sample marked mixed (by the
            // check or by hand) is unusable whatever its numbers say.
            if let lab = StatsSource.all(workspace).first, let stats = statsStore.stats[lab.id] {
                if stats.coversGenome {
                    let md5 = workspace.labBAM.flatMap { checksums.result($0.input.files[0], in: session)?.matches }
                    card.replace(.health, KitQuality.report(stats, md5Matches: md5, build: lab.build, file: workspace.fileStatus(lab.url)).summary,
                                 source: "Source Quality of \(lab.url.lastPathComponent)" + (stats.isFull ? "" : " (a read sample; the whole file next)"))
                } else if let y = stats.yDepth {
                    card.replace(.health, KitQuality.yOnlySummary(y, read: KitQuality.yRead(stats, build: lab.build)),
                                 source: "a Y-only file: \(lab.url.lastPathComponent)")
                }
            }
            if let mixed = mixedLabFile {
                card.replace(.health, "Unusable · more than one person’s DNA", source: "the mixed-sample check of \(mixed.files[0].lastPathComponent)")
            }
        }
        if let stored = session.kitCard {
            var kept = stored
            kept.facts.removeAll { $0.origin == .typed || $0.origin == .session }
            // While the session's own lab files are here, what headers and statistics say comes from them alone: a kept
            // fact of a file that has left (another kit's CRAM downloaded into a subfolder of PersonE's Source gave it
            // MyHeritage's kit ID, Ultima, and 2.0x) goes. Haplogroups and what was typed stay.
            if let workspace, workspace.sessionID == session.id, !workspace.alignedInputs.isEmpty {
                kept.facts.removeAll { KitCard.isFromFiles($0) }
            }
            // What the files say now comes first; the card in the database fills in the rest, so whatever the session
            // has shown (haplogroups, coverage, Y coverage) stays when the files go to cold storage.
            card.merge(kept)
        }
        // Under 5x a genome is a low-pass one (MyHeritage's, 2x on Ultima); its T2T for YFull is the whole genome
        // (`yfullFromWholeGenome`). Asked after the merge: a coverage only the stored card knows (counted once from the FASTQ
        // files) made the same kit lpWGS on one opening and WGS on the next (23 December 2026).
        if let test = card.fact(.testType), test.value == "Whole genome", test.origin != .typed,
           let coverage = card.coverage, coverage < KitCard.lowPassCoverage {
            card.replace(.testType, KitCard.lowPassTest, source: String(format: "the lab's reads at %.1fx, under %.0fx", coverage, KitCard.lowPassCoverage))
        }
        // A woman has no Y: reads on it are mismapped, and a haplogroup read from them (P-M1254? from one marker) is noise.
        if card.isFemale {
            card.facts.removeAll { [.yHaplogroup, .yChip, .yCoverage].contains($0.key) }
        }
        // The lab cut Y or MT out of the genome: a haplogroup read from it is no call (an empty mitochondrion reads as
        // rCRS, H2a2a1), and with no Y the sex is unknown.
        if card.yIsCutOut { card.facts.removeAll { [.yHaplogroup, .yChip, .yCoverage].contains($0.key) } }
        if card.mtIsCutOut { card.facts.removeAll { [.mtHaplogroup, .mtChip].contains($0.key) } }
        if card.yIsCutOut, card.mtIsCutOut { card.facts.removeAll { [.haploBuild, .haploFrom].contains($0.key) } }
        return card
    }

    /// Corrects one fact by hand (nil or empty: back to what the files say). Lab and Kit ID rename the files.
    func setFact(_ key: KitCard.Key, _ value: String?, for id: UUID) {
        let clean = value.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) }
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        note(.edit, clean.map { "\(key.title): \($0)" } ?? "\(key.title) back to what the files say", session: id)
        switch key {
        case .lab: setKit(lab: clean, kitID: session.kitID, for: id)
        case .kitID: setKit(lab: session.lab, kitID: clean, for: id)
        default:
            perform {
                try vault.setOverride(id, key: key.rawValue, value: clean)
                sessions = try vault.allSessions()
            }
            if key == .person { people.compare(id, model: self) }
        }
    }

    /// The name GenACGT gives a session: its Source folder's name (the folder above when that one is a generic "reads",
    /// "fastq", "bam", …), else lab and kit ID ("Dante GFX0000001"), else nil (it keeps "New Session").
    func automaticName(for session: WGSSession, card: KitCard) -> String? {
        if let folder = session.folders[.input]?.url {
            let generic: Set<String> = ["reads", "fastq", "bam", "cram", "data", "raw", "raw data", "source", "files", "kit"]
            let named = generic.contains(folder.lastPathComponent.lowercased()) ? folder.deletingLastPathComponent() : folder
            let name = SessionNaming.clean(named.lastPathComponent)
            if name != SessionNaming.base, !name.isEmpty { return name }
        }
        let name = [card.knownLab, card[.kitID]].compactMap { $0 }.joined(separator: " ")
        return name.isEmpty ? nil : name
    }

    /// A name GenACGT gave: never one the person typed (name.typed), else the default, the folder's, or one made only of
    /// the kit's lab, kit ID, and sample name, by any card it had ("Biocampus 123456", "Dante WGSE", "MyHeritage").
    func isNamedByGenACGT(_ session: WGSSession, cards: [KitCard]) -> Bool {
        guard session.overrides[Self.typedNameKey] == nil else { return false }
        if session.name.hasPrefix(SessionNaming.base) { return true }
        if let folder = session.folders[.input]?.url, session.name == SessionNaming.clean(folder.lastPathComponent)
            || session.name == SessionNaming.clean(folder.deletingLastPathComponent().lastPathComponent) { return true }
        let words = Set(cards.flatMap { card in [card[.lab], card[.kitID], card[.sample]].compactMap { $0?.lowercased() } } + ["lab", "wgse"])
        let name = session.name.lowercased().split(separator: " ").map(String.init)
        return !name.isEmpty && name.allSatisfy(words.contains)
    }

    /// Once per database: sessions GenACGT named before take their Source folder's name; names the person typed stay.
    func nameSessionsByFolder() {
        let key = "sessions.namedByFolder." + vault.url.path
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        for session in sessions where isNamedByGenACGT(session, cards: [session.kitCard].compactMap { $0 }) {
            if let name = automaticName(for: session, card: session.kitCard ?? KitCard()), name != session.name { rename(session.id, to: name) }
        }
        UserDefaults.standard.set(true, forKey: key)
    }

    /// Keeps the newest card in the database, so the facts outlive the input files,
    /// and names a session that still has its default name after its kit.
    /// Once per database: a card stored before a sample name was told apart from a kit ID ("WGSE"), or with the
    /// placeholder lab "Lab", loses that copy.
    /// Later cards are never filtered: they come from the files.
    func dropPlaceholderKitIDs() {
        // Per database: a self-test or snapshot store (APP_STORE) must not mark the real one as done.
        let key = "kitCard.placeholdersDropped.v5." + vault.url.path
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        for session in sessions {
            guard var card = session.kitCard, card.facts.contains(where: KitCard.isPlaceholder) else { continue }
            let named = [card[.lab], card[.kitID]].compactMap { $0 }.joined(separator: " ")
            card.facts.removeAll(where: KitCard.isPlaceholder)
            try? vault.setKitCard(session.id, card)
            // Named by GenACGT after the placeholder ("MyHeritage MyHeritage"): named again from what is left.
            let now = [card.knownLab, card[.kitID]].compactMap { $0 }.joined(separator: " ")
            if session.name == named, !now.isEmpty, now != named { try? vault.rename(session.id, to: now) }
        }
        UserDefaults.standard.set(true, forKey: key)
        reload()
    }

    func storeKitCard(for session: WGSSession) {
        // Several people's kits loose in Source: their facts mixed are nobody's card.
        if let workspace, workspace.sessionID == session.id, !workspace.looseKits.isEmpty { return }
        let card = kitCard(for: session)
        let old = session.kitCard
        // Named after its Source folder ("123456-kit", "PersonM-GFX0000002") unless the person named it.
        if isNamedByGenACGT(session, cards: [old, card].compactMap { $0 }), let name = automaticName(for: session, card: card), name != session.name {
            rename(session.id, to: name)
        }
        // The file the calls now come from, when it is at least as good as the one before: it becomes the kit's source.
        if let workspace, workspace.sessionID == session.id, let haplo = StatsSource.forHaplogroups(workspace),
           haploStore.results[haplo.id] != nil {
            let rank = HaploRank(of: haplo)
            if storedHaploRank(session).map({ !(rank < $0) || $0.file == rank.file }) ?? true, storedHaploRank(session) != rank {
                keepHaploRank(rank, for: session.id)
            }
        }
        guard !card.facts.isEmpty, card != session.kitCard else { return }
        try? vault.setKitCard(session.id, card)
        if let index = sessions.firstIndex(where: { $0.id == session.id }) { sessions[index].kitCard = card }
        // A kit ID shorter than the lab's own number (Biocampus's 123456 in 000001234560) keeps the lab's as Sample in the card.
    }

    /// Saves Lab and Kit ID and renames every file GenACGT made for the session.
    func setKit(lab: String?, kitID: String?, for id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        let old = kit(for: session)
        var changed = session
        changed.lab = lab.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        changed.kitID = kitID.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let new = kit(for: changed)
        if old.prefix != new.prefix, runs.isRunning(session: id) {
            errorMessage = "A run is writing this session’s files. Change Lab or Kit ID when it has finished."
            return
        }
        perform {
            try vault.setKit(id, lab: changed.lab, kitID: changed.kitID)
            do {
                try renameFiles(of: id, to: new)
            } catch {
                try vault.setKit(id, lab: session.lab, kitID: session.kitID)
                throw error
            }
            sessions = try vault.allSessions()
        }
        // A session GenACGT named takes its Source folder's name (lab and kit when it has no folder); a typed name stays.
        if let current = sessions.first(where: { $0.id == id }), session.name == Self.sessionName(old) || isNamedByGenACGT(current, cards: [current.kitCard].compactMap { $0 }),
           let name = automaticName(for: current, card: kitCard(for: current)), name != current.name {
            rename(id, to: name)
        }
        refreshWorkspace()
    }

    /// "Nebula NG00000001"; the placeholder lab "Lab" is left out.
    static func sessionName(_ kit: KitIdentity) -> String {
        [kit.lab == KitCard.placeholderLab ? nil : kit.lab, kit.kitID].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Brings every file GenACGT made for the session to [Lab]_[KitID]_…, whatever name it was made
    /// with. Runs when a session opens, so files made before Lab or Kit ID were set follow too.
    /// Files GenACGT made that sit outside their place (an older Results layout, a Results folder changed in Settings) move to
    /// the kit's Results/<FASTQ, BAM, CRAM, Microarray, YFull>, with their index and companions. Only on the same disk, where a
    /// move is a rename and takes no time; files on another disk stay where they are. Never while the session runs.
}
