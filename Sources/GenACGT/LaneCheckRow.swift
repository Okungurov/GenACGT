import GenACGTKit
import SwiftUI

/// Under Source, for a kit whose reads come as FASTQ lanes: are they all there and whole? Each file's MD5 against the
/// lab's sum (kept in the database from the lab's own files, so it works when those are gone). The check reads every
/// file once (about two minutes for 50 GB), one after another, and keeps each sum with the kit.
struct LaneCheckRow: View {
    @Environment(AppModel.self) private var model
    let workspace: SessionWorkspace
    let session: WGSSession
    @State private var running = false

    private var pairs: [(input: SequencingInput, files: [URL])] {
        workspace.fastqInputs.filter { $0.kind == .fastqPair || $0.kind == .fastqSingle }.map { ($0, $0.files) }
    }

    private var summary: LaneCheck.Summary {
        let labSums = workspace.lanes.values.reduce(into: [String: String]()) { $0.merge($1.md5) { a, _ in a } }
        return LaneCheck.evaluate(pairs: pairs.map(\.files),
                                  labSum: { name in
                                      labSums[name] ?? session.overrides["md5.expected|" + name].flatMap(Checksum.normalized)
                                  },
                                  actual: { model.checksums.result($0, in: session)?.actual })
    }

    var body: some View {
        if pairs.count > 1 || workspace.lanes.count > 0 && !pairs.isEmpty {
            let summary = summary
            HStack(spacing: Space.sm) {
                if summary.verdict == .poor {
                    Image(systemName: icon(summary.verdict)).modifier(WarningSign())
                } else {
                    Image(systemName: icon(summary.verdict)).foregroundStyle(color(summary.verdict))
                }
                Text(Palette.bases(in: "Lanes")).font(.strong(.subheadline))
                Text(summary.text).font(.own(.caption)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.tail)
                Spacer(minLength: 0)
                if running {
                    ProgressView().controlSize(.small)
                } else if !summary.toCheck.isEmpty {
                    Button("Check All MD5…") { run(summary.toCheck) }
                        .smallControls()
                        .help("Read every lane file once and compare it with the lab’s sum: a complete download has every byte")
                }
            }
            .padding(Space.sm)
            .background(RoundedRectangle(cornerRadius: 8).fill(.background))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .gridProbe("lane-check", area: "session", edge: "lead")  // one left edge with Source (21 December 2026, the person: the set-in step read as crooked)
        }
    }

    private func icon(_ verdict: LaneCheck.Summary.Verdict) -> String {
        switch verdict { case .good: "checkmark.circle.fill"; case .poor: "exclamationmark.triangle.fill"; case .pending: "circle.dotted"; case .unknown: "questionmark.circle" }
    }

    private func color(_ verdict: LaneCheck.Summary.Verdict) -> Color {
        switch verdict { case .good: .green; case .poor: Palette.warning; case .pending, .unknown: .secondary }
    }

    private func run(_ files: [LaneCheck.File]) {
        guard !running, !model.runs.isBusy else { return }
        running = true
        Task {
            for file in files {
                model.checksums.verify(file.url, expected: file.labSum, session: session.id, model: model)
                // One file at a time: two reads of one disk are slower than one after the other.
                while model.checksums.progress[file.url.path] != nil { try? await Task.sleep(for: .seconds(1)) }
            }
            running = false
        }
    }
}
