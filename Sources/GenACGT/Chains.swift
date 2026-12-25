import Foundation
import GenACGTKit

/// Runs one after another (Build CRAM's several builds, Export's several jobs): each starts when the one before it succeeded.
extension AppModel {
    /// A step of a chain (`chain`: Build CRAM, Export): started after the run before it
    /// succeeded. A step that starts no run within seconds (a refusal, a missing file) stops the chain, on screen, so
    /// nobody waits for nothing; the runs that went are the kit's history.
    /// The step is the kit's that is open when it is queued, and starts there (`onKit`).
    func chainStep(_ title: String, chain: String, _ start: @escaping (AppModel) -> Void) {
        runs.enqueue(title, session: selectedSessionID) { [weak self] in
            guard let self else { return }
            self.errorMessage = nil
            // The run before wrote its files to the vault; the page reloads them only when it redraws, after this step
            // has already looked for them (the T2T step found no candidates it had just made).
            self.workspace?.reloadRecords(vault: self.vault)
            let ended = self.runs.historyVersion
            start(self)
            Task { @MainActor [weak self] in
                // An export first gathers its panel's sites (seconds): a step that ran nothing after 30 s did not start.
                // One that ran and already ended (a Y and MT cut takes seconds) moved the history on.
                try? await Task.sleep(for: .seconds(30))
                // A build first downloads the genome or the index it lacks (minutes): it starts by itself once they are in.
                var waited = false
                while let self, self.runs.historyVersion == ended, !self.runs.isRunning,
                      self.indexDownloads.isWorking || self.referenceDownloads.isWorking {
                    waited = true
                    try? await Task.sleep(for: .seconds(15))
                }
                if waited { try? await Task.sleep(for: .seconds(15)) }
                guard let self, !self.runs.isRunning, !self.runs.isAdvancing, self.runs.historyVersion == ended else { return }
                self.chainStopped("\(title) did not start" + (self.errorMessage.map { ": \($0)" } ?? ""), chain: chain)
            }
        }
    }

    func chainStopped(_ why: String, chain: String) {
        let left = runs.queue.map(\.title)
        runs.clearQueue()
        // A refusal ends with its own full stop.
        let reason = why.hasSuffix(".") ? String(why.dropLast()) : why
        let text = "\(chain) stopped: \(reason)." + (left.isEmpty ? "" : " Not started: \(left.joined(separator: ", ")).")
        errorMessage = text
    }

    /// The newest live build of yours on that reference (BAM-37 holds any fast build: GRCh37 or GRCh38).
    func latestBuild(_ build: GenomeBuild) -> ArtifactRecord? {
        guard let workspace else { return nil }
        func on(_ stages: [ArtifactStage]) -> ArtifactRecord? {
            workspace.artifacts.first { record in
                stages.contains(record.stage) && !record.isDeleted && FileManager.default.fileExists(atPath: record.path)
                    && (workspace.outputForensics[record.path]?.identity.build == build
                        || record.assembly.localizedCaseInsensitiveContains(build.short))
            }
        }
        // A BAM first; a CRAM of the build when no BAM of it is here (it was archived or replaced: its reads are the same, and
        // a CRAM GenACGT made carries its reference, so an export reads it without a genome of its own). 3 December 2026.
        return on([.bam37]) ?? on([.cram])
    }

    /// The export sheet's run without the sheet: 23andMe v5's panel (lifted onto GRCh38 for a GRCh38 BAM), sex from the reads.
    func exportFrom(_ build: GenomeBuild, outputs: [Pipelines.ExportOutput], file: String? = nil) {
        // `file`: part of the name of the BAM to read, when the kit has more than one build on that reference.
        let named = file.flatMap { part in workspace?.artifacts.first { ($0.stage == .bam37 || $0.stage == .cram) && !$0.isDeleted && $0.url.lastPathComponent.contains(part) && FileManager.default.fileExists(atPath: $0.path) } }
        guard let workspace, let session = selectedSession, let bam = named ?? latestBuild(build),
              let forensics = workspace.outputForensics[bam.path] else { return chainStopped("no \(build.short) BAM with a header read", chain: "Export") }
        guard let reference = workspace.reference(matching: forensics) ?? workspace.reference(for: build) else {
            return chainStopped("no \(build.short) reference", chain: "Export")
        }
        // The same checks the Export sheet makes before it starts: a reference named or built unlike the BAM reads nothing.
        if let block = ReferenceGuardian.compare(input: forensics, reference: reference, for: .export).first(where: { $0.level == .blocking }) {
            return chainStopped("\(block.title). \(block.detail)", chain: "Export")
        }
        guard let entry = panelEntries().first else { return chainStopped("the 23andMe v5 panel is not bundled", chain: "Export") }
        let kit = kit(for: session)
        Task {
            guard let panel = await Task.detached(operation: { PanelLibrary.load(entry) }).value else {
                return chainStopped("\(entry.title) could not be read", chain: "Export")
            }
            let chain = build == .grch38 && panel.build == .grch37 ? await liftoverChain() : nil
            guard let manifest = panel.manifest(for: build, chain: chain)?.manifest else {
                return chainStopped("\(entry.title) does not fit \(build.short)", chain: "Export")
            }
            let request = Pipelines.ExportRequest(bam: bam.url, contigs: forensics.contigs, build: build, reference: reference,
                                                  manifest: manifest, manifestName: entry.title, outputs: outputs, sex: nil,
                                                  kit: kit, coverage: bam.coverage)
            // The panel took seconds to read: another kit may be open by now.
            await onKit(session.id) { startExport(request) }
        }
    }

    /// Run › Pack the Lab’s FASTQ: the lab's pair as one unaligned CRAM 3.1, checked by MD5 before the gzip files go.
    func startPackFASTQ() {
        guard let (session, workspace, folders, tools) = runContextForSources() else { return }
        guard let pair = workspace.fastqInputs.first(where: { $0.kind == .fastqPair && $0.files.count == 2 && !isPersonal($0, in: workspace, session: session) }) else {
            errorMessage = "No FASTQ pair of the lab’s in Source to pack."
            return
        }
        let free = (try? folders.scratch.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? .max
        guard free > pair.size else {
            errorMessage = "Packing needs about \(pair.size.formatted(.byteCount(style: .file))) free in Temp while it checks; \(free.formatted(.byteCount(style: .file))) are free."
            return
        }
        runs.start(Pipelines.packFASTQ(r1: pair.files[0], r2: pair.files[1], folders: folders, plan: hardware.plan, tools: tools), session: session.id)
    }
}
