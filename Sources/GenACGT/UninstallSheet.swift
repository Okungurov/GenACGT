import GenACGTKit
import SwiftUI

/// Uninstall GenACGT: what goes, what can stay (the kits database, reference genomes), then a plain confirmation (a red
/// Uninstall beside Cancel: no word to type, 20 November 2026, the person's wish). It never touches a file of a kit: the
/// lab's files and what GenACGT made from them (FASTQ, BAM, CRAM, VCF, raw data) stay where they are (the person's wish,
/// 22 November 2026: there was a "Keep the files GenACGT made" switch before, and it could delete them).
struct UninstallSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Set when Homebrew installed this copy: Uninstall then runs `brew uninstall` as its last step.
    private let homebrew = HomebrewInstall.detect()

    /// Off by default: a reference with its indexes is about 16 GB, downloaded again in minutes, and on a 256 or 512 GB
    /// disk that matters (the person's choice, 22 November 2026).
    @State private var keepReferences = false
    /// On by default: a FASTA the person put in the Reference folder (WGS Extract's, their own) is theirs; GenACGT may not
    /// be able to download it again (22 November 2026, the person's wish).
    @State private var keepOwnReferences = true
    @State private var keepSessions = true
    @State private var confirming = false
    /// The same cache as Settings › Advanced › Cache, so it can be cleared here too, before the app is removed.
    @State private var cache: [URL] = []
    @State private var cacheSize: Int64 = 0
    @State private var removing = false

    /// The references GenACGT downloaded (in the Reference folder or anywhere else).
    private var references: [URL] { Housekeeping.downloadedReferences(in: model.sharedFolder(.reference)) }
    /// The FASTAs in the Reference folder GenACGT did not download: the person's own, kept unless they say otherwise.
    private var ownReferences: [URL] {
        guard let folder = model.sharedFolder(.reference) else { return [] }
        let downloaded = Set(references.map { $0.standardizedFileURL.path })
        return ReferenceGuardian.fastaFiles(in: folder).filter { !downloaded.contains($0.standardizedFileURL.path) }
    }
    /// The Reference Genome folder and the kits database, where the person put them outside GenACGT's own folder.
    private var outsideFolders: [String] {
        let own = Store.supportFolder.standardizedFileURL.path + "/"
        var lines: [String] = []
        if let folder = model.sharedFolder(.reference), !folder.standardizedFileURL.path.hasPrefix(own) {
            lines.append("Reference Genome folder: \((folder.path as NSString).abbreviatingWithTildeInPath). It stays, with the FASTAs you brought.")
        }
        if keepSessions, !Store.isOverridden, !Store.url.standardizedFileURL.path.hasPrefix(own) {
            lines.append("Kits database: \((Store.url.path as NSString).abbreviatingWithTildeInPath). It stays where it is.")
        }
        return lines
    }

    private var ownBytes: Int64 { ownReferences.flatMap(Housekeeping.referenceFiles).map(InputScanner.size).reduce(0, +) }
    /// Everything in the support folder but the kits database.
    private var downloadedBytes: Int64 { Store.isOverridden ? 0 : Housekeeping.size(of: Housekeeping.footprint.data(keepDatabase: true)) }
    private var referenceBytes: Int64 { references.flatMap(Housekeeping.referenceFiles).map(InputScanner.size).reduce(0, +) }

    private func refreshCache() {
        cache = Housekeeping.cacheItems(sessions: model.sessions, referenceFolder: model.sharedFolder(.reference),
                                        indexDownloadGoing: model.indexDownloads.isWorking, referenceDownloadGoing: model.referenceDownloads.isWorking, cutOffBuilds: true)
        cacheSize = Housekeeping.size(of: cache)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if !outsideFolders.isEmpty {
                    Section {
                        ForEach(outsideFolders, id: \.self) { line in
                            Label(line, systemImage: "folder.badge.questionmark")
                        }
                    } header: {
                        Heading("Outside GenACGT’s own folder")
                    } note: {
                        Text("Uninstall does not remove a folder you chose yourself: what is in it stays. Only what GenACGT downloaded there goes, with the switches below.")
                    }
                }
                Section {
                    Label("The app itself, removed for good, not moved to the Trash", systemImage: "app.badge")
                    if homebrew != nil {
                        Label("Homebrew’s record of this copy (brew uninstall), so brew list stops naming GenACGT", systemImage: "shippingbox")
                    }
                    Label("Settings, window state, and crash reports", systemImage: "gearshape")
                    Label("Caches, temporary work, and leftovers of cancelled runs", systemImage: "trash")
                    LabeledContent("Temporary files") {
                        Text(cacheSize == 0 ? "None" : "\(cacheSize.formatted(.byteCount(style: .file))) in \(cache.count) \(cache.count == 1 ? "item" : "items")" as String)
                            .foregroundStyle(.secondary)
                    }
                    Button("Clear Cache Now") {
                        _ = Housekeeping.clear(cache)
                        refreshCache()
                    }
                    .disabled(cache.isEmpty || model.runs.isRunning)
                    .help(model.runs.isRunning ? "Wait for the run to finish" : "Delete leftovers of cancelled runs and the app’s caches now")
                    .onAppear { refreshCache() }
                    Label("Downloaded trees and health data (YFull, ClinVar, PharmCAT, AlphaMissense, Cyrius)\(downloadedBytes == 0 ? ": none here" : ": \(downloadedBytes.formatted(.byteCount(style: .file))), downloaded again when needed")", systemImage: "arrow.down.circle")
                } header: {
                    Heading("Always removed")
                } note: {
                    Text("Your kits’ files are never touched: the lab’s FASTQ, BAM, and CRAM, and everything GenACGT made from them (FASTQ, BAM, CRAM, VCF, raw data) stay where they are.")
                }
                Section {
                    Toggle(isOn: $keepSessions) {
                        Text("Keep the kits database")
                        Text("Every kit’s card, haplogroups, health results, and history stay, also for kits whose files are deleted or on a disk that is not connected: a new install opens them and goes on updating them on new trees. \(model.sessions.count) \(model.sessions.count == 1 ? "session" : "sessions") with their folders, kit facts, files, and runs: \(Housekeeping.sessionDatabaseBytes.formatted(.byteCount(style: .file))) in \((Store.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath). Installing GenACGT again opens them." as String)
                    }
                    Toggle(isOn: $keepReferences) {
                        Text("Keep the reference genomes GenACGT downloaded")
                        Text(references.isEmpty
                             ? "GenACGT downloaded none."
                             : "\(references.map(\.lastPathComponent).formatted(.list(type: .and))) and their indexes, \(referenceBytes.formatted(.byteCount(style: .file))). Off, they go: GenACGT downloads them again in minutes when it is installed again.")
                    }
                    .disabled(references.isEmpty)
                    // Shown off when there is none of yours: the default "on" is for files the person brought, not for an empty list.
                    Toggle(isOn: Binding(get: { keepOwnReferences && !ownReferences.isEmpty }, set: { keepOwnReferences = $0 })) {
                        Text("Keep the reference genomes you brought")
                        Text(ownReferences.isEmpty
                             ? "There are none of yours in the Reference folder."
                             : "\(ownReferences.map(\.lastPathComponent).formatted(.list(type: .and))) and their indexes, \(ownBytes.formatted(.byteCount(style: .file))), in \(((model.sharedFolder(.reference)?.path ?? "the Reference folder") as NSString).abbreviatingWithTildeInPath). GenACGT may not be able to download them again, and another program (WGS Extract, IGV) may read them.")
                    }
                    .disabled(ownReferences.isEmpty)
                } header: {
                    Heading("Keep")
                }
            }
            .formStyle(.grouped)
            .fitsContent(max: 640)
            Divider()
            HStack {
                if removing {
                    ProgressView().controlSize(.small)
                    Text("Removing GenACGT… it quits when this is done.").font(.own(.callout)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(removing)
                Button("Uninstall…", role: .destructive) { confirming = true }
                    .disabled(model.runs.isRunning || removing)
                    .help(model.runs.isRunning ? "Wait for the run to finish" : "Remove GenACGT from this Mac")
            }
            .padding(Space.lg)
        }
        .frame(width: 520)
        .noInitialFocus()
        .alert("Uninstall GenACGT?", isPresented: $confirming) {
            Button("Uninstall", role: .destructive) {
                let targets = Housekeeping.selfDestructTargets(sessions: model.sessions, referenceFolder: model.sharedFolder(.reference), keepSessions: keepSessions)
                // A downloaded genome already gone (to the Trash) leaves its .fai, .gzi, .dict beside where it was: they go in
                // every case, since keeping the references keeps none of them (hs37d5.fa.fai stayed on the M1, 26 November 2026).
                let gone = Housekeeping.goneDownloadedReferences(in: model.sharedFolder(.reference)) + (keepReferences ? [] : references)
                    + (keepOwnReferences ? [] : ownReferences)
                removing = true
                Task { await Housekeeping.selfDestruct(targets, deleteReferences: gone, keepDatabase: keepSessions, referenceFolder: model.sharedFolder(.reference)) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(summary + (keepSessions ? "" : " This cannot be undone."))
        }
    }

    private var summary: String {
        var gone = ["the app", "its settings"]
        if !keepSessions { gone.append("every session and its history") }
        if !keepReferences, !references.isEmpty { gone.append("downloaded references") }
        if !keepOwnReferences, !ownReferences.isEmpty { gone.append("the references you brought") }
        var text = "GenACGT removes \(gone.formatted(.list(type: .and)))."
        if keepSessions { text += " The kits database stays." }
        return text
    }
}
