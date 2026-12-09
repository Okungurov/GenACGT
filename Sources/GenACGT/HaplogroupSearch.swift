import Foundation
import GenACGTKit

/// The one way a kit's haplogroups are read, for the open session's page and the background recheck alike: the Y from
/// the reads the database kept when only GenACGT's rules changed, else from the file; the mitochondrion from the file
/// when its call is of an older way, then placed on YFull's MTree from its variants.
extension AppModel {
    enum YReading: Equatable {
        /// Read from the file (a new tree's SNPs need it; also the first search).
        case file
        /// Placed again from the kept reads: no file read.
        case kept
    }

    /// How the Y would be read now, or nil when it needs nothing: on the same tree and rules with its reads kept.
    func yReading(_ results: HaplogroupResults, fileReadable: Bool, force: Bool = false) -> YReading? {
        let version = yfull.data.version
        if force || results.y == nil && results.yfull == nil { return fileReadable ? .file : nil }
        guard results.yIsStale(treeVersion: version) else { return nil }
        // Only the rules changed: the kept reads place it. A new tree's SNPs want the file, when it is here.
        if !results.yIsOnOlderTree(version), results.hasPileup { return .kept }
        return fileReadable ? .file : results.hasPileup ? .kept : nil
    }

    /// The Y read one way or the other into the results; throws what stopped it. Y searches take turns, app-wide
    /// (`HaplogroupFinder.yTurns`): each holds YFull's tree and markers while samtools reads. Returns why YFull's tree gave nothing
    /// while yleaf worked, if it did.
    @discardableResult
    func readY(_ source: StatsSource?, into results: inout HaplogroupResults, how: YReading, chip: ChipPanel?, purpose: String) async throws -> String? {
        guard let samtools = tools.samtools,
              let data = tools.haplogroupData else {
            throw HaplogroupFinder.Failure.tool("samtools and bcftools are not bundled.")
        }
        let yfullData = yfull.data, environment = tools.environment
        let calls: HaplogroupFinder.YCalls
        switch how {
        case .kept:
            guard let kept = results.keptPileup() else { return nil }
            calls = try await HaplogroupFinder.yTurns.run {
                try await ToolLog.$purpose.withValue(purpose + " from the kept reads") {
                    try await HaplogroupFinder.replayY(kept, data: data, yfull: yfullData, chip: chip)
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
            guard let build = source.build else { throw HaplogroupFinder.Failure.tool("GenACGT can’t tell which build \(source.url.lastPathComponent) is aligned to.") }
            calls = try await HaplogroupFinder.yTurns.run {
                try await ToolLog.$purpose.withValue(purpose) {
                    try await HaplogroupFinder.findY(source.url, build: build, reference: source.reference, samtools: samtools,
                                                     environment: environment, data: data, yfull: yfullData, chip: chip)
                }
            }
        }
        if calls.yleaf == nil, calls.yfull == nil { throw HaplogroupFinder.Failure.tool("Too few Y markers could be read: the file may be female, or the coverage on Y too low.") }
        results.take(calls)
        results.build = results.build ?? source?.build?.rawValue
        results.chip = chip?.name
        return calls.yfullProblem
    }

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
            try await HaplogroupFinder.findMT(source.url, reference: source.reference, samtools: samtools, bcftools: bcftools,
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
        let build = source.build?.short ?? "unknown build"
        let file = source.url.lastPathComponent
        switch kind {
        case .y:
            if let was, let now = found.yfull?.branch, was != now { markNew(session, .yHaplogroup, was: was) }
            if let y = found.yfull?.branch ?? found.y?.short {
                note(.haplogroup, "Y \(y) · \(build)", found.yfull.map { "YFull tree v\($0.treeVersion), \($0.derived) derived on \(file)" }
                     ?? "yleaf on \(file)", session: session)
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
            keepHaplogroups(found, file: file, in: session)
        }
    }
}
