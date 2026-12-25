import AppKit
import GenACGTKit
import SwiftUI
import UniformTypeIdentifiers

/// One item of a kit's folder, as Finder's list view shows it. Folders hold their items one level down.
nonisolated struct SourceEntry: Identifiable, Equatable, Sendable {
    var url: URL
    var isFolder: Bool
    var size: Int64
    var modified: Date?
    var created: Date?
    var children: [SourceEntry] = []
    /// GenACGT made it (a file or folder of the kit's results), not the lab.
    var made = false
    var id: String { url.path }

    /// The entry and everything under it as GenACGT's own.
    func asMade() -> SourceEntry {
        var entry = self
        entry.made = true
        entry.children = children.map { $0.asMade() }
        return entry
    }
    var name: String { url.lastPathComponent }

    /// The folder's items, hidden files left out, by name like Finder.
    /// `showResults`: GenACGT's own folders are listed too (the Results table); `include` keeps only the names it accepts
    /// (in the new layout Results shares the kit's folder with Source: only the GenACGT-… folders are Results).
    nonisolated static func list(_ folder: URL, depth: Int = 1, showResults: Bool = false, include: (@Sendable (String) -> Bool)? = nil) -> [SourceEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        // Source shows the lab's files; the kit's GenACGT folder is Results, shown under it.
        return urls.filter { include?($0.lastPathComponent) ?? true }
            .filter { !InputScanner.isWorkFolderName($0.lastPathComponent) }
            .filter { showResults || !(InputScanner.isResultsFolderName($0.lastPathComponent) && !InputScanner.isResultsFolderName(folder.lastPathComponent)) }.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let folder = values?.isDirectory == true && url.pathExtension.isEmpty
            let children = folder && depth > 0 ? list(url, depth: depth - 1) : []
            return SourceEntry(url: url, isFolder: folder,
                               size: folder ? children.map(\.size).reduce(0, +) : Int64(values?.fileSize ?? 0),
                               modified: values?.contentModificationDate, created: values?.creationDate, children: children)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// A row of the table: an entry and how deep it sits (items of an open folder are one level in).
nonisolated struct SourceRowItem: Identifiable, Equatable, Sendable {
    var entry: SourceEntry
    var level: Int
    /// What the Contents column says (sorted on too).
    var contents: String
    var problem: Bool
    /// The reference the file is on: shown as its icon (a colored circle), so Contents needn't say it.
    var build: ReferenceBuild? = nil
    var id: String { entry.id }
    var name: String { entry.name }
    var modified: Date { entry.modified ?? .distantPast }
    var created: Date { entry.created ?? .distantPast }
    var size: Int64 { entry.size }
}

/// A kit's folder in a Finder-style table: Name, Contents, Date Modified, Date Created, Size. The lab's files come first, then
/// what GenACGT made from them (its GenACGT-… folders, or the kit's results folder elsewhere as one folder row): one list, so the
/// person never has two tables of files to tell apart.
/// Columns can be dragged into another order and resized (both kept), and a click on a header sorts.
/// Contents says what each file holds and is for: for the lab's files what GenACGT read in them (build, sequencer,
/// a pair out of step, fixed); for Results the step that made it. Double-click a sequencing file for its details;
/// any other item shows in Finder.
struct SourceFileList: View {
    @Environment(AppModel.self) private var model
    /// The lab's files.
    let entries: [SourceEntry]
    let workspace: SessionWorkspace?
    /// What GenACGT made (`SourceEntry.made`), listed after the lab's files.
    var made: [SourceEntry] = []
    /// The kit's results folder when it is not beside the lab's files: its row says so.
    var resultsRoot: URL? = nil
    /// Delete from Disk… on a file GenACGT made.
    var delete: ((ArtifactRecord) -> Void)? = nil
    /// Folders shown open (GenACGT's folders open).
    @Binding var open: Set<String>
    @State private var selection: Set<String> = []
    /// Verify MD5…: the file asked about, and the sum pasted for it.
    @State private var md5File: URL?
    /// The file Mark as a Problem… is writing about.
    @State private var issueFile: URL?
    @State private var issueSession: UUID?
    @State private var md5Text = ""
    /// Empty: by name, as the folder was read.
    @State private var sortOrder: [KeyPathComparator<SourceRowItem>] = []
    @SceneStorage("sourceColumns") private var sourceColumns = TableColumnCustomization<SourceRowItem>()

    static let rowHeight: CGFloat = 24

    var body: some View {
        let items = rows
        Table(items, selection: $selection, sortOrder: $sortOrder, columnCustomization: $sourceColumns) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { item in
                // Names stay flush left under the centered title, so folders and their items read as a tree.
                nameCell(item).frame(maxWidth: .infinity, alignment: .leading)
            }
            .width(min: 120, ideal: 220)
            .alignment(.center)
            .customizationID("name")
            TableColumn("Contents", value: \.contents) { item in
                Group {
                    if item.problem {
                        Label(item.contents, systemImage: "exclamationmark.triangle").warning(.body)
                    } else {
                        // The build named in its color (BAM-37 (GRCh37) indigo, T2T purple; see ReferenceBuild).
                        BuildText(text: item.contents).foregroundStyle(.secondary)
                    }
                }
                .help(help(item))
            }
            .width(min: 100, ideal: 240)
            .alignment(.center)
            .customizationID("contents")
            TableColumn("Date Modified", value: \.modified) { item in
                Text(item.entry.modified.map { $0.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().hour().minute()) } ?? "—").foregroundStyle(.secondary)
            }
            .width(min: 72, ideal: 104)
            .alignment(.center)
            .customizationID("modified")
            TableColumn("Date Created", value: \.created) { item in
                Text(item.entry.created.map { $0.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().hour().minute()) } ?? "—").foregroundStyle(.secondary)
            }
            .width(min: 72, ideal: 104)
            .alignment(.center)
            .customizationID("created")
            // Shown from the header’s right-click: when a file was made here rarely matters, and Contents needs the room.
            .defaultVisibility(.hidden)
            TableColumn("Size", value: \.size) { item in
                Text(item.entry.isFolder && item.entry.children.isEmpty ? "—" : item.size.formatted(.byteCount(style: .file)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 52, ideal: 64)
            .alignment(.center)
            .customizationID("size")
        }
        .contextMenu(forSelectionType: String.self) { ids in
            menu(for: items.filter { ids.contains($0.id) })
        } primaryAction: { ids in
            if let item = items.first(where: { ids.contains($0.id) }) { openItem(item) }
        }
        .sheet(isPresented: Binding(get: { issueFile != nil }, set: { if !$0 { issueFile = nil } })) {
            if let issueFile, let issueSession { IssueSheet(file: issueFile, session: issueSession).environment(model).themed() }
        }
        .alert("Verify \(md5File?.lastPathComponent ?? "")", isPresented: Binding(get: { md5File != nil }, set: { if !$0 { md5File = nil } })) {
            TextField("MD5 from the lab", text: $md5Text)
            Button("Verify") {
                if let file = md5File, let session {
                    model.checksums.verify(file, expected: Checksum.normalized(md5Text), session: session.id, model: model)
                }
                md5File = nil
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { md5File = nil }
        } message: {
            Text("Paste the MD5 checksum the lab shows for this file. GenACGT reads the whole file (about 2 minutes for 50 GB) and says whether it is the same, so you know the download is complete and unchanged. Leave it empty to just compute the file’s MD5.")
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        // As wide as the window gives: columns shrink toward their minimums instead of running off the edge.
        .frame(minWidth: 0, maxWidth: .infinity)
        .font(.own(.caption))
        .scrollDisabled(true)
        .frame(height: CGFloat(max(items.count, 1)) * Self.rowHeight + Self.rowHeight + 8)
        // A new table when the rows themselves change (a file comes or goes, a kit renamed moves every path, a folder opens),
        // not rows removed and inserted into this one: AppKit's update of a table sized to its rows measured the rows again
        // while measuring them ("reentrant operation in its NSTableView delegate", to become an assert). Nothing is lost:
        // the table never scrolls, and columns, sort, and selection are kept outside it. Sizes and dates changing keep it.
        .id(items.map(\.id))
    }

    // MARK: Rows

    /// The lab's entries, then GenACGT's, each group sorted by the chosen column, with open folders' items (sorted the same way) under them.
    private var rows: [SourceRowItem] {
        func items(_ entries: [SourceEntry], level: Int) -> [SourceRowItem] {
            entries.map { entry in
                let (text, problem) = describe(entry)
                let build = entry.isFolder ? nil : rowBuild(entry)
                return SourceRowItem(entry: entry, level: level, contents: build == nil ? text : Self.withoutBuild(text), problem: problem, build: build)
            }
            .sorted(using: sortOrder.isEmpty ? [] : sortOrder)
        }
        func tree(_ entries: [SourceEntry], level: Int) -> [SourceRowItem] {
            items(entries, level: level).flatMap { item in
                [item] + (item.entry.isFolder && open.contains(item.id) ? tree(item.entry.children, level: level + 1) : [])
            }
        }
        return tree(entries, level: 0) + tree(made, level: 0)
    }

    private func nameCell(_ item: SourceRowItem) -> some View {
        HStack(spacing: Space.xs) {
            if item.entry.isFolder {
                Button {
                    if open.contains(item.id) { open.remove(item.id) } else { open.insert(item.id) }
                } label: {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open.contains(item.id) ? 90 : 0)).imageScale(.small)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(item.entry.children.isEmpty)
                .accessibilityLabel(open.contains(item.id) ? "Close \(item.name)" : "Open \(item.name)")
            } else {
                Color.clear.frame(width: 12)
            }
            // Original or Yours first, then the reference the file is on, each in a slot of its own whether a file has them or
            // not, so the signs and names line up below each other.
            ZStack(alignment: .leading) {
                if !item.entry.isFolder { Color.clear.frame(height: 1) }
        // Straight from the lab, untouched: "Original". Your own earlier builds (WGS Extract, say) get no mark.
                // GenACGT's own files are Yours too: made here from the lab's (a CRAM checked against the lab's BAM is the lab's reads).
                if let origin = origin(item.entry) ?? (item.entry.made && !item.entry.isFolder ? (false, ()) : nil) {
                    OriginMark(lab: origin.lab)
                        .help(item.entry.made
                              ? (origin.lab ? "Made here from the lab’s BAM and checked against it, read by read: the same reads, so it counts as the lab’s original."
                                            : "Made here by GenACGT from the lab’s files. It can be made again by running the step again.")
                              : indexTarget(item.entry) != nil
                              ? (origin.lab ? "The index the lab sent with its file. Right-click if GenACGT or you made it."
                                            : "Made on this Mac (GenACGT’s Index run, or by hand). Right-click if the lab sent it.")
                              : origin.lab && Self.isVCF(item.entry) ? "The lab’s VCF, taken as the lab named it (its name, not its header, says it is the lab’s): GenACGT’s own VCFs go to Results. Right-click if it is your own."
                              : origin.lab ? "The lab’s original file, as it came. GenACGT never changes it (only an index may sit next to it). Right-click if it is your own build."
                                           : "Your own earlier build (its header names a tool on a Mac). Right-click if it is the lab’s original.")
                }
            }
            .frame(width: item.entry.isFolder ? nil : 62, alignment: .leading)
            // The file's reference as its icon (37, 38, T2T, 19 in their colors).
            if !item.entry.isFolder {
                ZStack {
                    Color.clear.frame(height: 1)
                    if let build = item.build { BuildTag(build: build, context: "\(item.name): \(item.contents)") }
                }
                .frame(width: 24)
            }
            // What kind of file, in GenACGT's own signs (`FileSign`, 23 December 2026), beside its name as Finder's icons are;
            // Finder's own for a folder and a kind with no sign.
            if !item.entry.isFolder, let sign = sign(item) {
                FileSignView(sign: sign)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.entry.url.path))
                    .resizable()
                    .frame(width: 16, height: 16)
            }
            Text(item.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(isMain(item.entry) || item.entry.isFolder ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            // Marked as a problem (by a check or by you): yellow, with what is wrong; Fix where GenACGT can fix it.
            if !item.entry.made {
                // A FASTQ pair's problem shows on both of its files (kept once, under R1).
                let shown = model.shownIssues(item.entry.url, in: workspace)
                let issues = shown.issues
                if !issues.isEmpty {
                    Label("Problem", systemImage: "exclamationmark.triangle")
                        .warning(.caption, strong: true)
                        .warningPlaque()
                        .fixedSize()  // a narrow column shortens the file's name, not this word
                        .help((shown.keptUnder != item.entry.url ? "A problem of the pair (with \(shown.keptUnder.lastPathComponent)):\n" : "")
                              + issues.map { "• \($0.note) (\($0.at.formatted(date: .abbreviated, time: .omitted)))" }.joined(separator: "\n"))
                    if let workspace, let pair = workspace.pairToFix, pair.files.contains(item.entry.url) {
                        Button("Fix") { model.startRepairPair() }
                            .smallControls(.mini)
                            .disabled(model.runs.isBusy)
                            .help("Fix Pair: write the pair in step into Results (Option-Command-J)")
                    }
                }
            }
        }
        .padding(.leading, CGFloat(item.level) * Space.lg)
    }

    @ViewBuilder
    private func menu(for items: [SourceRowItem]) -> some View {
        if let item = items.first {
            if let input = input(item.entry), workspace?.forensics[input.id] != nil {
                Button("Details…") { model.forensicsInput = input }
            }
            if let input = input(item.entry), input.isAlignment {
                Button("Show File Header") { model.fileHeaderFile = input.files[0]; model.showFileHeader() }
            }
            if input(item.entry) != nil || indexTarget(item.entry) != nil || LabArchive.read(item.entry.url) != nil, !item.entry.isFolder, !item.entry.made, let session {
                Button("Verify MD5…") {
                    md5Text = model.checksums.expected(item.entry.url, in: session) ?? ""
                    md5File = item.entry.url
                }
                .disabled(model.checksums.progress[item.entry.url.path] != nil)
            }
            if let origin = origin(item.entry), let session = session {
                Button(origin.lab ? (input(item.entry) == nil ? "Mark as Made Here" : "Mark as My Own Build") : "Mark as the Lab’s Original") {
                    // A pair keeps one mark, under its R1.
                    if let input = input(item.entry) { model.setOrigin(input, personal: origin.lab, for: session.id) }
                    else { model.setOrigin(of: item.entry.url, personal: origin.lab, for: session.id) }
                }
            }
            if !item.entry.made, !item.entry.isFolder, let session {
                Button("Mark as a Problem…") { issueFile = item.entry.url; issueSession = session.id }
                if !model.shownIssues(item.entry.url, in: workspace).issues.isEmpty {
                    Button("Clear Problem") { model.clearIssues(model.shownIssues(item.entry.url, in: workspace).keptUnder, session: session.id) }
                }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(items.map(\.entry.url)) }
            if let made = made(item.entry), made.main, let delete {
                Divider()
                Button("Delete from Disk…", role: .destructive) { delete(made.record) }
            }
        }
    }

    private func openItem(_ item: SourceRowItem) {
        if let input = input(item.entry), workspace?.forensics[input.id] != nil {
            model.forensicsInput = input
        } else if item.entry.isFolder {
            if open.contains(item.id) { open.remove(item.id) } else { open.insert(item.id) }
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([item.entry.url])
        }
    }

    // MARK: What each file is

    private func input(_ entry: SourceEntry) -> SequencingInput? {
        // The kit's GenACGT folders hold no inputs but the lab's own files lying there (`labFilesInResults`).
        workspace?.inputs.first { $0.files.contains(entry.url) }
    }

    /// Results: the record of the step that made this file, and whether this is its main file or a companion (index, R2, kit card).
    private func made(_ entry: SourceEntry) -> (record: ArtifactRecord, main: Bool)? {
        guard entry.made, let workspace else { return nil }
        let path = entry.url.standardizedFileURL.path
        if let record = workspace.artifacts.first(where: { URL(fileURLWithPath: $0.path).standardizedFileURL.path == path }) { return (record, true) }
        if let record = workspace.artifacts.first(where: { $0.companions.contains { URL(fileURLWithPath: $0).standardizedFileURL.path == path } }) { return (record, false) }
        return nil
    }

    private var session: WGSSession? { workspace.flatMap { ws in model.sessions.first { $0.id == ws.sessionID } } }

    /// A VCF by its name (.vcf, .vcf.gz): the lab's VCFs in Source are taken as the lab's by that alone.
    static func isVCF(_ entry: SourceEntry) -> Bool {
        let name = entry.name.lowercased()
        return name.hasSuffix(".vcf") || name.hasSuffix(".vcf.gz")
    }

    /// Source: whether a sequencing file is the lab's original (its header shows only the lab's tools; FASTQ count as
    /// the lab's unless marked) or your own build. nil for everything else.
    private func origin(_ entry: SourceEntry) -> (lab: Bool, Void)? {
        // In Results only a CRAM checked against the lab's BAM is marked: the lab's reads, so the lab's original.
        // The lab's file lying in a GenACGT folder is an input like any other (`labFilesInResults`): told by its header.
        if entry.made, !isLabFileInResults(entry) { return Pipelines.isLabCopy(entry.url) ? (true, ()) : nil }
        guard let workspace, let session else { return nil }
        if let input = input(entry) { return (!model.isPersonal(input, in: workspace, session: session), ()) }
        // An index of a lab file: the lab's, or built here.
        if let target = indexTarget(entry), workspace.inputs.contains(where: { $0.files.contains(target) }) {
            return (model.indexIsLab(entry.url, of: target, in: workspace, session: session), ())
        }
        // A VCF in Source is the lab's by its name alone (snp-indel.genome.vcf.gz, Sequencing's): GenACGT's own VCFs
        // are written to Results, so none here is made by GenACGT unless it is marked Yours.
        if Self.isVCF(entry) {
            return (session.overrides["origin:" + entry.name] != "personal", ())
        }
        // A chip test's raw data, as the lab sent it.
        if case .chip = TextFileKind.of(entry.url) { return (session.overrides["origin:" + entry.name] != "personal", ()) }
        // A ZIP of sequencing files: how Dante sends FASTQ (GFX0000001_fastqs.zip).
        if let archive = LabArchive.read(entry.url) {
            switch session.overrides["origin:" + entry.name] {
            case "personal": return (false, ())
            case "lab": return (true, ())
            default: return (archive.isLab, ())
            }
        }
        return nil
    }

    /// The BAM, CRAM, or FASTA an index file (x.bam.bai, x.bai, x.cram.crai, x.fa.fai) belongs to, beside it.
    /// The reference a file is on: a lab BAM or CRAM's header, an index's file, what GenACGT recorded for its own, a chip's build.
    private func rowBuild(_ entry: SourceEntry) -> ReferenceBuild? {
        guard let workspace else { return nil }
        func ofInput(_ url: URL) -> ReferenceBuild? {
            guard let input = workspace.inputs.first(where: { $0.files.contains(url) }), let f = workspace.bamForensics(input) else { return nil }
            return f.identity.isHg19 ? .hg19 : f.identity.build.flatMap { ReferenceBuild(text: $0.rawValue) }
        }
        // A BAM or CRAM in the kit's GenACGT folders with no record (the lab's file moved there, a build from before the
        // records): its header, read with the folder's.
        func ofHeader(_ url: URL) -> ReferenceBuild? {
            guard let f = workspace.outputForensics[url.path] else { return nil }
            return f.identity.isHg19 ? .hg19 : f.identity.build.flatMap { ReferenceBuild(text: $0.rawValue) }
        }
        if let build = ofInput(entry.url) { return build }
        if let made = made(entry), ![.fastq, .fastqHG, .lanes].contains(made.record.stage) { return ReferenceBuild(text: made.record.assembly) }
        if let build = ofHeader(entry.url) { return build }
        if let target = indexTarget(entry) {
            return ofInput(target) ?? workspace.artifacts.first { $0.url == target }.flatMap { ReferenceBuild(text: $0.assembly) } ?? ofHeader(target)
        }
        if case .chip(_, let build) = TextFileKind.of(entry.url) { return build.flatMap(ReferenceBuild.init(text:)) }
        if let vcf = workspace.labGenomeVCF, vcf.url == entry.url { return ReferenceBuild(text: vcf.build.short) }
        return nil
    }

    /// Contents without the build the icon shows: "BAM · GRCh37 · Illumina" → "BAM · Illumina", "Index of x.bam (GRCh37)" →
    /// "Index of x.bam". Names inside file names stay.
    static func withoutBuild(_ text: String) -> String {
        let tokens = "GRCh37|GRCh38|hg19|hg38|T2T-CHM13|T2T-hg|T2T|NCBI36"
        var result = text.replacingOccurrences(of: "\\s\\((\(tokens))\\)", with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: " · (\(tokens))(?= ·| \\(|$)", with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: "^(\(tokens)) · ", with: "", options: .regularExpression)
        return result
    }

    /// Where GenACGT's FASTQ came from: "from GFX0000001.bam · GRCh37" (BAM or CRAM turned back into FASTQ),
    /// "the lab's pair, put in step", "candidates picked by minibwa on T2T".
    private func madeFrom(_ record: ArtifactRecord) -> String? {
        guard [.fastq, .fastqHG, .lanes].contains(record.stage), let workspace,
              let run = workspace.runs.first(where: { $0.id == record.runID }) else { return nil }
        switch run.kind {
        case .repair: return "the lab’s pair, put in step"
        case .unalign, .extract:
            guard run.kind == .unalign else { return "candidates picked by minibwa on T2T" }
            let file = run.title.replacingOccurrences(of: "Turn ", with: "").replacingOccurrences(of: " back into FASTQ", with: "")
            return "from \(file)" + (buildOf(file).map { " · \($0)" } ?? "")
        default: return nil
        }
    }

    /// The build of a session file by name: a lab file's header, else what GenACGT recorded when it made it.
    private func buildOf(_ name: String) -> String? {
        guard let workspace else { return nil }
        if let input = workspace.inputs.first(where: { $0.files.contains { $0.lastPathComponent == name } }), let f = workspace.bamForensics(input) {
            return f.identity.isHg19 ? "hg19" : f.identity.build?.short
        }
        return workspace.artifacts.first { $0.url.lastPathComponent == name }?.assembly
    }

    private func indexTarget(_ entry: SourceEntry) -> URL? {
        let name = entry.name.lowercased()
        guard [".bai", ".crai", ".csi", ".fai", ".gzi"].contains(where: name.hasSuffix) else { return nil }
        let base = entry.url.deletingPathExtension()
        return [base, base.appendingPathExtension("bam"), base.appendingPathExtension("cram")].first {
            $0 != entry.url && FileManager.default.fileExists(atPath: $0.path)
        }
    }

    /// The lab's BAM or CRAM (or its index) lying in one of the kit's GenACGT folders (`SessionWorkspace.labFilesInResults`).
    private func isLabFileInResults(_ entry: SourceEntry) -> Bool {
        guard let files = workspace?.labFilesInResults, !files.isEmpty else { return false }
        return files.contains(entry.url) || indexTarget(entry).map(files.contains) == true
    }

    /// The file's sign: by its name; a text by what it holds, a chip's genotypes (the lab's, or made here) or a record.
    private func sign(_ item: SourceRowItem) -> FileSign? {
        guard let sign = FileSign(name: item.name), sign == .record else { return FileSign(name: item.name) }
        if made(item.entry)?.record.stage == .export { return .genotypes }
        if case .chip = TextFileKind.of(item.entry.url) { return .genotypes }
        return sign
    }

    private func isMain(_ entry: SourceEntry) -> Bool { input(entry) != nil || made(entry)?.main == true }

    private func describe(_ entry: SourceEntry) -> (String, Bool) {
        if entry.isFolder { return (folderContents(entry), false) }
        let name = entry.name.lowercased()
        // A BAM or CRAM in the kit's GenACGT folders with no record that is no lab's file (those are inputs, below): a build
        // of yours from before the records. Said by its header, not its extension.
        if let workspace, input(entry) == nil, made(entry) == nil, let f = workspace.outputForensics[entry.url.path] {
            let words = [entry.url.isCRAM ? "CRAM · no record" : "BAM · no record",
                         f.identity.isHg19 ? "hg19" : nil, workspace.fileStatus(entry.url)?.text].compactMap { $0 }
            return (words.joined(separator: " · "), false)
        }
        if let made = made(entry) {
            // A pair reads the same on both lines: "FASTQ R1 of the pair", "FASTQ R2 of the pair".
            let pair = [.fastq, .fastqHG].contains(made.record.stage) && made.record.companions.contains { $0.lowercased().contains("r2.") }
            let kind = made.record.stage == .fastqHG ? "FASTQ-hg (candidates)" : made.record.title
            // One man's Y, split from a mixed sample: Dante_GFX0000002_man1_Y_N-FT269439.bam.
            let stem = made.record.url.deletingPathExtension().lastPathComponent
            if made.record.stage == .yfull, made.main, stem.contains("_man"), let range = stem.range(of: "_Y_") {
                let rest = stem[range.upperBound...].replacingOccurrences(of: "_mt_", with: " · mt ")
                return ("One man from a mixed sample · Y \(rest)?", false)
            }
            if made.record.stage == .yfull, made.main, stem.contains("_woman_mt_") {
                return ("The woman of a mixed sample · mtDNA \(stem.components(separatedBy: "_woman_mt_").last ?? "")?", false)
            }
            if made.main {
                let coverage = made.record.coverage.map { ArtifactNaming.coverageText($0) }
                let status = workspace?.fileStatus(made.record.url)
                let unready = status.map { $0.sort == .queryname || $0.sort == .unsorted || { if case .stale = $0.index { true } else { false } }($0) } ?? false
                // An aligned file says BAM or CRAM: its circle names the build (a GRCh38 build is kept under the stage that once meant GRCh37).
                let title = [.bam37, .bamT2T, .bamLab].contains(made.record.stage) ? (made.record.url.isCRAM ? "CRAM" : "BAM")
                    // An export's file by what it is: the whole genome's VCF or gVCF is no microarray file.
                    : made.record.stage == .export && name.hasSuffix(".g.vcf.gz") ? "Whole-genome gVCF"
                    : made.record.stage == .export && name.hasSuffix("genome.vcf.gz") ? "Whole-genome VCF"
                    : made.record.title
                return ([pair ? "\(kind) R1 of the pair" : title, coverage, status?.text, madeFrom(made.record)].compactMap { $0 }.joined(separator: " · "), unready)
            }
            if pair, name.contains("r2.") { return (["\(kind) R2 of the pair", madeFrom(made.record)].compactMap { $0 }.joined(separator: " · "), false) }
            if name.hasSuffix(".bai") || name.hasSuffix(".crai") || name.hasSuffix(".csi") || name.hasSuffix(".tbi") {
                return ("Index of \(made.record.url.lastPathComponent) (\(made.record.assembly))", false)
            }
            if name.hasSuffix("kitcard.json") { return ("Kit card from before (it moves into the database at launch)", false) }
            if name.contains("singles") { return ("Reads without a mate", false) }
            if name.hasSuffix(".flagstat.txt") { return ("Alignment summary (samtools flagstat)", false) }
            if name.hasSuffix(".markdup.txt") { return ("Duplicates found (samtools markdup)", false) }
        }
        // The lab's whole-genome VCF: what it is, what it is for, and its build (the build icon shows it: rowBuild).
        if let vcf = workspace?.labGenomeVCF, vcf.url == entry.url {
            return ("Lab’s VCF of the whole genome, for health reports · \(vcf.build.short)", false)
        }
        if let input = input(entry), let workspace, workspace.bamForensics(input)?.isUnaligned == true {
            if let packed = Pipelines.packedFASTQ(input.files[0]) {
                return ("FASTQ R1 and R2 of the pair, packed (CRAM 3.1) · unpacks to \(packed.r1) and \(packed.r2), checked", false)
            }
            return ("Reads without alignment (unaligned \(input.kind == .cram ? "CRAM" : "BAM"))", false)
        }
        if let input = input(entry), let workspace {
            let facts = InputFacts(input: input, forensics: workspace.forensics[input.id],
                                   fixedBy: input.isFASTQ ? workspace.latest(.fastq)?.url.lastPathComponent : nil)
            let size = " · \(input.size.formatted(.byteCount(style: .file)))"
            var text = facts.short.replacingOccurrences(of: size, with: "")
            if input.kind == .fastqPair, let index = input.files.firstIndex(of: entry.url) {
                text = text.replacingOccurrences(of: "FASTQ pair", with: "FASTQ R\(index + 1) of the pair")
            }
            // The lab's own word on the lane: when it was read, how many pairs, how clean (its report is in the database).
            if let lane = workspace.lanes[input.id] { text += " · " + lane.summary }
            // The aligner by its own name: DRAGEN, not its maker's (Illumina's DRAGEN also aligns MGI reads).
            if case .bam(let f) = workspace.forensics[input.id], let words = f.aligner?.label.split(separator: " "),
               let aligner = words.first == "Illumina" && words.count > 1 ? words[1] : words.first { text += " · \(aligner)" }
            // Not the sequencer's FASTQ: written back out of a BAM or CRAM elsewhere; which reference it was aligned to is lost.
            if workspace.fastqForensics(input)?.unpackedFromAlignment == true { text += " · unpacked from a BAM (reference unknown)" }
            if let stats = model.statsStore.stats[input.files[0].path], !stats.coversGenome { text += " · Y and MT only" }
            // Sorted and indexed: what reading by region needs. Orange when it can't be (unsorted, a stale index).
            var problem = facts.problem
            if let status = workspace.fileStatus(entry.url) {
                text += " · " + status.text
                if status.sort == .queryname || status.sort == .unsorted { problem = true }
                if case .stale = status.index { problem = true }
            }
            // The MD5 check against the lab's published sum.
            if let fraction = model.checksums.progress[entry.url.path] {
                return (text + " · checking MD5 \(Int(fraction * 100))%", problem)
            }
            if let session, let check = model.checksums.result(entry.url, in: session) {
                switch check.matches {
                case true?: return (text + " · MD5 ✓ matches the lab’s", problem)
                case false?: return (text + " · MD5 differs from the lab’s", true)
                case nil: return (text + " · MD5 \(check.actual.prefix(8))…", problem)
                }
            }
            return (text, problem)
        }
        if name.hasSuffix(".bai") || name.hasSuffix(".crai") || name.hasSuffix(".csi") || name.hasSuffix(".fai") || name.hasSuffix(".gzi") {
            // The lab may publish an index's MD5 too.
            if let session, let check = model.checksums.result(entry.url, in: session) {
                switch check.matches {
                case true?: return (indexContents(entry) + " · MD5 ✓", false)
                case false?: return (indexContents(entry) + " · MD5 differs from the lab’s", true)
                case nil: return (indexContents(entry) + " · MD5 \(check.actual.prefix(8))…", false)
                }
            }
            return (indexContents(entry), false)
        }
        // Raw data of a chip test, a VCF, or a download that went wrong: told by the first lines, not the extension.
        if let kind = TextFileKind.of(entry.url) {
            return (kind == .vcf && FileSign(name: name) == .gvcf ? "gVCF · every position" : kind.description, kind.isBroken)
        }
        if let archive = LabArchive.read(entry.url) {
            var text = "ZIP · " + archive.summary
            if let session, let check = model.checksums.result(entry.url, in: session) {
                switch check.matches {
                case true?: text += " · MD5 ✓ matches the lab’s"
                case false?: return (text + " · MD5 differs from the lab’s", true)
                case nil: text += " · MD5 \(check.actual.prefix(8))…"
                }
            }
            return (text, false)
        }
        if name.hasSuffix(".haplogroups.json") { return ("GenACGT haplogroups", false) }
        if name.hasSuffix(".stats.json") { return ("GenACGT statistics", false) }
        if name.hasSuffix(".log") { return ("What the run did, step by step", false) }
        if name.hasSuffix(".md5") { return ("MD5 checksum", false) }
        let type = UTType(filenameExtension: entry.url.pathExtension)
        // GenACGT's own types (Info.plist.in) are written as they should be read: "SAM Alignment", not "Sam".
        if let type, type.identifier.hasPrefix("com.genacgt."), let own = type.localizedDescription { return (own, false) }
        return (type?.localizedDescription?.capitalized(with: nil) ?? "Document", false)
    }

    /// "Index of GFX0000001.bam (GRCh37)": which file an index belongs to, and the reference that file is aligned to.
    /// x.bam.bai and x.bai both index x.bam; x.cram.crai indexes x.cram; x.fa.fai and x.fa.gz.gzi a FASTA.
    private func indexContents(_ entry: SourceEntry) -> String {
        let folder = entry.url.deletingLastPathComponent()
        let base = entry.url.deletingPathExtension()
        let candidates = [base, base.appendingPathExtension("bam"), base.appendingPathExtension("cram")]
        guard let target = candidates.first(where: { $0 != entry.url && FileManager.default.fileExists(atPath: $0.path) && $0.deletingLastPathComponent() == folder }) else {
            return "Index"
        }
        if let workspace, let input = workspace.inputs.first(where: { $0.files.contains(target) }),
           let forensics = workspace.bamForensics(input) {
            let build = forensics.identity.isHg19 ? "hg19" : forensics.identity.build?.rawValue
            return "Index of \(target.lastPathComponent)" + (build.map { " (\($0))" } ?? "")
        }
        let fasta = ["fa", "fasta", "fna"].contains(target.pathExtension.lowercased()) || target.lastPathComponent.lowercased().contains(".fa")
        return fasta ? "Index of the reference \(target.lastPathComponent)" : "Index of \(target.lastPathComponent)"
    }

    /// What a folder holds, in words.
    private func folderContents(_ entry: SourceEntry) -> String {
        let items = "\(entry.children.count) item\(entry.children.count == 1 ? "" : "s")"
        guard entry.made else { return "Folder · \(items)" }
        if let resultsRoot, entry.url.standardizedFileURL == resultsRoot.standardizedFileURL {
            return "This kit’s results, in \((resultsRoot.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath) · \(items)"
        }
        // GenACGT-FASTQ, 6543210-GenACGT-BAM, or an earlier kit's plain FASTQ, BAM…: the kind is the name's last word.
        switch entry.name.components(separatedBy: "-").last ?? entry.name {
        case "FASTQ": return "Reads: a fixed or joined pair, candidates · \(items)"
        case "BAM": return "Aligned genomes · \(items)"
        case "CRAM": return "Aligned genomes, in half a BAM’s space · \(items)"
        case "Microarray": return "Files for 23andMe, GEDmatch, and others · \(items)"
        case "YFull": return "Haplogroup data: Y and MT, for YFull and sites like it · \(items)"
        case "logs": return "What each run did, step by step · \(items)"
        default: return "Folder · \(items)"
        }
    }

    private func help(_ item: SourceRowItem) -> String {
        if let session, let check = model.checksums.result(item.entry.url, in: session) {
            let lab = model.checksums.expected(item.entry.url, in: session)
            return "MD5 of the file: \(check.actual)\nThe lab’s: \(lab ?? "not given")\n\n" + (check.matches == false
                ? "They differ: the download is incomplete or damaged. Download it again before building from it."
                : check.matches == true ? "They match: the file is exactly what the lab sent." : "Right-click › Verify MD5… to compare it with the lab’s.")
        }
        if let input = input(item.entry), let workspace {
            return InputFacts(input: input, forensics: workspace.forensics[input.id],
                              fixedBy: input.isFASTQ ? workspace.latest(.fastq)?.url.lastPathComponent : nil).summary
                + "\n\nDouble-click for how the file was made."
        }
        return item.entry.url.path
    }
}

/// A ZIP in Source that holds sequencing files: how some labs deliver (Dante's GFX0000001_fastqs.zip holds R1 and
/// R2). Read from its table of contents (zipinfo reads the central directory only), off the main thread, once per size.
/// A file iCloud keeps only in the cloud (dataless) is never opened: that would download it; its name tells instead.
nonisolated struct LabArchive: Sendable, Equatable {
    var names: [String]
    /// Not on this Mac (iCloud keeps it in the cloud): known by its name only.
    var inCloud = false

    /// "FASTQ R1 and R2 inside", "BAM inside", "23andMe file inside".
    var summary: String {
        let lower = names.map { $0.lowercased() }
        if inCloud { return (isLab ? "sequencing files" : "files") + " · in iCloud, not downloaded" }
        let fastq = lower.filter(Self.isFASTQ)
        if !fastq.isEmpty {
            let mates = Set(fastq.map { InputScanner.mateKey(URL(fileURLWithPath: $0)).1 })
            return mates == [1, 2] ? "FASTQ R1 and R2 inside" : "FASTQ inside (\(fastq.count) file\(fastq.count == 1 ? "" : "s"))"
        }
        if lower.contains(where: { $0.hasSuffix(".cram") }) { return "CRAM inside" }
        if lower.contains(where: { $0.hasSuffix(".bam") }) { return "BAM inside" }
        if lower.contains(where: { $0.hasSuffix(".vcf.gz") || $0.hasSuffix(".vcf") }) { return "VCF inside" }
        return "\(names.count) file\(names.count == 1 ? "" : "s") inside"
    }

    /// The lab's own ZIP of reads or alignments; a microarray export (WGS Extract's _23andMe_V5.zip, _CombinedKit.zip)
    /// is yours.
    var isLab: Bool {
        let lower = names.map { $0.lowercased() }
        if inCloud {
            return lower.contains { name in ["fastq", "_fq", ".fq", "bam", "cram", "vcf"].contains { name.contains($0) } && !name.contains("23andme") && !name.contains("combinedkit") }
        }
        return lower.contains { Self.isFASTQ($0) || $0.hasSuffix(".bam") || $0.hasSuffix(".cram") || $0.hasSuffix(".vcf.gz") }
    }

    private static func isFASTQ(_ name: String) -> Bool {
        InputScanner.fastqSuffixes.contains { name.hasSuffix("." + $0) } || name.hasSuffix(".ora")
    }

    /// What is known of a ZIP: nil until read (and for anything but a ZIP with files in it). The table redraws when
    /// a read finishes.
    @MainActor static func read(_ url: URL) -> LabArchive? {
        guard url.pathExtension.lowercased() == "zip" else { return nil }
        return ArchiveStore.shared.archive(url)
    }

    /// Kept only in iCloud: the file's flags say so (SF_DATALESS), without touching its data.
    static func isDataless(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return info.st_flags & UInt32(SF_DATALESS) != 0
    }

    /// Whether it holds reads or alignments GenACGT would read once unpacked (not a VCF or a microarray export).
    var holdsReads: Bool {
        !inCloud && names.map { $0.lowercased() }.contains { Self.isFASTQ($0) || $0.hasSuffix(".bam") || $0.hasSuffix(".cram") }
    }

    /// The ZIPs in Source and the folders in it (the lab's folder a kit's files were put into) that hold reads, each with
    /// what it holds. A ZIP iCloud keeps in the cloud is never opened.
    static func packedReads(in folder: URL) -> [URL: LabArchive] {
        let fm = FileManager.default
        func zips(_ dir: URL, depth: Int) -> [URL] {
            let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            return items.flatMap { url -> [URL] in
                if url.pathExtension.lowercased() == "zip" { return [url] }
                let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                guard isFolder, depth > 0, !InputScanner.isResultsFolderName(url.lastPathComponent),
                      !InputScanner.isWorkFolderName(url.lastPathComponent) else { return [] }
                return zips(url, depth: depth - 1)
            }
        }
        var found: [URL: LabArchive] = [:]
        for zip in zips(folder, depth: 1) where !isDataless(zip) {
            if let archive = list(zip), archive.holdsReads { found[zip] = archive }
        }
        return found
    }

    static func list(_ url: URL) -> LabArchive? {
        if isDataless(url) { return LabArchive(names: [url.lastPathComponent], inCloud: true) }
        guard let data = SystemTool.output("/usr/bin/zipinfo", ["-1", url.path]) else { return nil }
        let names = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init).filter { !$0.hasSuffix("/") }
        return names.isEmpty ? nil : LabArchive(names: names)
    }
}

/// ZIP contents read in the background, by path and size.
@MainActor @Observable
final class ArchiveStore {
    static let shared = ArchiveStore()
    private var known: [String: LabArchive?] = [:]
    @ObservationIgnored private var reading: Set<String> = []

    func archive(_ url: URL) -> LabArchive? {
        let key = url.path + "|" + String(InputScanner.size(url))
        if let value = known[key] { return value }
        if !reading.contains(key) {
            reading.insert(key)
            Task {
                let found = await Task.detached(priority: .utility) { LabArchive.list(url) }.value
                known[key] = .some(found)
                reading.remove(key)
            }
        }
        return nil
    }
}

/// What a small text file in Source is, from its first lines: chip raw data (23andMe, AncestryDNA, MyHeritage, FTDNA),
/// a VCF, or an error page saved under a data file's name (an expired download link). Read once per size.
nonisolated enum TextFileKind: Sendable, Equatable {
    case chip(String, build: String?), vcf, errorPage

    var description: String {
        switch self {
        case .chip(let name, let build): "\(name) raw data" + (build.map { " · \($0)" } ?? "") + (name == "Genotek" ? " (VCF)" : "")
        case .vcf: "VCF · variants"
        case .errorPage: "Not data: an error page from the download (the link had expired?). Download it again."
        }
    }

    var isBroken: Bool { self == .errorPage }

    @MainActor private static var cache: [String: TextFileKind?] = [:]

    @MainActor static func of(_ url: URL) -> TextFileKind? {
        let ext = url.pathExtension.lowercased()
        guard ["txt", "csv", "tsv", "vcf", "xml", "gz"].contains(ext), !url.lastPathComponent.lowercased().contains(".fastq"),
              !url.lastPathComponent.lowercased().hasSuffix(".fq.gz") else { return nil }
        // Kept only in iCloud: reading its first lines would download it, and hold the window until it came. Told when it is here.
        guard !LabArchive.isDataless(url) else { return nil }
        let key = url.path + "|" + String(InputScanner.size(url))
        if let known = cache[key] { return known }
        var kind: TextFileKind?
        if ext != "gz" || url.lastPathComponent.lowercased().hasSuffix(".vcf.gz"), let handle = try? FileHandle(forReadingFrom: url) {
            let data = (try? handle.read(upToCount: 4096)) ?? Data()
            try? handle.close()
            let head = ext == "gz" ? "" : String(decoding: data, as: UTF8.self)
            let lower = head.lowercased()
            if lower.hasPrefix("<?xml") || lower.hasPrefix("<error") || lower.contains("<code>accessdenied") || lower.contains("x-amz-") {
                kind = .errorPage
            } else if lower.contains("generated by 23andme") {
                kind = .chip("23andMe", build: lower.contains("build 37") ? "GRCh37" : lower.contains("build 36") ? "NCBI36" : nil)
            } else if lower.contains("ancestrydna") {
                kind = .chip("AncestryDNA", build: lower.contains("build 37") ? "GRCh37" : nil)
            } else if lower.contains("myheritage") {
                kind = .chip("MyHeritage", build: lower.contains("build 37") || lower.contains("grch37") ? "GRCh37" : nil)
            } else if lower.hasPrefix("rsid,chromosome,position,result") || lower.contains("\"rsid\",\"chromosome\"") {
                kind = .chip("FTDNA", build: "GRCh37")
            } else if lower.hasPrefix("##fileformat=vcf"), lower.contains("##source=genotek") {
                // Genotek's chip results as a VCF (hg19; its chrM is hg19's Yoruba sequence, not rCRS).
                kind = .chip("Genotek", build: lower.contains("reference=hg19") ? "hg19" : nil)
            } else if lower.hasPrefix("##fileformat=vcf") || ext == "gz" {
                kind = .vcf
            }
        }
        cache[key] = .some(kind)
        return kind
    }
}
