import GenACGTKit
import SwiftUI

/// A BAM's or CRAM's header, by whose hand each line is (22 December 2026, the person: "which keys show the lab's header?",
/// after a Wegen kit carried WGS Extract's realign as the lab's own): the lab's lines, then each tool's between the lab and
/// GenACGT (WGS Extract, the person's own), then GenACGT's own @RG and @PG; the whole header under it, with Copy.
/// Session › Show File Header (⌘D), one window per kit.
struct FileHeaderWindow: View {
    static let id = "file-header"
    @Environment(AppModel.self) private var model
    let sessionID: UUID
    @State private var file: String?
    @State private var header: String?

    var body: some View {
        Group {
            if model.selectedSessionID != sessionID {
                NothingHere("Open the Kit First", systemImage: "folder", description: Text("The file header reads the open kit’s files."))
            } else if let workspace = model.workspace, workspace.sessionID == sessionID {
                content(workspace)
            } else {
                ProgressView()
            }
        }
        .frame(minWidth: 560, idealWidth: 820, minHeight: 360, idealHeight: 680)
        .navigationTitle("File Header — \(model.sessions.first { $0.id == sessionID }?.name ?? "")")
        .noInitialFocus()
    }

    private func content(_ workspace: SessionWorkspace) -> some View {
        let files = workspace.alignedInputs.sorted { $0.size > $1.size }.map(\.files[0])
        let chosen = file.flatMap { path in files.first { $0.path == path } } ?? files.first
        return VStack(alignment: .leading, spacing: Space.md) {
            if files.isEmpty {
                NothingHere("No BAM or CRAM", systemImage: "doc", description: Text("This kit has no aligned file to read a header from."))
            } else {
                Picker("File", selection: Binding(get: { chosen?.path ?? "" }, set: { file = $0 })) {
                    ForEach(files, id: \.path) { Text($0.lastPathComponent).ownLabel().tag($0.path) }
                }
                if let header {
                    let layers = Self.layers(header)
                    List {
                        ForEach(layers, id: \.title) { layer in
                            Section {
                                ForEach(Array(layer.lines.enumerated()), id: \.offset) { _, line in
                                    Text(line).font(.callout.monospaced()).textSelection(.enabled).lineLimit(3)
                                }
                            } header: {
                                Heading(layer.title)
                            }
                        }
                        Section(own: "Whole header (\(Self.contigCount(header)) @SQ lines left out)") {
                            Text(Self.withoutContigs(header)).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Copy Header") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(header, forType: .string)
                        }
                    }
                } else {
                    ProgressView("Reading the header…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .padding(Space.margin)
        .onAppear { takePick() }
        .onChange(of: model.fileHeaderFile) { takePick() }
        .task(id: chosen?.path) {
            header = nil
            guard let url = chosen, let tools = model.toolSet else { return }
            header = await Task.detached {
                ForensicsReader.output(tools.samtools, ["view", "-H", "--no-PG", url.path], environment: tools.environment, limit: 64 << 20).text
            }.value
        }
    }

    /// A Source row's right-click names the file to show.
    private func takePick() {
        guard let pick = model.fileHeaderFile else { return }
        file = pick.path
        model.fileHeaderFile = nil
    }

    /// The header's lines by hand: the lab, each earlier tool, GenACGT (its own @RG and @PG, its facts), in that order.
    static func layers(_ header: String) -> [(title: String, lines: [String])] {
        let lines = header.split(separator: "\n").map(String.init)
        let carried = LabProvenance.labHeaderLines(fromHeader: header)
        var out: [(String, [String])] = []
        for hand in LabProvenance.Hand.allCases {
            let mine = carried.filter { line in
                hand == .lab ? line.hasPrefix("@CO\t" + LabProvenance.labHeaderPrefix)
                             : line.hasPrefix("@CO\t" + LabProvenance.earlierPrefix + " " + hand.rawValue + " · ")
            }.map(LabProvenance.carriedContent)
            if !mine.isEmpty { out.append((hand == .lab ? "The lab" : hand.rawValue.prefix(1).uppercased() + hand.rawValue.dropFirst(), mine)) }
        }
        // A lab's own file carries its lines as they are: nothing GenACGT wrote.
        let carriedHere = lines.contains(where: LabProvenance.isCarried)
        if carriedHere || LabProvenance.isAppBuild(lines) {
            let own = lines.filter { ($0.hasPrefix("@RG\t") || $0.hasPrefix("@PG\t") || $0.hasPrefix("@CO\t" + LabProvenance.factPrefix)) }
                .map { $0.replacingOccurrences(of: "\t", with: " ") }
            if !own.isEmpty { out.append(("GenACGT", own)) }
        }
        return out
    }

    static func contigCount(_ header: String) -> Int { header.split(separator: "\n").filter { $0.hasPrefix("@SQ") }.count }
    static func withoutContigs(_ header: String) -> String {
        header.split(separator: "\n").filter { !$0.hasPrefix("@SQ") && !KitCard.isCardLine(String($0)) }.joined(separator: "\n")
    }
}

extension AppModel {
    /// Session › Show File Header (⌘D).
    func showFileHeader() {
        guard let id = selectedSessionID else { return }
        openWindowAction?(id: FileHeaderWindow.id, value: id)
    }
}
