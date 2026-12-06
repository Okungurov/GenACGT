import Foundation

/// The kits database as a spreadsheet: what GenACGT knows about each kit, laid out so a person can read it, sort it, and
/// send it. Sheets: Kits (one row per kit, every fact of its card), Facts (each fact with where it came from), Lanes
/// (what the sequencing centre's own files say about each lane), Files (what GenACGT made), Runs (what it ran), and, with names, History.
///
/// A kit's name, the person, folder paths, and the history's text name people and files: they are left out unless asked for
/// (`includeNames`), and a kit is then labelled by its kit ID. Nothing is sent anywhere: the file is written where the person chooses.
public enum KitsTable {
    public struct Options: Sendable, Equatable {
        public var includeNames = false
        public init(includeNames: Bool = false) { self.includeNames = includeNames }
    }

    public static func sheets(vault: SessionVault, options: Options = Options(), now: Date = .now) throws -> [XLSXWriter.Sheet] {
        let sessions = try vault.allSessions().sorted { $0.createdAt < $1.createdAt }
        let names = labels(for: sessions, includeNames: options.includeNames)
        func day(_ date: Date?) -> XLSXWriter.Cell { date.map { .text(stamp($0)) } ?? .empty }

        // Kits: the card's facts as columns, then counts.
        let keys = KitCard.Key.allCases.filter { options.includeNames || $0 != .person }
        let numeric: [(title: String, key: KitCard.Key)] = [("Coverage (x)", .coverage), ("Y coverage (x)", .yCoverage), ("Read pairs (number)", .readPairs), ("Read length (bp)", .readLength), ("Size (GB)", .size)]
        var kitRows: [[XLSXWriter.Cell]] = [], factRows: [[XLSXWriter.Cell]] = [], laneRows: [[XLSXWriter.Cell]] = []
        var fileRows: [[XLSXWriter.Cell]] = [], runRows: [[XLSXWriter.Cell]] = [], historyRows: [[XLSXWriter.Cell]] = []
        for session in sessions {
            let label = names[session.id] ?? ""
            let card = session.kitCard ?? KitCard()
            let artifacts = try vault.artifacts(for: session.id)
            let runs = try vault.runs(for: session.id)
            let events = try vault.events(for: session.id)
            var row: [XLSXWriter.Cell] = [.text(label)]
            if options.includeNames { row.append(.text(session.name)) }
            for key in keys { row.append(.guess(key == .kitID || key == .sample ? card[key] : nil).orText(card[key])) }
            for (_, key) in numeric { row.append(number(card[key]).map { .number($0) } ?? .empty) }
            row += [.number(Double(artifacts.filter { !$0.isDeleted }.count)), .number(Double(runs.count)),
                    .number(Double(runs.filter { $0.status == .succeeded }.count)), .number(Double(events.count)), day(session.createdAt), day(session.updatedAt)]
            if options.includeNames {
                row.append(.text(session.folders[.input]?.url.path ?? ""))
                row.append(.text(session.kitResultsFolder?.path ?? ""))
            }
            kitRows.append(row)
            for fact in card.sorted where options.includeNames || fact.key != .person {
                factRows.append([.text(label), .text(fact.key.title), .text(fact.value), .text(fact.source), fact.tree.map { .text($0) } ?? .empty])
            }
            if let source = session.folders[.input]?.url.path {
                for (_, _, data) in try vault.fileResults(kind: "lane", under: source) {
                    guard let lane = try? JSONDecoder().decode(LaneRecord.self, from: data) else { continue }
                    laneRows.append(laneRow(lane, label: label))
                }
            }
            for artifact in artifacts {
                fileRows.append([.text(label), .text(artifact.stage.shortTitle), .text(artifact.assembly), .text(URL(fileURLWithPath: artifact.path).lastPathComponent),
                                 .number((Double(artifact.size) / 1e9 * 100).rounded() / 100), artifact.coverage.map { .number(($0 * 10).rounded() / 10) } ?? .empty,
                                 day(artifact.createdAt), artifact.isDeleted ? .text("deleted") : .empty])
            }
            for run in runs.sorted(by: { $0.startedAt < $1.startedAt }) {
                let minutes = run.finishedAt.map { ($0.timeIntervalSince(run.startedAt) / 60 * 10).rounded() / 10 }
                runRows.append([.text(label), .text(run.kind.rawValue), .text(run.title), .text(run.status.rawValue), day(run.startedAt), day(run.finishedAt),
                                minutes.map { .number($0) } ?? .empty, .text(String(run.message.prefix(300)))])
            }
            if options.includeNames {
                for event in events.sorted(by: { $0.at < $1.at }) {
                    historyRows.append([.text(label), day(event.at), .text(event.kind.rawValue), .text(event.title), .text(String(event.detail.prefix(500)))])
                }
            }
        }
        var kitHeader = ["Kit"] + (options.includeNames ? ["Name"] : []) + keys.map(\.title) + numeric.map(\.title)
        kitHeader += ["Files", "Runs", "Runs succeeded", "History lines", "Created", "Updated"] + (options.includeNames ? ["Source folder", "Results folder"] : [])
        var result = [
            XLSXWriter.Sheet(name: "Kits", header: kitHeader, rows: kitRows),
            XLSXWriter.Sheet(name: "Facts", header: ["Kit", "Fact", "Value", "Where it came from", "Tree"], rows: factRows),
            XLSXWriter.Sheet(name: "Lanes", header: laneHeader, rows: laneRows),
            XLSXWriter.Sheet(name: "Files", header: ["Kit", "Kind", "Assembly", "File", "Size (GB)", "Coverage (x)", "Made", "State"], rows: fileRows),
            XLSXWriter.Sheet(name: "Runs", header: ["Kit", "Kind", "Title", "Result", "Started", "Finished", "Minutes", "Message"], rows: runRows),
        ]
        result += HaplogroupTable.sheets(calls: try HaplogroupTable.calls(vault: vault, sessions: sessions, labels: names))
        if options.includeNames {
            result.append(XLSXWriter.Sheet(name: "History", header: ["Kit", "When", "Kind", "Title", "Detail"], rows: historyRows))
        }
        result.append(about(sessions: sessions.count, lanes: laneRows.count, options: options, now: now))
        return result
    }

    public static func write(vault: SessionVault, to url: URL, options: Options = Options()) throws {
        try XLSXWriter(sheets: sheets(vault: vault, options: options)).write(to: url)
    }

    // MARK: Pieces

    static let laneHeader = ["Kit", "Flow cell", "Lane", "Library", "Machine", "Run began", "Written", "Position", "Barcode set", "Sequence type", "Recipe", "Instrument software",
                             "Sequencing cartridge", "Read pairs", "Read length (bp)", "Bases per mate", "Q10 (%)", "Q20 (%)", "Q30 (%)", "GC (%)", "N (%)", "Estimated error (%)",
                             "Delivered", "Delivery bytes", "Lab path", "MD5 of R1", "MD5 of R2"]

    static func laneRow(_ lane: LaneRecord, label: String) -> [XLSXWriter.Cell] {
        func text(_ v: String?) -> XLSXWriter.Cell { v.map { .text($0) } ?? .empty }
        func num(_ v: Double?) -> XLSXWriter.Cell { v.map { .number($0) } ?? .empty }
        let sums = lane.md5.sorted { $0.key < $1.key }.map(\.value)
        return [.text(label), .text(lane.flowCell), .text(lane.lane), text(lane.library), text(lane.machineID), text(lane.runStart), text(lane.written), text(lane.flowCellPosition),
                text(lane.barcodeSet), text(lane.sequenceType), text(lane.recipeVersion), text(lane.softwareVersion), text(lane.sequencingCartridge),
                num(lane.reads.map(Double.init)), num(lane.readLength.map(Double.init)), num(lane.bases.map(Double.init)), num(lane.q10Percent), num(lane.q20Percent), num(lane.q30Percent),
                num(lane.gcPercent), num(lane.nPercent), num(lane.estimatedErrorPercent), text(lane.deliveryEnd), num(lane.deliveryBytes.map(Double.init)), text(lane.labPath),
                text(sums.first), text(sums.count > 1 ? sums[1] : nil)]
    }

    /// Kit names: the kit ID when names are left out (a number for a kit with none), the session's name otherwise.
    static func labels(for sessions: [WGSSession], includeNames: Bool) -> [UUID: String] {
        var used = Set<String>(), result: [UUID: String] = [:]
        for (index, session) in sessions.enumerated() {
            var label = includeNames ? session.name : (session.kitCard?[.kitID] ?? session.kitID ?? "Kit \(index + 1)")
            if label.isEmpty { label = "Kit \(index + 1)" }
            if used.contains(label) { label += " (\(index + 1))" }
            used.insert(label)
            result[session.id] = label
        }
        return result
    }

    /// "about 74.0x" -> 74; "764,484,661" -> 764484661; "182.49 GB" -> 182.49; "150 bp" -> 150; nil for anything else.
    static func number(_ value: String?) -> Double? {
        guard var text = value?.lowercased() else { return nil }
        for word in ["about ", ",", " gb", " bp", "x", " mb", " tb"] { text = text.replacingOccurrences(of: word, with: "") }
        return Double(text.trimmingCharacters(in: .whitespaces))
    }

    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB"); f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    static func about(sessions: Int, lanes: Int, options: Options, now: Date) -> XLSXWriter.Sheet {
        let lines: [(String, String)] = [
            ("Made by", "GenACGT, on \(stamp(now))"),
            ("Kits", "\(sessions)"),
            ("Lanes with the lab's own files", "\(lanes)"),
            ("Names", options.includeNames ? "Included: kit names, the person, folders, and each kit's history." : "Left out: kits are labelled by kit ID; no person, no folders, no history."),
            ("Kits sheet", "One row per kit: every fact of its card (Kit ID, lab, test, coverage, haplogroups…), then numbers made from them for sorting."),
            ("Facts sheet", "The same facts, one per row, each with where it came from (file name, read names, the lab's report, a measurement, typed by hand)."),
            ("Lanes sheet", "What the sequencing centre's own files say about each lane: machine, when the run began, library barcode, read pairs, Q30, GC, and the lab's file sums."),
            ("Files sheet", "What GenACGT made for each kit: FASTQ, BAM, CRAM, microarray files, the cut for YFull."),
            ("Runs sheet", "Every run GenACGT made for each kit and how it ended."),
            ("Haplogroups sheet", "Every Y and mtDNA call kept for each kit: YFull's branch and the path to it, the other tree's name, derived and ancestral markers, ages, the tree's version, the file and build it was read on, and which call stands for the kit."),
            ("Branches sheet", "The branches more than one kit is on, and each kit's own: which kits belong together."),
            ("Relatives sheet", "For every pair of kits, the deepest branch they share."),
            ("Privacy", "Everything here comes from this Mac's database. Nothing was sent anywhere; this file is yours to share or not."),
        ]
        return XLSXWriter.Sheet(name: "About", header: ["Item", "What it is"], rows: lines.map { [.text($0.0), .text($0.1)] })
    }
}

private extension XLSXWriter.Cell {
    /// A text cell, or this cell when it holds something (IDs stay text, so their leading zeros stay).
    func orText(_ value: String?) -> XLSXWriter.Cell {
        guard let value, !value.isEmpty else { return .empty }
        if case .empty = self { return .text(value) }
        return .text(value)
    }
}
