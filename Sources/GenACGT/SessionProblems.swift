import GenACGTKit
import SwiftUI

/// What stands in the open session's way, said plainly, each with the fix GenACGT can make and a "Not Now": the person
/// decides. A fix that changes what the files can be read with (a reference) analyses the kit again when it is done.
struct SessionProblem: Identifiable {
    struct Fix {
        var title: String
        var help: String
        /// Works while a run goes on: it touches no file.
        var anytime = false
        var run: () -> Void
    }

    var id: String
    var title: String
    var detail: String
    var fix: Fix?
    /// The genome this problem waits for: while it comes, the row shows its progress in place of the fix.
    var download: ReferenceDownload? = nil
    /// A question, not a problem: whose kit it is. No warning sign.
    var asks = false
    /// The button that leaves it as it is.
    var no = "Not Now"
}

extension AppModel {
    static func dismissedKey(_ id: String) -> String { "problem.dismissed." + id }

    /// The problems' first rows: a file whose chromosomes are named unlike its reference's (a CRAM can't be read, a BAM's
    /// regions miss), with the paths of those files. The Reference notice asks this alone, since it reads no database.
    func namingProblems(_ workspace: SessionWorkspace) -> (problems: [SessionProblem], files: Set<String>) {
        var found: [SessionProblem] = []
        var namingFiles = Set<String>()
        for input in workspace.alignedInputs {
            guard let forensics = workspace.bamForensics(input), [.ucsc, .ensembl].contains(forensics.identity.naming) else { continue }
            let file = input.files[0]
            // A BAM that can't be read by region (not sorted) needs no genome to be of use: its sorting is Source Quality's.
            if !file.isCRAM, !workspace.readsByRegion(file) { continue }
            let wanted = forensics.identity.naming
            let matched = workspace.reference(matching: forensics)
            guard matched?.identity?.naming != wanted else { continue }
            let sameBuild = workspace.references.filter { $0.assembly == forensics.identity.build }
            guard sameBuild.allSatisfy({ $0.identity?.naming != wanted }) else { continue }
            namingFiles.insert(file.path)
            let other = sameBuild.first { $0.compression == .none && [.ucsc, .ensembl].contains($0.identity?.naming ?? .unknown) }
            let build = forensics.identity.build?.short ?? "matching"
            if let other {
                let size = InputScanner.size(other.fasta).formatted(.byteCount(style: .file))
                let output = other.fasta.deletingPathExtension().lastPathComponent + (wanted == .ucsc ? ".chr.fa" : ".ensembl.fa")
                found.append(SessionProblem(
                    id: "naming|" + file.lastPathComponent,
                    title: "\(file.lastPathComponent) names its chromosomes \(wanted.example), the \(build) reference \(other.fasta.lastPathComponent) names them \(other.identity?.naming.example ?? "otherwise")",
                    detail: "The sequence is the same, but samtools reads a CRAM only with the same names: its statistics, haplogroups, and exports can’t be read. GenACGT can make a copy of the reference with \(wanted.example) names next to it (\(output), \(size)); then the kit is analysed again.",
                    fix: .init(title: "Make \(output)", help: "A run in the Run window: copies \(other.fasta.lastPathComponent) with \(wanted.example) names and indexes it (a few minutes, \(size) on disk)") { [weak self] in
                        self?.makeRenamedReference(other, naming: wanted)
                    }))
            } else {
                let entry = forensics.identity.build.flatMap { referenceDownload(for: $0, chrNames: wanted == .ucsc) }
                found.append(SessionProblem(
                    id: "naming|" + file.lastPathComponent,
                    title: sameBuild.isEmpty ? "\(file.lastPathComponent) needs the \(build) reference"
                        : "No \(build) reference with \(wanted.example) names for \(file.lastPathComponent)",
                    detail: "The file names its chromosomes \(wanted.example); no reference in the Reference Genome folder does, and none can be copied with those names (an uncompressed FASTA of the same build is needed).",
                    fix: .init(title: "Download Reference", help: "Downloads the reference this file needs (from the Trash when it is there, else GenACGT's mirror) and shows it in Settings › Genomes") { [weak self] in
                        guard let self else { return }
                        // The catalog's genome for this file's build and naming (GRCh37 by its own list, hg19 for chr names).
                        if let build = forensics.identity.build, let entry = self.referenceDownload(for: build, chrNames: wanted == .ucsc) {
                            self.offerDownload(entry, ready: { true }, startNow: true)
                        } else {
                            self.showSettings(.genomes)
                        }
                    }, download: entry))
            }
        }
        return (found, namingFiles)
    }

    /// The problems of the open session, from what it already knows (no file is read here: a view asks).
    func problems(_ workspace: SessionWorkspace, session: WGSSession) -> [SessionProblem] {
        let naming = namingProblems(workspace)
        var found = naming.problems
        let namingFiles = naming.files
        // A CRAM that needs its reference, not found in the Reference Genome folder: the fix opens that window with the
        // reference this CRAM was made on ticked. A CRAM with its reference embedded is never here (`waitsForReference`).
        for source in alignedSources(workspace, session: session) where source.waitsForReference && !namingFiles.contains(source.url.path)
            && session.overrides[Self.releasedKey(source.url)] == nil {
            let name = source.url.lastPathComponent
            let need = source.forensics.map { ReferenceNeed($0) }
            let entry = need?.known?.download
            let made = need.map { "It was made on \($0.described)." } ?? "Its header could not be read, so its reference is not known."
            found.append(SessionProblem(
                id: "cram-reference|" + name,
                title: need?.known.map { "\(name) needs \($0.title)" } ?? "\(name) needs a reference GenACGT doesn’t know",
                detail: "A CRAM is read with the reference it was made on, and samtools cannot decode its bases without it. \(made)"
                    + (entry == nil ? " Put that FASTA in the Reference Genome folder, then GenACGT reads the CRAM." : ""),
                fix: .init(title: entry.map { "Download \($0.build.short) Reference" } ?? "Open References…",
                           help: entry == nil ? "Opens Settings › Genomes" : "Downloads the reference this CRAM needs (from the Trash when it is there, else GenACGT's mirror)") { [weak self] in
                    guard let self else { return }
                    if let entry {
                        self.offerDownload(entry, ready: { true }, startNow: true)
                    } else {
                        self.showSettings(.genomes)
                    }
                }, download: entry))
        }
        // A statistics read that failed for another reason.
        for source in StatsSource.all(workspace) where !namingFiles.contains(source.url.path) {
            guard let error = statsStore.errors[source.id] else { continue }
            found.append(SessionProblem(
                id: "stats|" + source.url.lastPathComponent, title: "Statistics of \(source.url.lastPathComponent) were not read",
                detail: error.split(separator: "\n").prefix(2).joined(separator: " "),
                fix: .init(title: "Measure Again", help: "Read the file's statistics once more (Control-Option-Command-S)") { [weak self] in
                    guard let self else { return }
                    statsStore.clearErrors(); statsStore.remeasure(source, model: self)
                }))
        }
        // A haplogroup search that failed for another reason.
        if let haplo = StatsSource.forHaplogroups(workspace), !namingFiles.contains(haplo.url.path) {
            for kind in [HaploStore.Kind.y, .mt] {
                guard let error = haploStore.error(kind, haplo) else { continue }
                // A file with too few mitochondrial reads to call (a Y capture): the header says None, nothing to fix.
                if kind == .mt, HaploRank.holdsMitochondrion(haplo.url) == false { continue }
                let name = kind == .y ? "Y haplogroup" : "mtDNA haplogroup"
                found.append(SessionProblem(
                    id: "haplo-\(kind == .y ? "y" : "mt")|" + haplo.url.lastPathComponent, title: "The \(name) of \(haplo.url.lastPathComponent) was not found",
                    detail: error, fix: .init(title: "Find Again", help: "Search the \(name) once more") { [weak self] in
                        self?.haploStore.clearErrors(); self?.findHaplogroup(kind)
                    }))
            }
        }
        // The same with no file here, from what the database kept.
        if StatsSource.forHaplogroups(workspace) == nil {
            for kind in [HaploStore.Kind.y, .mt] {
                guard let error = haploStore.error(kind, id: HaploStore.keptID(workspace.sessionID)) else { continue }
                let name = kind == .y ? "Y haplogroup" : "mtDNA haplogroup"
                found.append(SessionProblem(
                    id: "haplo-\(kind == .y ? "y" : "mt")|kept", title: "The \(name) was not found from the reads kept in the database",
                    detail: error, fix: .init(title: "Find Again", help: "Search the \(name) once more") { [weak self] in
                        self?.haploStore.clearErrors(); self?.findHaplogroup(kind)
                    }))
            }
        }
        // The X and Y counts sit between a man's and a woman's, and no sex is typed: the Y is not searched by itself, since a
        // Y read from a woman's mismapped reads would be placed as a man's. Said here, where the person can decide (the journal
        // said it once and nowhere else until 20 November 2026).
        if let plan = firstAnalysisPlan(workspace), plan.sexUnclear, let haplo = plan.haplo,
           haploStore.results[haplo.id]?.yfull == nil, !haploStore.isRunning(.y, haplo) {
            let name = haplo.url.lastPathComponent
            found.append(SessionProblem(
                id: "sex-unclear|" + name,
                title: "The reads don’t tell whether \(name) is a man’s or a woman’s",
                detail: "Its X and Y reads sit between a man’s and a woman’s (a weak Y, an X above one copy), so GenACGT doesn’t search the Y by itself: a Y read from a woman’s mismapped reads would be placed as a man’s. Type the sex in the header, or find the Y haplogroup anyway.",
                fix: .init(title: "Find Y Anyway", help: "Search the Y haplogroup of \(name) (Option-Command-G)") { [weak self] in
                    self?.findHaplogroup(.y)
                }))
        }
        // A 23andMe or GEDmatch file made before 22 November 2026: where an indel starts at a chip's SNP, the SNP read "--".
        if !workspace.olderChipExports.isEmpty, !workspace.isChipSession {
            let names = workspace.olderChipExports.map(\.lastPathComponent)
            found.append(SessionProblem(
                id: "older-chip-export|" + names.sorted().joined(separator: ","),
                title: names.count == 1 ? "\(names[0]) misses some SNPs it could have" : "\(names.count) microarray files miss some SNPs they could have",
                detail: "Made before 22 November 2026, when an insertion or deletion starting at a chip’s SNP hid it: about 0.2% of the SNPs (some 1,200) read -- though the reads called them (on HG002’s chromosome 20, 27 of 14,774). Exporting again writes \(names.count == 1 ? "it" : "them") with those SNPs\(names.count == 1 ? "" : ": " + names.formatted(.list(type: .and)))). The rest of the file is the same.",
                fix: .init(title: "Export Again…", help: "Opens Export (Make › Microarray…): tick 23andMe v5 or GEDmatch and export") { [weak self] in
                    self?.openMake(.export)
                }))
        }
        // A lab BAM whose CRAM was checked against it, read by read: the two are the same reads, so the BAM can go.
        for input in workspace.alignedInputs where input.files[0].pathExtension.lowercased() == "bam" {
            let bam = input.files[0]
            // The CRAM may have been renamed since (a new session name): its record knows where it is now. It must still be
            // the file that was checked (an archive run started again writes it anew).
            let record = workspace.artifacts.first { $0.stage == .cram && !$0.isDeleted && Pipelines.isLabCopy($0.url) }
            guard let check = Pipelines.CRAMCheck.current(for: bam, at: record?.url) else { continue }
            let cram = record?.url ?? URL(fileURLWithPath: check.cram)
            guard FileManager.default.fileExists(atPath: cram.path), Pipelines.isLabCopy(cram) else { continue }
            let files = [bam] + AlignmentFileStatus.indexes(beside: bam)
            let bytes = files.map(InputScanner.size).reduce(0, +)
            let size = bytes.formatted(.byteCount(style: .file)), cramSize = InputScanner.size(cram).formatted(.byteCount(style: .file))
            found.append(SessionProblem(
                id: "cram-copy|" + bam.lastPathComponent,
                title: "\(bam.lastPathComponent) and \(cram.lastPathComponent) are the same file",
                detail: "The CRAM (\(cramSize)) holds every read of the BAM: GenACGT compared them read by read and their counts, and it counts as the lab’s original now. The BAM and its index (\(size)) can go to the Trash, and the CRAM takes the BAM’s place in Source as the lab’s original; Finder can put the BAM back until the Trash is emptied.",
                fix: .init(title: "Move BAM to Trash", help: "Move \(files.map(\.lastPathComponent).joined(separator: " and ")) to the Trash, freeing \(size)") { [weak self] in
                    guard let self else { return }
                    var failed: [String] = []
                    for file in files {
                        do { try FileManager.default.trashItem(at: file, resultingItemURL: nil) } catch { failed.append(file.lastPathComponent) }
                    }
                    guard failed.isEmpty else {
                        errorMessage = "GenACGT couldn’t move \(failed.formatted(.list(type: .and))) to the Trash."
                        return
                    }
                    updateSourceList(session.id, removing: files)
                    note(.storage, "Moved to the Trash: \(bam.lastPathComponent)", "Its CRAM \(cram.lastPathComponent) holds the same reads, checked read by read; \(size) freed once the Trash is emptied.", session: session.id)
                    moveLabCopyIntoSource(cram, record: record, source: bam.deletingLastPathComponent(), session: session.id)
                }))
        }
        // A BAM GenACGT made, and a CRAM checked against it: the same genome twice. The BAM can go, and the CRAM takes its place.
        for artifact in workspace.artifacts where !artifact.isDeleted && [.bam37, .bamT2T].contains(artifact.stage) && !AssemblyPart.isPart(artifact.assembly) {
            let bam = artifact.url
            guard FileManager.default.fileExists(atPath: bam.path), let check = Pipelines.CRAMCheck.current(for: bam) else { continue }
            let cram = URL(fileURLWithPath: check.cram)
            let size = InputScanner.size(bam).formatted(.byteCount(style: .file))
            found.append(SessionProblem(
                id: "bam-and-cram|" + bam.lastPathComponent,
                title: "\(bam.lastPathComponent) and its CRAM hold the same genome",
                detail: "\(cram.lastPathComponent) was compared with the BAM read by read. The BAM (\(size)) can go to the Trash and the CRAM take its place in Source; the BAM’s results (statistics, haplogroups, health) go with it. Finder can put the BAM back until the Trash is emptied.",
                fix: .init(title: "Replace BAM with CRAM", help: "Move \(bam.lastPathComponent) and its index to the Trash, the CRAM into Source, and keep the BAM’s results") { [weak self] in
                    self?.replaceWithCRAM(bam: bam, session: session.id)
                }))
        }
        // No lab file in Source any more, but a checked copy of it in Results (its BAM went to the Trash): it is the kit's
        // original, so it belongs in Source.
        if workspace.alignedInputs.isEmpty, let source = session.folders[.input]?.url,
           let record = workspace.artifacts.first(where: { $0.stage == .cram && !$0.isDeleted && Pipelines.isLabCopy($0.url) }),
           FileManager.default.fileExists(atPath: record.path) {
            let cram = record.url
            found.append(SessionProblem(
                id: "cram-into-source|" + cram.lastPathComponent,
                title: "Source is empty: \(cram.lastPathComponent) is the kit’s original now",
                detail: "The lab’s BAM is gone, and this CRAM holds every one of its reads (checked read by read). Move it into Source, where the lab’s file was, so the kit reads from it.",
                fix: .init(title: "Move CRAM into Source", help: "Move \(cram.lastPathComponent) and its index into \(source.lastPathComponent)") { [weak self] in
                    self?.moveLabCopyIntoSource(cram, record: record, source: source, session: session.id)
                }))
        }
        // The lab's files put into one of the kit's own GenACGT folders (dragged there in the Finder): GenACGT never reads
        // its folders as Source, so they belong back in Source, not Source moved into a folder of builds.
        if let moved = relocations[session.id], let old = session.folders[.input]?.url, Self.isOwnResultsFolder(moved, of: old) {
            found.insert(SessionProblem(
                id: "strayed|" + moved.path,
                title: "The lab’s files are in \(moved.lastPathComponent)",
                detail: "That folder holds what GenACGT made, and it is never read as the lab’s files, so the kit can’t see them. Move them back into Source \(old.lastPathComponent), where they were, and the kit reads them again.",
                fix: .init(title: "Move Back into Source", help: "Move the lab’s files and their indexes from \(moved.lastPathComponent) into \(old.lastPathComponent)") { [weak self] in
                    self?.moveLabFilesBack(from: moved, into: old, session: session.id)
                }), at: 0)
        } else
        // The Source folder is gone, and the kit's files turned up elsewhere (moved to another disk).
        if let moved = relocations[session.id], let old = session.folders[.input]?.url {
            found.insert(SessionProblem(
                id: "moved|" + moved.path,
                title: "The kit’s files are in \(moved.path)",
                detail: "They are no longer in its Source folder \(old.path); the same files (names and sizes) are there. Use that folder, and the kit's statistics and haplogroups are read from it again.",
                fix: .init(title: "Use This Folder", help: "Source becomes \(moved.path)") { [weak self] in
                    guard let self else { return }
                    note(.moved, "Source moved", "From \(old.path) to \(moved.path)", session: session.id)
                    relocations[session.id] = nil
                    setFolder(moved, role: .input, for: session.id)
                }), at: 0)
        }
        // A GRCh38 build already asked for and waiting for its genome or index: the banners say so in place of their button
        // (13 December 2026, #10: the button stayed as if the click had done nothing).
        let waiting = UserDefaults.standard.dictionary(forKey: Self.waitingBuildKey) as? [String: String]
        let waitsForGRCh38 = waiting?["session"] == session.id.uuidString && waiting?["target"] == "grch38"
        // Health reports read GRCh37 or GRCh38 only: a kit whose genome is on T2T alone needs a GRCh38 build first.
        if HealthModule.isOn, let file = healthNeedsBuild(workspace, session: session) {
            let build = healthSource(workspace)?.build?.short ?? "another build"
            found.append(SessionProblem(
                id: "health-build|" + file.lastPathComponent,
                title: "Health reports need a GRCh38 build: \(file.lastPathComponent) is on \(build)",
                detail: "ClinVar, which the known disease variants come from, gives positions on GRCh37 and GRCh38 only. GenACGT can build a GRCh38 BAM from the lab’s reads with \(engine(for: .grch38).title)\(wholeGenomeTime(.grch38).map { " (\($0) on this Mac)" } ?? ""); the Health Report then reads the known disease variants from it." + (waitsForGRCh38 ? " The build is asked for: it starts once GRCh38 and its index are here." : ""),
                fix: waitsForGRCh38 ? nil : .init(title: healthBuildTitle(), help: "A run in the Run window: the whole genome on GRCh38 (Option-Command-8)") { [weak self] in
                    self?.buildWholeGenome(.grch38)
                }, download: referenceDownload(for: .grch38)))
        }
        // A lab's genome on GRCh37 with no GRCh38 file yet: GRCh38 is the main build (health report, microarray files, the
        // CRAM kept for storage), so GenACGT suggests it once; GRCh37 is still read as it is.
        if !workspace.isChipSession, let source = healthSource(workspace), !source.isChip, source.build == .grch37,
           !alignedSources(workspace, session: session).contains(where: { $0.forensics?.identity.build == .grch38 || $0.assembly == GenomeBuild.grch38.rawValue }),
           buildInputs(workspace, session: session).contains(where: { !$0.isCandidates }) {
            found.append(SessionProblem(
                id: "prefer-grch38|" + source.url.lastPathComponent,
                title: "GRCh38 is the better build for this kit: \(source.url.lastPathComponent) is on GRCh37",
                detail: "GenACGT reads GRCh37 as it is, but GRCh38 is its main build: the health report, the microarray files, and the CRAM kept for storage are made from it. GenACGT can make FASTQ from the lab’s file and build GRCh38 with \(engine(for: .grch38).title)\(wholeGenomeTime(.grch38).map { " (\($0) on this Mac)" } ?? ""). The lab’s file stays as it is." + (waitsForGRCh38 ? " The build is asked for: it starts once GRCh38 and its index are here." : ""),
                fix: waitsForGRCh38 ? nil : .init(title: healthBuildTitle(), help: "A run in the Run window: the whole genome on GRCh38 (Option-Command-8)") { [weak self] in
                    self?.buildWholeGenome(.grch38)
                }, download: referenceDownload(for: .grch38)))
        }
        // The lab's reads still in their ZIP (FTDNA's Big Y BAM, Dante's FASTQ): nothing can be read until they are unpacked.
        if workspace.inputs.isEmpty {
            for (zip, archive) in workspace.packedReads.sorted(by: { $0.key.path < $1.key.path }) {
                let name = zip.lastPathComponent
                let busy = unpacking.contains(zip.path)
                let size = InputScanner.size(zip).formatted(.byteCount(style: .file))
                found.append(SessionProblem(
                    id: "packed|" + name,
                    title: "The lab’s files are packed in \(name) (\(archive.summary))",
                    detail: busy ? "Unpacking beside the ZIP…"
                        : "GenACGT reads BAM, CRAM, and FASTQ files, not a ZIP. Unpacked beside it (the ZIP stays, about \(size) more on disk), the kit is read and analysed.",
                    fix: busy ? nil : .init(title: "Unpack \(name)", help: "Unpacks \(name) into \(zip.deletingLastPathComponent().lastPathComponent) with ditto; the ZIP stays") { [weak self] in
                        self?.unpackLabArchive(zip, session: session.id)
                    }))
            }
        }
        // Several people's kits loose in Source (a project's twenty CRAMs): no kit until each is in its own folder.
        if !workspace.looseKits.isEmpty {
            let kits = workspace.looseKits
            let names = kits.prefix(6).map(\.id).joined(separator: ", ") + (kits.count > 6 ? ", and \(kits.count - 6) more" : "")
            let unknown = workspace.looseUnknown.isEmpty ? ""
                : " \(workspace.looseUnknown.count == 1 ? "One file names" : "\(workspace.looseUnknown.count) files name") no kit and stay where \(workspace.looseUnknown.count == 1 ? "it is" : "they are"): \(workspace.looseUnknown.prefix(4).map(\.lastPathComponent).joined(separator: ", "))."
            found.append(SessionProblem(
                id: "several-kits|\(kits.count)",
                title: "This folder holds \(kits.count) people’s kits (\(names))",
                detail: "A kit is one person’s files in a folder of their own. Read as one, their facts, coverage, and haplogroups would be mixed, so nothing is analysed here. GenACGT can put each kit’s files (its reads, indexes, and MD5s) into a folder named by its kit ID inside this one and open each as a kit of its own; renames on the same disk, nothing copied or changed." + unknown,
                fix: runs.isBusy ? nil : .init(title: "Split into \(kits.count) Kits…", help: "Each kit’s files into a folder of its own, each a kit in Previous Kits; the first opens") { [weak self] in
                    self?.splitIntoKits(session.id)
                }))
        }
        // A folder inside Source holding another kit's files (downloaded into the wrong folder): left out of this kit.
        for (folder, kit) in workspace.foreignFolders.sorted(by: { $0.key.path < $1.key.path }) {
            found.append(SessionProblem(
                id: "foreign|" + folder.lastPathComponent,
                title: "\(folder.lastPathComponent) in Source holds another kit (\(kit))",
                detail: "Its files name another kit than this one's, so they are left out of this kit's card, statistics, and haplogroups. Move the folder out of Source, or open it as its own kit.",
                fix: .init(title: "Open as Its Own Kit", help: "A new session with \(folder.path) as its Source") { [weak self] in
                    self?.openAsNewKit(folder)
                }))
        }
        if let whose = personProblem(session) { found.append(whose) }
        return found.filter { session.overrides[Self.dismissedKey($0.id)] == nil }
    }

    /// The results a file keeps in the database (statistics, haplogroups, health, medicines, AI predictions, its checks),
    /// carried over to a file that holds the same reads, so nothing is read or run again.
    static let carriedResults = ["stats", "haplogroups", "health", HealthReads.kind, "pharmcat", "alphamissense", "issues", "split", KitDNA.kind]

    /// A CRAM checked against a BAM holds the same reads, so what the BAM's file kept in the database (statistics, haplogroups,
    /// health, medicines, AI predictions) is the CRAM's too: copied over wherever the CRAM has none, whenever a session opens.
    /// Nothing is read or run again, and the BAM stays until the person replaces it.
    func carryResultsToCRAMs(_ id: UUID) {
        guard let workspace, workspace.sessionID == id else { return }
        let bams = (workspace.alignedInputs.map { $0.files[0] } + workspace.artifacts.filter { !$0.isDeleted }.map(\.url))
            .filter { $0.pathExtension.lowercased() == "bam" && FileManager.default.fileExists(atPath: $0.path) }
        var carried: [String] = []
        for bam in bams {
            guard let check = Pipelines.CRAMCheck.current(for: bam) else { continue }
            let cram = URL(fileURLWithPath: check.cram)
            let kinds = FileResults.carry(Self.carriedResults, from: bam, to: cram)
            if !kinds.isEmpty { carried.append("\(cram.lastPathComponent): \(kinds.joined(separator: ", "))") }
        }
        // A BAM that is gone (the Trash, Optimize) and its CRAM beside the same name: the CRAM takes the BAM's results, and the
        // BAM's record, which has no file, is marked gone.
        for artifact in workspace.artifacts where !artifact.isDeleted && [.bam37, .bamT2T].contains(artifact.stage)
            && artifact.url.pathExtension.lowercased() == "bam" && !FileManager.default.fileExists(atPath: artifact.path) {
            let stem = artifact.url.deletingPathExtension().lastPathComponent
            guard let cram = workspace.artifacts.first(where: { $0.stage == .cram && !$0.isDeleted && $0.url.deletingPathExtension().lastPathComponent == stem
                                                                && FileManager.default.fileExists(atPath: $0.path) }) else { continue }
            let kinds = FileResults.carry(Self.carriedResults, fromGone: artifact.url.lastPathComponent, to: cram.url)
            perform { try vault.markArtifactDeleted(artifact.id) }
            carried.append("\(cram.url.lastPathComponent) (BAM gone)" + (kinds.isEmpty ? "" : ": \(kinds.joined(separator: ", "))"))
        }
        if !carried.isEmpty {
            note(.made, "Results carried to the CRAM", "The CRAM holds the same reads as its BAM (checked read by read): " + carried.joined(separator: "; "), session: id)
            reload()
        }
    }

    /// "Replace the BAM with the CRAM", after the CRAM's check passed (the tick in Export › CRAM archive): the results of
    /// the BAM go to the CRAM, the BAM and its index go to the Trash (the Mac's Trash restores them), the CRAM moves into
    /// Source, beside the lab's files, and its record stays as history so opening the session doesn't move it back.
    /// Works for the lab's BAM and for one GenACGT made. Nothing happens unless the check was kept with the BAM.
    func replaceWithCRAM(bam: URL, session id: UUID) {
        // No check of its CRAM is kept, or the CRAM was written again since it was checked: the BAM stays.
        guard let check = Pipelines.CRAMCheck.current(for: bam) else { return }
        let cram = URL(fileURLWithPath: check.cram)
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        workspace?.reloadRecords(vault: vault)
        let bamRecord = workspace?.artifacts.first { $0.path == bam.path && !$0.isDeleted }
        let cramRecord = workspace?.artifacts.first { $0.stage == .cram && $0.path == cram.path && !$0.isDeleted }
        // Where the lab's files are: the BAM's own folder when it is the lab's, else the folder of the lab's file, else Source.
        let source = bamRecord == nil ? bam.deletingLastPathComponent()
            : workspace?.alignedInputs.first.map { $0.files[0].deletingLastPathComponent() } ?? session.folders[.input]?.url
        FileResults.carry(Self.carriedResults, from: bam, to: cram)
        var failed: [String] = []
        var trashed: [URL] = []
        // The BAM with every index of its own (x.bam.bai, x.bai, x.bam.csi), so none is left for a file that is gone.
        for file in [bam] + AlignmentFileStatus.indexes(beside: bam) where FileManager.default.fileExists(atPath: file.path) {
            do { try FileManager.default.trashItem(at: file, resultingItemURL: nil); trashed.append(file) } catch { failed.append(file.lastPathComponent) }
        }
        updateSourceList(id, removing: trashed)
        guard failed.isEmpty else {
            errorMessage = "GenACGT couldn’t move \(failed.formatted(.list(type: .and))) to the Trash: the CRAM stays in Results."
            return
        }
        if let bamRecord { perform { try vault.markArtifactDeleted(bamRecord.id) } }
        note(.storage, "Moved to the Trash: \(bam.lastPathComponent)",
             "Replaced by \(cram.lastPathComponent), checked read by read; its statistics, haplogroups, and health results went with it.", session: id)
        if let source { moveLabCopyIntoSource(cram, record: cramRecord, source: source, session: id, labsBAM: bamRecord == nil) } else { reload() }
        if let folder = lastFolder(.input, for: session) { EmptyFolders.prune(from: bam.deletingLastPathComponent(), upTo: folder) }
    }

    /// A checked lab copy (CRAM) takes the lab file's place in Source: moved on the same disk only, so its identity and
    /// its check stay; its record stays as history, marked gone from Results, so opening the session doesn't move it back.
    func moveLabCopyIntoSource(_ cram: URL, record: ArtifactRecord?, source: URL, session id: UUID, labsBAM: Bool = true) {
        // On another disk than Source: it stays in Results (a move across disks would copy a genome).
        guard DiskRoom.movesByRename(cram, to: source) else {
            reload()
            return
        }
        let moving = [cram, URL(fileURLWithPath: cram.path + ".crai")].filter { FileManager.default.fileExists(atPath: $0.path) }
        do {
            for file in moving { try FileManager.default.moveItem(at: file, to: source.appending(path: file.lastPathComponent)) }
            if let record { try? vault.markArtifactDeleted(record.id) }
            updateSourceList(id, adding: moving.map { source.appending(path: $0.lastPathComponent) })
            note(.moved, "\(cram.lastPathComponent) moved into Source",
                 labsBAM ? "In the place of the lab’s BAM: the lab’s reads, checked read by read."
                         : "In the place of your BAM: the same reads, checked read by read.", session: id)
        } catch {
            errorMessage = "GenACGT couldn’t move \(cram.lastPathComponent) into Source: \(error.localizedDescription)"
        }
        reload()
    }

    /// Not Now: hidden for this kit; Problems shows it again if it is still there after a change.
    func dismissProblem(_ id: String, session: UUID) {
        perform {
            try vault.setOverride(session, key: Self.dismissedKey(id), value: "1")
            sessions = try vault.allSessions()
        }
    }

    /// The fix for names that differ: a renamed copy of the reference, then the kit analysed again with it.
    func makeRenamedReference(_ reference: ReferenceStatus, naming: ContigNaming) {
        guard let workspace, let session = selectedSession, !runs.isRunning, let folders = workspace.folders(for: session), let tools = toolSet else {
            errorMessage = runs.isRunning ? "Wait for the run to finish." : "No Results folder or no bundled tools."
            return
        }
        let made = Pipelines.renamedReference(reference, to: naming, folders: folders, tools: tools)
        // The run is the kit's history; when it is done the kit is analysed again with the new reference.
        runs.start(made.plan, session: session.id) { [weak self] status in
            guard let self, status == .succeeded else { return }
            // GenACGT's own reference, like a downloaded one: Uninstall offers to remove it with its indexes.
            Housekeeping.recordDownload(made.output)
            reanalyze()
        }
    }

    /// After a fix: the failed reads and searches may run again, and the first analysis runs with what is new
    /// (the references are read again).
    func reanalyze() {
        statsStore.clearErrors()
        haploStore.clearErrors()
        refreshWorkspace()
    }
}

/// The open session's problems, above Source: each with its fix and Not Now.
struct SessionProblems: View {
    @Environment(AppModel.self) private var model
    let workspace: SessionWorkspace
    let session: WGSSession

    var body: some View {
        let problems = model.problems(workspace, session: session)
        if !problems.isEmpty {
            // One card for all of them, a row each with its fix beside it: two problems as two banners with their
            // buttons underneath pushed the page's own content half a screen down.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(problems.enumerated()), id: \.element.id) { index, problem in
                    if index > 0 { Divider().padding(.leading, Space.xl) }
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        if problem.asks {
                            Image(systemName: "person.2.fill").foregroundStyle(.secondary)
                        } else {
                            Image(systemName: "exclamationmark.triangle.fill").modifier(WarningSign())
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(problem.title).font(.strong(.callout)).tracking(0.2).fixedSize(horizontal: false, vertical: true)
                            Text(problem.detail).font(.own(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            // The genome coming, as Settings › Genomes shows it: nobody has to open that window to know.
                            if let entry = problem.download { ProblemDownload(entry: entry) }
                        }
                        Spacer(minLength: Space.sm)
                        if let fix = problem.fix { ProblemFix(fix: fix, download: problem.download) }
                        Button(problem.no) { model.dismissProblem(problem.id, session: session.id) }
                            .smallControls()
                            .help("Leave it as it is for this kit")
                    }
                    .padding(Space.sm)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Yellow for a problem; a question alone is a plain card.
            .background(RoundedRectangle(cornerRadius: 8).fill(problems.allSatisfy(\.asks) ? AnyShapeStyle(.quinary) : AnyShapeStyle(.yellow.opacity(0.12))))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(problems.allSatisfy(\.asks) ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.yellow.opacity(0.55))))
        }
    }
}

/// A problem's genome on its way. A view of its own: the download's every tick redrew the whole card, and with it every
/// problem was worked out again (a database read and a decode for each BAM).
private struct ProblemDownload: View {
    @Environment(AppModel.self) private var model
    let entry: ReferenceDownload

    var body: some View {
        if let coming = model.referenceProgress(entry) {
            if let fraction = coming.fraction { DNAProgressBar(fraction) }
            Text(coming.text).font(.own(.caption)).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

/// A problem's fix, hidden while its genome comes (a view of its own for the same reason).
private struct ProblemFix: View {
    @Environment(AppModel.self) private var model
    let fix: SessionProblem.Fix
    let download: ReferenceDownload?

    var body: some View {
        if !model.referenceIsComing(download) {
            Button(fix.title, action: fix.run)
                .buttonStyle(OwnButton(prominent: true))
                .smallControls()
                .disabled(model.runs.isBusy && !fix.anytime)
                .help(fix.help)
        }
    }
}

extension AppModel {
    /// A session whose Source folder is gone: its files looked for around other kits' folders (off the main thread),
    /// the place shown in Problems for the person to choose.
    func findMovedSource(_ session: WGSSession, then: (@MainActor (URL?) -> Void)? = nil) {
        // What Source held: the files results were kept for under it (exact sizes, kept after they left), and the
        // history's list of it.
        guard let old = session.folders[.input]?.url else { relocations[session.id] = nil; then?(nil); return }
        // GenACGT's own results folder holds builds, not the lab's files.
        var files = ((try? vault.fileResultFiles(under: old.path)) ?? [:])
            .filter { let top = String($0.key.split(separator: "/").first ?? ""); return !InputScanner.isResultsFolderName(top) && !InputScanner.isWorkFolderName(top) }
        if let listed = session.sourceList { files.merge(listed) { kept, _ in kept } }
        // Looked for only when the folder is gone, or every big lab file in it is (the folder may stay, holding GenACGT's
        // results: AKlementev's files went to another disk, its GenACGT folder stayed).
        let big = files.filter { $0.value >= KitRelocation.bigFile }
        let gone = !FileManager.default.fileExists(atPath: old.path)
            || (!big.isEmpty && big.keys.allSatisfy { !FileManager.default.fileExists(atPath: old.appending(path: $0).path) })
        guard gone else {
            relocations[session.id] = nil
            then?(nil)
            return
        }
        // Files GenACGT deleted, sent to the Trash, or archived (Optimize, Delete from Disk) went on purpose: never looked
        // for, and the archive folders are never taken for the kit's new place.
        let events = (try? vault.events(for: session.id)) ?? []
        let removing = events.filter { $0.kind == .storage || $0.title.hasPrefix("Moved to the Trash") || $0.title.hasPrefix("Deleted") }
        let kept = files.filter { relative, _ in
            let name = URL(fileURLWithPath: relative).lastPathComponent
            return !removing.contains { $0.title.contains(name) || $0.detail.contains(name) }
        }
        // "into /Volumes/Archive" on a line of its own, or before a "·" (one item archived).
        let archives = removing.flatMap { $0.detail.components(separatedBy: "\n") }
            .compactMap { $0.firstMatch(of: /into (\/[^·]+)/).map { String($0.1).trimmingCharacters(in: .whitespaces) } }
        let roots = Set(sessions.compactMap { $0.folders[.input]?.url.deletingLastPathComponent() }
            + [sharedFolder(.input), old.deletingLastPathComponent()].compactMap { $0 })
        let id = session.id
        Task {
            let found = await Task.detached { KitRelocation.find(missing: old, files: kept, roots: Array(roots), excluding: archives) }.value
            relocations[id] = found
            then?(found)
        }
    }

    /// A folder inside Source that is one of GenACGT's own (GenACGT-CRAM…), or inside one.
    nonisolated static func isOwnResultsFolder(_ folder: URL, of source: URL) -> Bool {
        let base = source.standardizedFileURL.path, path = folder.standardizedFileURL.path
        guard path.hasPrefix(base.hasSuffix("/") ? base : base + "/") else { return false }
        return path.dropFirst(base.count).split(separator: "/").contains { InputScanner.isResultsFolderName(String($0)) }
    }

    /// Problems' Move Back into Source: the lab's big files found in the kit's GenACGT folder (same names and sizes as
    /// Source held) and the files named after them (x.cram.crai, x.cram.md5) moved back, a rename on the same disk; never
    /// over a file. The Source list and one line of the history follow.
    func moveLabFilesBack(from folder: URL, into source: URL, session id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        var files = (try? vault.fileResultFiles(under: source.path)) ?? [:]
        if let listed = session.sourceList { files.merge(listed) { kept, _ in kept } }
        let fm = FileManager.default
        let big = files.filter { $0.value >= KitRelocation.bigFile }.keys.map { URL(fileURLWithPath: $0).lastPathComponent }
            .filter { files.values.contains(InputScanner.size(folder.appending(path: $0))) }
        let names = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { name in big.contains { name == $0 || name.hasPrefix($0 + ".") } }
        var moved: [URL] = [], failed: [String] = []
        for name in names.sorted() {
            let to = source.appending(path: name)
            guard !fm.fileExists(atPath: to.path) else { failed.append(name + " (one is in Source already)"); continue }
            do { try fm.moveItem(at: folder.appending(path: name), to: to); moved.append(to) } catch { failed.append(name) }
        }
        if !moved.isEmpty {
            updateSourceList(id, adding: moved)
            note(.moved, "Lab’s files moved back into Source",
                 (["From \(folder.path) into \(source.path)."] + moved.map(\.lastPathComponent)).joined(separator: "\n"), session: id)
        }
        if !failed.isEmpty { errorMessage = "Not moved: " + failed.joined(separator: ", ") }
        relocations[id] = nil
        if selectedSession?.id == id { refreshWorkspace() }
    }

    /// Problems' Unpack: the lab's ZIP unpacked beside itself (ditto, off the main thread), then the kit is read again and
    /// analysed. The ZIP stays, and so does every file already in the folder (`ZipUnpack`); one line in the kit's history
    /// (and what came out is not told again as files added).
    func unpackLabArchive(_ zip: URL, session id: UUID) {
        guard !unpacking.contains(zip.path) else { return }
        unpacking.insert(zip.path)
        let folder = zip.deletingLastPathComponent()
        let alone = unpacking.count == 1
        Task {
            let result = await Task.detached { () -> (ok: Bool, message: String, unpacked: [URL], kept: [String]) in
                if alone { ZipUnpack.removeLeftovers(in: folder) }
                // What the ZIP adds to the folder: its files before and after (ditto keeps the dates the ZIP holds).
                let before = Set(Self.files(under: folder))
                let work = ZipUnpack.workFolder(in: folder)
                defer { try? FileManager.default.removeItem(at: work) }
                let ditto = URL(fileURLWithPath: "/usr/bin/ditto"), arguments = ["-x", "-k", zip.path, work.path]
                let process = Process()
                process.executableURL = ditto
                process.arguments = arguments
                let errors = Pipe()
                process.standardError = errors
                process.standardOutput = FileHandle.nullDevice
                do { try process.run() } catch { return (false, error.localizedDescription, [], []) }
                let log = ToolLog.$purpose.withValue("Unpack \(zip.lastPathComponent)") {
                    ToolLog.shared.start(ditto, arguments, pid: process.processIdentifier)
                }
                let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                ToolLog.shared.end(log, status: process.terminationStatus, message: text.isEmpty ? nil : text)
                guard process.terminationStatus == 0 else { return (false, text.trimmingCharacters(in: .whitespacesAndNewlines), [], []) }
                do {
                    let kept = try ZipUnpack.moveIn(from: work, to: folder).kept
                    return (true, "", Self.files(under: folder).filter { !before.contains($0) }, kept)
                } catch { return (false, error.localizedDescription, [], []) }
            }.value
            unpacking.remove(zip.path)
            if result.ok {
                updateSourceList(id, adding: result.unpacked)
                note(.made, "Lab’s files unpacked from \(zip.lastPathComponent)",
                     (["Into \(folder.path); the ZIP stays."] + result.unpacked.map(\.lastPathComponent).sorted()
                      + result.kept.map { "\($0): another file of this name was already there and stays; the ZIP’s was not taken" }).joined(separator: "\n"), session: id)
            } else {
                errorMessage = "\(zip.lastPathComponent) could not be unpacked" + (result.message.isEmpty ? "." : ": \(result.message)")
            }
            if selectedSession?.id == id { refreshWorkspace() }
        }
    }

    /// The files under a folder, hidden ones and GenACGT's folders left out (a ZIP unpacked: what it added).
    nonisolated static func files(under folder: URL) -> [URL] {
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [URL] = []
        for case let url as URL in walk {
            if InputScanner.isResultsFolderName(url.lastPathComponent) { walk.skipDescendants(); continue }
            if walk.level > 4 { walk.skipDescendants(); continue }
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { files.append(url.standardizedFileURL) }
        }
        return files
    }

    /// Problems' Split into Kits: each kit loose in Source into <Source>/<kit ID> (`KitSplit`), each a session of its own.
    /// The session the folder was opened in goes when nothing was made or run in it; else it stays on the folder, now one of
    /// kits' folders. The first kit opens; the others wait in Previous Kits, analysed when opened (twenty at once would fill
    /// the Mac). All of a kit's files move or none; a kit that could not move stays where it is and is said.
    func splitIntoKits(_ id: UUID, confirm: Bool = true) {
        guard let workspace, workspace.sessionID == id, let root = sessions.first(where: { $0.id == id })?.folders[.input]?.url,
              !workspace.looseKits.isEmpty else { return }
        guard !runs.isBusy else { errorMessage = "A run is going. Split the folder when it has finished."; return }
        if KitRelocation.isCloud(root) {
            errorMessage = "\(root.lastPathComponent) is in a cloud drive. Make a folder for each kit there in the Finder and open each as a kit."
            return
        }
        let plan = KitSplit.plan(root: root, kits: workspace.looseKits, left: workspace.looseUnknown)
        guard !plan.parts.isEmpty else {
            errorMessage = "No kit’s files could be moved: a folder of the same name already holds files of the same names."
            return
        }
        let alert = NSAlert()
        alert.messageText = "Split \(root.lastPathComponent) into \(plan.parts.count) kits?"
        let list = plan.parts.prefix(12).map { "\($0.kit): \($0.moves.count) file\($0.moves.count == 1 ? "" : "s")" }.joined(separator: "\n")
            + (plan.parts.count > 12 ? "\n… and \(plan.parts.count - 12) more" : "")
        alert.informativeText = "Each kit’s files go into a folder named by its kit ID in \(root.lastPathComponent), and each becomes a kit of its own. Renames on the same disk: nothing is copied or changed.\n\n" + list
            + (plan.left.isEmpty ? "" : "\n\nStay where they are (no kit told): " + plan.left.map(\.lastPathComponent).joined(separator: ", "))
        alert.addButton(withTitle: "Split into \(plan.parts.count) Kits")
        alert.addButton(withTitle: "Cancel")
        // The self-test splits without the alert.
        guard !confirm || alert.runModal() == .alertFirstButtonReturn else { return }
        var made: [URL] = []
        var failed: [String] = []
        for part in plan.parts {
            do {
                try KitSplit.carry(part)
                made.append(part.folder)
            } catch {
                failed.append("\(part.kit): \(error.localizedDescription)")
            }
        }
        guard !made.isEmpty else {
            errorMessage = "No kit could be moved. " + failed.joined(separator: " ")
            return
        }
        let wasEmpty = ((try? vault.artifacts(for: id)) ?? []).isEmpty && ((try? vault.runs(for: id)) ?? []).isEmpty
        var first: UUID?
        perform {
            for folder in made {
                let session = try makeSession()
                try vault.setFolder(folder, role: .input, for: session.id)
                note(.moved, "Kit split from \(root.lastPathComponent)", "Its files lay loose in \(root.path) beside other kits’ and were moved into \(folder.lastPathComponent) on the same disk.", session: session.id)
                if first == nil { first = session.id }
            }
            if wasEmpty { try vault.delete(id) }
            sessions = try vault.allSessions()
        }
        if !wasEmpty {
            note(.moved, "Split into \(made.count) kits", made.map(\.lastPathComponent).joined(separator: "\n"), session: id)
        }
        if let first { selection = .session(first) }
        if !failed.isEmpty {
            errorMessage = "\(made.count) kits were made. These stayed where they were: " + failed.joined(separator: "; ")
        }
    }

    /// Storage › Split Folder into Kits… (⌃⌥⌘L): the same as Problems' fix, or why there is nothing to split.
    func splitIntoKitsFromMenu() {
        guard let id = selectedSessionID else { return }
        guard let workspace, workspace.sessionID == id, !workspace.looseKits.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "This kit’s folder holds one kit"
            alert.informativeText = "Nothing to split: the reads at the top of Source name one kit ID, or none. GenACGT splits a folder when its BAM, CRAM, or FASTQ files name two kits or more."
            alert.runModal()
            return
        }
        splitIntoKits(id)
    }

    /// A folder opened as a kit of its own (a new session), whatever session holds the folder around it.
    func openAsNewKit(_ folder: URL) {
        perform {
            let session = try makeSession()
            try vault.setFolder(folder, role: .input, for: session.id)
            sessions = try vault.allSessions()
            selection = .session(session.id)
        }
    }
}

extension AppModel {
    /// At launch: closed kits whose lab files left their Source folder, looked for once; where they are goes into the
    /// kit's history (once per place), for the person to switch when the kit opens.
    func findMovedKits() {
        for session in sessions where session.id != workspace?.sessionID {
            findMovedSource(session) { [weak self] found in
                guard let self, let found else { return }
                let detail = Self.isOwnResultsFolder(found, of: session.folders[.input]?.url ?? found)
                    ? "Its lab files are in \(found.path), one of GenACGT’s folders, which is never read as the lab’s files: open the kit and move them back into Source (Problems)."
                    : "Its lab files are in \(found.path), no longer in its Source folder: open the kit and use that folder (Problems)."
                if ((try? vault.events(for: session.id)) ?? []).contains(where: { $0.detail == detail }) { return }
                note(.moved, "Source files found elsewhere", detail, session: session.id)
            }
        }
    }
}
