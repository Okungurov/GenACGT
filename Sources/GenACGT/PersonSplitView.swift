import AppKit
import GenACGTKit
import SwiftUI

extension AppModel {
    /// The split of the session's mixed lab file, when it was made (kept with the file in the database).
    func personSplit(for file: URL) -> PersonSplit.Result? {
        _ = fileIssueVersion
        return FileResults.read("split", for: file).flatMap(PersonSplit.Result.decode)
    }

    /// The lab file a mixed sample was found in.
    var mixedLabFile: SequencingInput? {
        guard let workspace else { return nil }
        return workspace.alignedInputs.first { statsStore.stats[$0.files[0].path]?.mixture?.isMixed == true }
    }

    /// Run › Split Mixed Sample by Person: each man's Y into its own BAM (Results/YFull), called on YFull's tree, and the
    /// mitochondrion's profiles; kept with the lab file, in the session's files and its journal.
    func splitByPerson() {
        guard !isSplitting, let workspace, let session = selectedSession, let input = mixedLabFile else {
            if mixedLabFile == nil { errorMessage = "Split by Person is for a sample holding more than one person’s DNA (Source Quality says so)." }
            return
        }
        guard let forensics = workspace.bamForensics(input), let reference = workspace.reference(matching: forensics)?.fasta else {
            let identity = workspace.bamForensics(input)?.identity
            offerReferenceDownload(identity?.build ?? .grch37, chrNames: identity?.naming == .ucsc, why: "Splitting \(input.files[0].lastPathComponent)") { [weak self] in self?.splitByPerson() }
            return
        }
        guard let samtools = tools.samtools,
              let bcftools = tools.bcftools,
              let data = tools.haplogroupData,
              let folder = session.resultsLayout?.folder(for: .yfull) else {
            errorMessage = "samtools and bcftools are not bundled, or the session has no Results folder."
            return
        }
        let file = input.files[0], build = forensics.identity.build, environment = tools.environment
        let yfull = self.yfull.data.isReady ? self.yfull.data : nil
        // "Dante_GFX0000002", without the trailing underscore the naming prefix keeps for what follows.
        var base = kit(for: session).prefix
        while base.hasSuffix("_") { base.removeLast() }
        let id = session.id
        isSplitting = true
        Task {
            defer { isSplitting = false }
            do {
                let result = try await PersonSplit.run(file, build: build, reference: reference, samtools: samtools, bcftools: bcftools,
                                                       environment: environment, data: data, yfull: yfull, folder: folder, base: base)
                if let encoded = result.encoded { FileResults.write("split", encoded, for: file) }
                for man in result.men + [result.woman].compactMap({ $0 }) {
                    let url = URL(fileURLWithPath: man.file)
                    try? vault.addArtifact(ArtifactRecord(sessionID: id, stage: .yfull, assembly: build?.rawValue ?? "GRCh37", path: url.path,
                                                          companions: [url.path + ".bai"], size: InputScanner.size(url)))
                }
                fileIssueVersion += 1
                note(.haplogroup, "Split by person: " + result.men.map { "\($0.label) Y \($0.branch), mt \($0.mt ?? "?")" }.joined(separator: "; ")
                        + (result.woman.map { "; Woman mt \($0.mt ?? "?")" } ?? ""),
                     "mtDNA profiles: " + result.mt.map { "\($0.haplogroup?.haplogroup ?? "?") \(Int(($0.share * 100).rounded()))%\($0.isConfident ? "" : " (uncertain)")" }.joined(separator: ", ")
                        + "\nFrom \(file.lastPathComponent): \(result.ySites) Y sites where the men differ", session: id)
                workspace.reloadRecords(vault: vault)
                refreshWorkspace()
            } catch {
                errorMessage = "Split by Person stopped: \(error.localizedDescription)"
            }
        }
    }
}

/// Source Health, for a mixed sample: who is in it. Each man's Y apart (a BAM each, YFull's branch) and the
/// mitochondrion's profiles; which mtDNA is whose can't be read from the reads.
struct PeopleInSample: View {
    @Environment(AppModel.self) private var model
    let file: URL

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.sm) {
                Label("People in this sample", systemImage: "person.2.fill").font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                if model.isSplitting {
                    ProgressView().controlSize(.small)
                    Text("Taking the sample apart (a minute or two)…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button(model.personSplit(for: file) == nil ? "Split by Person" : "Split Again", systemImage: "person.2.badge.gearshape") { model.splitByPerson() }
                        .controlSize(.small)
                        .disabled(model.runs.isBusy)
                        .help("Each man’s Y into its own BAM (Results › YFull), called on YFull’s tree, and the mitochondrion’s profiles (Control-Option-Command-M)")
                }
            }
            if let split = model.personSplit(for: file) {
                ForEach(split.men + [split.woman].compactMap { $0 }, id: \.label) { man in
                    HStack(spacing: Space.sm) {
                        Image(systemName: man.yfull == nil && man.yleaf == nil ? "person" : "y.circle").foregroundStyle(.secondary)
                        Text(man.label).font(.callout.weight(.medium))
                        if man.yfull != nil || man.yleaf != nil { Text("Y \(man.branch)").font(.callout) }
                        if let mt = man.mt { Text("mt \(mt)?").font(.callout).help("Given by share: the biggest mtDNA to man 1, the next to man 2, the next to the woman. The reads can’t prove whose it is.") }
                        if let f = man.yfull { Text(String(format: "%.0f%% of its markers agree", f.pathAgreement * 100)).font(.caption).foregroundStyle(.secondary) }
                        Spacer(minLength: 0)
                        Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: man.file)]) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                            .help(URL(fileURLWithPath: man.file).lastPathComponent)
                    }
                }
                if !split.mt.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        Image(systemName: "circle.circle").foregroundStyle(.secondary)
                        Text("mtDNA").font(.callout.weight(.medium))
                        Text(split.mt.map { "\($0.haplogroup?.haplogroup ?? "?") \(Int(($0.share * 100).rounded()))%" + ($0.isConfident ? "" : " ?") }.joined(separator: " · "))
                            .font(.callout)
                            .help(split.mt.map { "\($0.haplogroup?.haplogroup ?? "?") (\(Int(($0.share * 100).rounded()))% of the mitochondrion’s reads, quality \(String(format: "%.2f", $0.haplogroup?.quality ?? 0))): \($0.variants.joined(separator: " "))" }.joined(separator: "\n\n"))
                    }
                }
                Text("Each man’s file holds his Y reads where the men differ and the reads they share, and the mitochondrion of the profile given to him; the woman’s file holds her mitochondrion only. Use them for haplogroups, not for new SNPs. Which mtDNA is whose is a guess by share (mt …?); a ? in the list marks a profile too small or unclear to be sure.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Y can be taken apart by man (it has one copy, so the men’s alleles split by their share), and the mitochondrion into profiles. The autosomes can’t.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
    }
}
