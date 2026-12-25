import Foundation
import GenACGTKit

/// The one way a kit's haplogroups are read, for the open session's page and the background recheck alike: the Y from
/// the reads the database kept when only GenACGT's rules changed, else from the file; the mitochondrion from the file
/// when its call is of an older way, then placed on YFull's MTree from its variants.
extension AppModel {
    typealias YReading = HaplogroupResults.YReading

    /// A GRCh38 reading of the kit that fills a T2T call (9 December 2026, the person's rule: T2T the main, GRCh38 the
    /// markers T2T did not read): its kept row, and the file it was read from.
    struct YFill {
        var pileup: YPileup
        var ref: String
        var file: String
    }

    /// The fill for a T2T file's Y: the kit's best GRCh38 file here whose Y reads are kept; else the one the call was filled
    /// from before (the file gone: its row stays in the database). Nil for any other build.
    func yFill(for source: StatsSource?, results: HaplogroupResults, in workspace: SessionWorkspace?) -> YFill? {
        guard source == nil || source?.build == .t2t, results.genomeBuild == nil || results.genomeBuild == .t2t else { return nil }
        if let workspace {
            let grch38 = StatsSource.all(workspace).filter {
                $0.build == .grch38 && FileManager.default.fileExists(atPath: $0.url.path)
                    && ($0.artifact?.assembly ?? $0.assembly).map(AssemblyPart.isCandidates) != true
            }.sorted { HaploRank(of: $0) < HaploRank(of: $1) }.reversed()
            for file in grch38 {
                if let kept = HaplogroupResults.cached(for: file.url), let ref = kept.pileupRef, let pileup = YPileup.load(ref, in: vault) {
                    return YFill(pileup: pileup, ref: ref, file: file.url.lastPathComponent)
                }
            }
        }
        if let ref = results.yFillRef, let pileup = YPileup.load(ref, in: vault) {
            return YFill(pileup: pileup, ref: ref, file: results.yFillFile ?? "a GRCh38 file")
        }
        return nil
    }

    /// The kit's GRCh38 file here whose Y is not read yet, while its T2T is the Y's file: read so it can fill the T2T call.
    func grch38ToReadForY(_ workspace: SessionWorkspace) -> StatsSource? {
        guard StatsSource.forHaplogroups(workspace)?.build == .t2t else { return nil }
        return StatsSource.all(workspace).filter {
            $0.build == .grch38 && FileManager.default.fileExists(atPath: $0.url.path)
                && ($0.artifact?.assembly ?? $0.assembly).map(AssemblyPart.isCandidates) != true
        }.max { HaploRank(of: $0) < HaploRank(of: $1) }
            .flatMap { file in HaplogroupResults.cached(for: file.url)?.hasPileup == true ? nil : file }
    }

    /// How the Y would be read now on the downloaded tree (`HaplogroupResults.yReading`).
    func yReading(_ results: HaplogroupResults, fileReadable: Bool, force: Bool = false) -> YReading? {
        results.yReading(treeVersion: yfull.data.version, fileReadable: fileReadable, force: force)
    }

    /// The Y read one way or the other into the results; throws what stopped it. Y searches take turns, app-wide
    /// (`HaplogroupFinder.yTurns`): each holds YFull's tree and markers while samtools reads. Returns why the downloaded
    /// tree was not the one used, if it was not. `session`: the kit it is read for, which may not be the one selected.
    @discardableResult
    func readY(_ source: StatsSource?, of session: UUID, into results: inout HaplogroupResults, how: YReading, chip: ChipPanel?, purpose: String,
               fill: YFill? = nil) async throws -> String? {
        guard let samtools = tools.samtools,
              let data = tools.haplogroupData else {
            throw HaplogroupFinder.Failure.tool("samtools and bcftools are not bundled.")
        }
        let yfullData = yfull.data, environment = tools.environment
        // The record names kept reads whose row is gone: the file is read instead, when it is here.
        var how = how
        let keptReads = how == .kept ? results.keptPileup() : nil
        if how == .kept, keptReads == nil {
            guard source != nil else { throw HaplogroupFinder.Failure.tool("The Y reads the database kept for this kit can’t be read.") }
            how = .file
        }
        var calls: HaplogroupFinder.YCalls
        var readBuild = source?.build
        switch how {
        case .kept:
            guard let kept = keptReads else { return nil }
            var picture = results.keptPicture()
            // The picture knows only where the file differed from the reference: the reference's chrY gives the rest.
            var bases: YReferenceBases?
            if picture != nil {
                bases = await yBases(of: GenomeBuild(rawValue: kept.build), fasta: source?.reference, samtools: samtools, environment: environment)
            }
            // Read before 23 December 2026 with no genome: the reference's own bases come out of it now that they are known.
            if let big = picture, big.holdsReference, let known = bases, let slim = await Task.detached(operation: { big.slimmed(by: known) }).value {
                picture = slim
                results.yPicture = slim
                results.pictureRef = nil
            }
            let lookup: (@Sendable (Int) -> Character?)? = bases.map { b in { @Sendable position in b.base(at: position) } }
            let seen = picture
            calls = try await HaplogroupFinder.yTurns.run {
                try await ToolLog.$purpose.withValue(purpose + " from the kept reads") {
                    try await HaplogroupFinder.replayY(kept, picture: seen, reference: lookup, data: data, yfull: yfullData, chip: chip)
                }
            }
        case .file:
            guard let source else { return nil }
            if BigYVCF.isBigY(source.url) {
                calls = try await HaplogroupFinder.yTurns.run {
                    try await ToolLog.$purpose.withValue(purpose) {
                        try await HaplogroupFinder.findY(bigYVCF: source.url, data: data, yfull: yfullData, chip: chip)
                    }
                }
                break
            }
            if source.isGenomeVCF, let build = source.build {
                guard let bcftools = tools.bcftools else { throw HaplogroupFinder.Failure.tool("samtools and bcftools are not bundled.") }
                let known = sessions.first { $0.id == session }.map { kitCard(for: $0)[.sex] == ChromosomalSex.male.title } ?? false
                do {
                    let read = try await HaplogroupFinder.yTurns.run {
                        try await ToolLog.$purpose.withValue(purpose) {
                            try await HaplogroupFinder.findY(genomeVCF: source.url, build: build, reference: source.reference, samtools: samtools,
                                                             bcftools: bcftools, environment: environment, data: data, yfull: yfullData,
                                                             chip: chip, sexKnown: known)
                        }
                    }
                    if let sex = read.sex { keepVCFSex(sex, of: source.url) }
                    calls = read.calls
                } catch let female as HaplogroupFinder.FemaleVCF {
                    keepVCFSex(.female, of: source.url)
                    throw female
                }
                break
            }
            // The page may ask before the file's header is read (a kit just opened, its files just put in a folder): the
            // header is read here then (9 December 2026: a lab T2T BAM's Y failed with "can't tell" until the next launch).
            var known = source.build
            if known == nil {
                let file = source.url
                known = await Task.detached {
                    let header = ForensicsReader.output(samtools, ["view", "-H", "--no-PG", file.path], environment: environment, limit: 32 << 20)
                    return header.status == 0 ? SAMHeaderParser.forensics(header: header.text).identity.build : nil
                }.value
            }
            guard let build = known else { throw HaplogroupFinder.Failure.tool("GenACGT can’t tell which build \(source.url.lastPathComponent) is aligned to.") }
            readBuild = build
            // Read with no genome (a BAM needs none): chrY of the build's own, when it is here, keeps the picture small.
            let bases = source.reference == nil ? await yBases(of: build, fasta: nil, samtools: samtools, environment: environment) : nil
            calls = try await HaplogroupFinder.yTurns.run {
                try await ToolLog.$purpose.withValue(purpose) {
                    try await HaplogroupFinder.findY(source.url, build: build, reference: source.reference, samtools: samtools,
                                                     environment: environment, data: data, yfull: yfullData, chip: chip, yBases: bases)
                }
            }
        }
        // A T2T call with a GRCh38 reading of the kit: the markers T2T did not read are taken from GRCh38's, and the call is
        // made again on the two together. The file's own reading is what is kept as its reads.
        if let fill, let own = calls.pileup ?? results.keptPileup(), own.build == GenomeBuild.t2t.rawValue {
            let ownReads = calls.pileup, ownPicture = calls.picture
            var merged = try await HaplogroupFinder.yTurns.run {
                try await ToolLog.$purpose.withValue(purpose + " with \(fill.file)'s reads where T2T read none") {
                    try await HaplogroupFinder.mergedY(t2t: own, grch38: fill.pileup, data: data, yfull: yfullData, chip: chip)
                }
            }
            merged.pileup = ownReads
            merged.picture = ownPicture
            calls = merged
            results.yFillRef = fill.ref
            results.yFillFile = fill.file
            // GRCh38's reading on its own, for the help when the builds part.
            results.yFillCall = try? await HaplogroupFinder.yTurns.run {
                try await HaplogroupFinder.replayY(fill.pileup, data: data, yfull: yfullData).yfull
            }
        } else if how == .file {
            results.yFillRef = nil
            results.yFillFile = nil
            results.yFillCall = nil
        }
        if calls.yfull == nil { throw HaplogroupFinder.Failure.tool("Too few Y markers could be read: the file may be female, or the coverage on Y too low.") }
        results.take(calls)
        results.build = results.build ?? readBuild?.rawValue
        results.chip = chip?.name
        return calls.problem
    }

    /// chrY's bases from `fasta`, else from the build's genome in the Reference Genome folder; nil when neither is here.
    private func yBases(of build: GenomeBuild?, fasta: URL?, samtools: URL, environment: [String: String]) async -> YReferenceBases? {
        let folder = sharedFolder(.reference)
        return await Task.detached { () -> YReferenceBases? in
            var genome = fasta
            if genome == nil, let build, let folder {
                let found: [ReferenceStatus] = ReferenceGuardian.fastaFiles(in: folder).map { ReferenceGuardian.inspect(fasta: $0) }
                genome = ReferenceGuardian.reference(for: build, among: found)?.fasta
            }
            return genome.flatMap { YReferenceBases.load(fasta: $0, samtools: samtools, environment: environment) }
        }.value
    }

    /// The sex a lab's VCF tells (X's heterozygous SNPs), kept with the file for the kit's card.
    func keepVCFSex(_ sex: ChromosomalSex, of vcf: URL) { FileResults.write("vcfsex", Data(sex.title.utf8), for: vcf) }
    func vcfSex(of vcf: URL) -> String? { FileResults.read("vcfsex", for: vcf).map { String(decoding: $0, as: UTF8.self) } }

    /// The mitochondrion called from the file, then placed on YFull's MTree.
    func readMT(_ source: StatsSource, into results: inout HaplogroupResults, chip: ChipPanel?, purpose: String) async throws {
        guard let samtools = tools.samtools,
              let bcftools = tools.bcftools,
              let data = tools.haplogroupData else {
            throw HaplogroupFinder.Failure.tool("samtools and bcftools are not bundled.")
        }
        if source.waitsForReference {
            throw HaplogroupFinder.Failure.needsReference("Reading a CRAM")
        }
        let environment = tools.environment
        let mt = try await ToolLog.$purpose.withValue(purpose) {
            source.isGenomeVCF
                ? try await HaplogroupFinder.findMT(genomeVCF: source.url, reference: source.reference, samtools: samtools, bcftools: bcftools,
                                                    environment: environment, data: data)
                : try await HaplogroupFinder.findMT(source.url, reference: source.reference, samtools: samtools, bcftools: bcftools,
                                              environment: environment, data: data)
        }
        let placed = HaploStore.onMTree(mt, model: self)
        // The MTree's walk is the call (the downloaded tree, else the one shipped with the app).
        if placed == nil { throw HaplogroupFinder.Failure.notOnMTree }
        results.mt = mt
        // What a chip test reports for it: PhyloTree 17's name from the chip's MT positions (`PhyloTree.chipName`).
        if let name = await haploStore.chipName(mt, model: self) { results.mtChip = name }
        results.mtVersion = HaplogroupResults.currentMTVersion
        results.mtYFull = placed
        results.build = results.build ?? source.build?.rawValue
        results.chip = chip?.name
    }

    /// A search ended: the journal of the kit it was for, its New badge, and its card (the page's when it is open,
    /// the kept card's when another session is open by now).
    func haplogroupsFound(_ found: HaplogroupResults, kind: HaploStore.Kind, source: StatsSource, session: UUID, was: String?) {
        let build = (source.build ?? found.genomeBuild)?.short ?? "unknown build"
        let file = source.url.lastPathComponent
        switch kind {
        case .y:
            if let was, let now = found.yfull?.branch, was != now { markNew(session, .yHaplogroup, was: was) }
            if let y = found.yfull {
                note(.haplogroup, "Y \(y.branch) · \(build)", "YFull tree v\(y.treeVersion), \(y.derived) derived on \(file)", session: session)
            }
        case .mt:
            if let mt = found.mt {
                note(.haplogroup, "mtDNA \(found.mtYFull?.branch ?? mt.haplogroup) · \(build)",
                     (found.mtYFull.map { "YFull MTree v\($0.treeVersion), \($0.derived) mutations on the path; " } ?? "")
                     + (mt.isClassified ? String(format: "haplogrep (PhyloTree) %@ on %@, quality %.2f", mt.haplogroup, file, mt.quality)
                                         : "\(mt.variants) variants read on \(file)"), session: session)
            }
        }
        if workspace?.sessionID == session {
            // Into the session's card (the closed session shows it too), and on to the first analysis's next step.
            analysisStepDone()
        } else {
            keepHaplogroups(found, file: file, in: session, kinds: [kind])
        }
    }
}
