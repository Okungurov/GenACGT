import AppKit
import GenACGTKit
import SwiftUI

extension AppModel {
    /// A lab file's problems: kept with the file in the database, so they show in any session it is loaded into again.
    func issues(_ file: URL) -> [FileIssue] {
        _ = fileIssueVersion
        return FileResults.issues(for: file)
    }

    /// Adds a problem once (the same kind and words), into the file's record and the kit's history.
    func addIssue(_ issue: FileIssue, to file: URL, session id: UUID?) {
        var all = FileResults.issues(for: file)
        guard !all.contains(where: { $0.kind == issue.kind && $0.note == issue.note }) else { return }
        // A check's finding replaces its earlier words; typed notes add up.
        if issue.kind != .note { all.removeAll { $0.kind == issue.kind } }
        all.append(issue)
        FileResults.setIssues(all, for: file)
        fileIssueVersion += 1
        note(.problem, "Problem: \(file.lastPathComponent)", issue.note, session: id)
    }

    /// One kind of a file's problems goes (the others stay), noted in the kit's history.
    func dropIssues(_ kind: FileIssue.Kind, of file: URL, session id: UUID?,
                    why: String = "The pair’s reads are in order; sizes alone are no longer taken for a problem.") {
        var all = FileResults.issues(for: file)
        guard all.contains(where: { $0.kind == kind }) else { return }
        all.removeAll { $0.kind == kind }
        FileResults.setIssues(all, for: file)
        fileIssueVersion += 1
        note(.check, "Problem cleared: \(file.lastPathComponent)", why, session: id)
    }

    /// A file's problems as Source shows them: a FASTQ pair's are its own, kept under R1, and show on R2 too.
    func shownIssues(_ file: URL, in workspace: SessionWorkspace?) -> (issues: [FileIssue], keptUnder: URL) {
        if let pair = workspace?.inputs.first(where: { $0.kind == .fastqPair && $0.files.count == 2 && $0.files[1] == file }) {
            return (issues(pair.files[0]), pair.files[0])
        }
        return (issues(file), file)
    }

    func clearIssues(_ file: URL, session id: UUID?) {
        guard !FileResults.issues(for: file).isEmpty else { return }
        FileResults.setIssues([], for: file)
        fileIssueVersion += 1
        note(.check, "Problem cleared: \(file.lastPathComponent)", session: id)
    }

    /// The checks that mark lab files on their own: a FASTQ pair that does not fit (copy, swapped, out of step, sizes),
    /// and a BAM or CRAM holding more than one person's DNA.
    func checkLabFiles(_ workspace: SessionWorkspace) {
        let id = workspace.sessionID
        for input in workspace.inputs where input.kind == .fastqPair && input.files.count == 2 {
            var notes: [String] = []
            if let f = workspace.fastqForensics(input) { notes += f.problems }
            if let size = FASTQPairCheck.sizeNote(r1: InputScanner.size(input.files[0]), r2: InputScanner.size(input.files[1])) { notes.append(size) }
            if !notes.isEmpty {
                addIssue(FileIssue(kind: .pair, note: notes.joined(separator: " ")), to: input.files[0], session: id)
            } else if workspace.fastqForensics(input) != nil {
                // The pair reads in order now (a mark from the size guess GenACGT no longer makes, say): the mark goes.
                dropIssues(.pair, of: input.files[0], session: id)
            }
        }
        // A mix found in any of the kit's alignments (the lab's BAM, or a build of GenACGT's from its FASTQ) marks every
        // file of the kit: the FASTQ hold the same reads, they cannot be checked on their own (nothing is aligned yet).
        let measured = workspace.alignedInputs.map { ($0.files[0], $0.files[0].lastPathComponent) }
            + workspace.artifacts.filter { !$0.isDeleted && [.bam37, .bamT2T, .bamLab, .cram].contains($0.stage) }.map { ($0.url, $0.url.lastPathComponent) }
        guard let (mixedFile, mixedName) = measured.first(where: { statsStore.stats[$0.0.path]?.mixture?.isMixed == true }),
              let mixture = statsStore.stats[mixedFile.path]?.mixture else {
            // No file reads as a mix now (a file without duplicate marking is no longer judged; a build of GenACGT's
            // reads one person): the mark the check left goes. A problem the person wrote is kind .note, untouched.
            if measured.contains(where: { statsStore.stats[$0.0.path]?.mixture != nil }) {
                for input in workspace.inputs {
                    for file in input.files {
                        dropIssues(.mixed, of: file, session: id,
                                   why: "No file of the kit reads as more than one person’s DNA: a file whose duplicates were never marked is not judged.")
                    }
                }
            }
            return
        }
        let finding = String(format: "DNA of more than one person: %.0f%% of %d variable sites read at odd shares (one person gives about 14%%). The lab mixed samples or the sample was contaminated.", mixture.oddShare * 100, mixture.variableSites)
        for input in workspace.inputs {
            for file in input.files {
                let note = file == mixedFile ? finding : "Same reads as \(mixedName), which holds DNA of more than one person: unusable on its own too."
                addIssue(FileIssue(kind: .mixed, note: note), to: file, session: id)
            }
        }
    }
}

/// Source › right-click › Mark as a Problem…: your own words about what is wrong with a file.
struct IssueSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let file: URL
    let session: UUID
    @State private var text = ""

    var body: some View {
        Form {
            Section {
                TextField("What is wrong", text: $text, prompt: Text("The lab mixed two people; ask for a new test"), axis: .vertical)
                    .lineLimit(3...6)
            } header: {
                Heading("Problem with \(file.lastPathComponent)")
            } note: {
                Text("Kept with the file: it shows whenever this file is loaded again, in any session, and in the kit’s history.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fitsContent()
        .noInitialFocus()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Mark") {
                    let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !note.isEmpty { model.addIssue(FileIssue(kind: .note, note: note), to: file, session: session) }
                    dismiss()
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}
