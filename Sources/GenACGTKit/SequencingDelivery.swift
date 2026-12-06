import Foundation

/// What a sequencing centre's delivery says about each lane, read from the small files beside the reads. MGI's
/// (Biocampus: BGI's data warehouse, DNBSEQ-T7) is the first: per lane folder `E250000001_L01/` it sends
///   - `<sample>-<flow cell>_<lane>_<library>.report.html`: the Zebra report, with the sequencer's own run table (machine,
///     start, cartridges, flow cell position, barcode set, recipe) and the read statistics;
///   - `<…>_1.fq.fqStat.txt` and `_2`: reads, bases, N, GC, Q10, Q20, Q30, estimated error, and each cycle's composition;
///   - `<…>.fq.gz.md5.txt`: the lab's sum for each file;
/// and beside the folder `E250000001_L01.txt` (machine, flow cell, lane, sample, read type, when it was read) and, once
/// in the delivery's top folder, `finished.txt` (where the lab kept it, when it began and ended, how many bytes).
/// Exact read counts replace the estimate made from file sizes (which was 4% under on a kit of two runs); the run
/// dates tell when each lane was sequenced, not when the files were downloaded.
public struct LaneRecord: Codable, Sendable, Equatable {
    public var flowCell: String
    public var lane: String
    /// The lab's sample number, padded: 000006543210.
    public var sample: String
    /// The library barcode in the file names: UDB-401.
    public var library: String?
    public var machineID: String?
    public var platform: String?
    /// "PE150+10+10": paired, 150 bases, 10 + 10 of barcode.
    public var sequenceType: String?
    public var recipeVersion: String?
    public var softwareVersion: String?
    public var reportSoftware: String?
    /// "UDB385_480" or "UDB_setABCD": the barcode set the run used.
    public var barcodeSet: String?
    public var flowCellPosition: String?
    public var sequencingCartridge: String?
    public var cleaningCartridge: String?
    /// The day and time the sequencer started ("2024-11-11 11:49:12"), from the run table.
    public var runStart: String?
    /// When the lane was written out ("2024-11-13 01:30:10"), from the lane's own file.
    public var written: String?
    /// "PE" or "SE".
    public var readType: String?
    /// Reads in each mate's file (read pairs), bases in each, and N bases, GC, and quality shares of both mates.
    public var reads: Int?
    public var readLength: Int?
    public var bases: Int?
    public var nPercent: Double?
    public var gcPercent: Double?
    public var q10Percent: Double?
    public var q20Percent: Double?
    public var q30Percent: Double?
    public var estimatedErrorPercent: Double?
    /// finished.txt: where the lab kept the data, when it began and ended, and how many bytes it holds.
    public var labPath: String?
    public var deliveryStart: String?
    public var deliveryEnd: String?
    public var deliveryBytes: Int64?
    /// The lab's sums for this lane's files, by file name.
    public var md5: [String: String] = [:]

    public var id: String { flowCell + "_" + lane }
    /// "2024-11-11".
    public var runDay: String? { runStart.map { String($0.prefix(10)) } }

    /// One line for a row: "lane L01 · read 2024-11-11 · 69.5M pairs · Q30 93.1% · R2100000000002".
    public var summary: String {
        var parts = ["lane \(lane)"]
        if let runDay { parts.append("read \(runDay)") }
        if let reads { parts.append(reads >= 1_000_000 ? String(format: "%.1fM pairs", Double(reads) / 1e6) : "\(reads) pairs") }
        if let q30Percent { parts.append(String(format: "Q30 %.1f%%", q30Percent)) }
        if let machineID { parts.append(machineID) }
        return parts.joined(separator: " · ")
    }
}

public enum SequencingDelivery {
    /// The lane that `r1` (the first mate's file, inside the lane's folder) belongs to, or nil when no report or
    /// statistics file sits beside it.
    public static func lane(for r1: URL) -> LaneRecord? {
        let folder = r1.deletingLastPathComponent()
        let name = r1.lastPathComponent
        guard let parts = nameParts(name) else { return nil }
        let stem = parts.stem
        let report = folder.appending(path: "\(stem).report.html")
        let stats1 = folder.appending(path: name.replacingOccurrences(of: ".fq.gz", with: ".fq.fqStat.txt"))
        let stats2 = URL(fileURLWithPath: stats1.path.replacingOccurrences(of: "_1.fq.fqStat.txt", with: "_2.fq.fqStat.txt"))
        let fm = FileManager.default
        guard fm.fileExists(atPath: report.path) || fm.fileExists(atPath: stats1.path) else { return nil }
        var record = LaneRecord(flowCell: parts.flowCell, lane: parts.lane, sample: parts.sample, library: parts.library)
        if let text = read(report, limit: 1 << 20) { apply(reportHTML: text, to: &record) }
        if let text = read(stats1, limit: 4096) { apply(fqStat: text, to: &record) }
        if record.q30Percent == nil, let text = read(stats2, limit: 4096) { apply(fqStat: text, to: &record) }
        // The lane's own line, in the folder above ("E250000001_L01.txt"), and the delivery's finished list, a level or two up.
        let lines = folder.deletingLastPathComponent()
        if let text = read(lines.appending(path: "\(parts.flowCell)_\(parts.lane).txt"), limit: 4096) { apply(laneLine: text, to: &record) }
        for up in [lines, lines.deletingLastPathComponent()] {
            if let text = read(up.appending(path: "finished.txt"), limit: 65536), apply(finished: text, to: &record) { break }
        }
        for mate in [name, name.replacingOccurrences(of: "_1.fq.gz", with: "_2.fq.gz")] {
            if let text = read(folder.appending(path: mate + ".md5.txt"), limit: 256),
               let sum = text.split(whereSeparator: { " \t\n".contains($0) }).first, sum.count == 32 {
                record.md5[mate] = String(sum).lowercased()
            }
        }
        return record
    }

    /// The lab's small files that describe the lane of `r1` and nothing else (the report, both mates' statistics and sums,
    /// the lane's own line), as found. `finished.txt` describes the whole delivery: `finishedFile(for:)`.
    public static func companionFiles(for r1: URL) -> [URL] {
        let folder = r1.deletingLastPathComponent()
        let name = r1.lastPathComponent
        guard let parts = nameParts(name) else { return [] }
        let mate2 = name.replacingOccurrences(of: "_1.fq.gz", with: "_2.fq.gz")
        let candidates = [folder.appending(path: "\(parts.stem).report.html")]
            + [name, mate2].flatMap { [folder.appending(path: $0.replacingOccurrences(of: ".fq.gz", with: ".fq.fqStat.txt")), folder.appending(path: $0 + ".md5.txt")] }
            + [folder.deletingLastPathComponent().appending(path: "\(parts.flowCell)_\(parts.lane).txt")]
        return candidates.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The delivery's finished.txt, a level or two above the lane's folder.
    public static func finishedFile(for r1: URL) -> URL? {
        let lines = r1.deletingLastPathComponent().deletingLastPathComponent()
        return [lines, lines.deletingLastPathComponent()].map { $0.appending(path: "finished.txt") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Whether a lane's record holds what its files said, so the files can go: the counts, the run, and a sum for each mate
    /// the lab sent one for.
    public static func isComplete(_ record: LaneRecord, for r1: URL) -> Bool {
        guard record.reads != nil, record.q30Percent != nil, record.runStart != nil else { return false }
        let name = r1.lastPathComponent
        for mate in [name, name.replacingOccurrences(of: "_1.fq.gz", with: "_2.fq.gz")] {
            let hasFile = FileManager.default.fileExists(atPath: r1.deletingLastPathComponent().appending(path: mate + ".md5.txt").path)
            if hasFile && record.md5[mate] == nil { return false }
        }
        return true
    }

    /// "000006543210-E250000001_L01_UDB-401_1.fq.gz" -> sample, flow cell, lane, library, and the name without its mate and extension.
    static func nameParts(_ name: String) -> (sample: String, flowCell: String, lane: String, library: String?, stem: String)? {
        guard let m = name.firstMatch(of: /^(\d{12})-([A-Z0-9]+)_(L\d+)(?:_([A-Za-z0-9\-]+?))?_[12]\.fq\.gz$/) else { return nil }
        let stem = "\(m.1)-\(m.2)_\(m.3)" + (m.4.map { "_\($0)" } ?? "")
        return (String(m.1), String(m.2), String(m.3), m.4.map(String.init), stem)
    }

    private static func read(_ url: URL, limit: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: limit)).map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: The report's tables

    /// A table the report page holds as a JavaScript list of rows: `var bioTable = [['Category', 'Value'], ['Machine ID', 'R2…']];`.
    static func table(named name: String, in html: String) -> [[String]] {
        guard let start = html.range(of: "var \(name) = [[") else { return [] }
        let rest = html[start.upperBound...]
        guard let end = rest.range(of: "]];") else { return [] }
        let body = "[" + rest[..<end.lowerBound]
        return body.components(separatedBy: "], [").map { row in
            row.matches(of: /'([^']*)'/).map { String($0.1) }
        }.filter { !$0.isEmpty }
    }

    static func apply(reportHTML html: String, to record: inout LaneRecord) {
        if let m = html.firstMatch(of: /var platform = "([^"]*)"/) { record.platform = String(m.1) }
        let bio = Dictionary(table(named: "bioTable", in: html).filter { $0.count >= 2 }.map { ($0[0], $0[1]) }, uniquingKeysWith: { first, _ in first })
        let summary = Dictionary(table(named: "summaryTable", in: html).filter { $0.count >= 2 }.map { ($0[0], $0[1]) }, uniquingKeysWith: { first, _ in first })
        func value(_ table: [String: String], _ key: String) -> String? { table[key].flatMap { $0.isEmpty ? nil : $0 } }
        record.machineID = value(bio, "Machine ID")
        record.sequenceType = value(bio, "Sequence Type")
        record.recipeVersion = value(bio, "Recipe Version")
        record.softwareVersion = value(bio, "ISW Version")
        record.barcodeSet = value(bio, "Barcode Type")
        record.flowCellPosition = value(bio, "Flow Cell Pos")
        record.sequencingCartridge = value(bio, "Sequencing Cartridge ID")
        record.cleaningCartridge = value(bio, "Cleaning Cartridge ID")
        if let day = value(bio, "Sequence Start Date") { record.runStart = day + (value(bio, "Sequence Start Time").map { " " + $0 } ?? "") }
        record.reportSoftware = value(summary, "SoftwareVersion")
        // The read statistics of both mates: the last row of the table ("read total").
        let fq = table(named: "fqTable", in: html)
        if let header = fq.first, let total = fq.first(where: { $0.first == "read total" }) {
            func column(_ name: String) -> Double? { header.firstIndex(of: name).flatMap { $0 < total.count ? Double(total[$0]) : nil } }
            record.nPercent = column("N%"); record.gcPercent = column("GC%")
            record.q10Percent = column("Q10%"); record.q20Percent = column("Q20%"); record.q30Percent = column("Q30%")
            record.estimatedErrorPercent = column("EstErr%")
        }
        if let first = fq.first(where: { $0.first == "read1" }), let header = fq.first, let i = header.firstIndex(of: "ReadNum"), i < first.count {
            record.reads = Int(first[i])
            if let b = header.firstIndex(of: "BaseNum"), b < first.count, let bases = Int(first[b]), let reads = record.reads, reads > 0 { record.readLength = bases / reads }
        }
    }

    /// fqStat.txt: "#ReadNum\t42847986", "#BaseNum\t6427197900", "#row_readLen\t150", "#GC%\t41.23", "#Q30%\t91.63"…
    static func apply(fqStat text: String, to record: inout LaneRecord) {
        var fields: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("#") {
            let parts = line.dropFirst().split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if parts.count >= 2 { fields[parts[0]] = parts[1] }
        }
        if let reads = fields["ReadNum"].flatMap(Int.init) { record.reads = record.reads ?? reads }
        if let length = fields["row_readLen"].flatMap(Int.init) { record.readLength = record.readLength ?? length }
        if let bases = fields["BaseNum"].flatMap(Int.init) { record.bases = bases }
        // The report's figures are both mates together; fqStat's are this mate's: only filled when the report gave none.
        if record.gcPercent == nil { record.gcPercent = fields["GC%"].flatMap(Double.init) }
        if record.q10Percent == nil { record.q10Percent = fields["Q10%"].flatMap(Double.init) }
        if record.q20Percent == nil { record.q20Percent = fields["Q20%"].flatMap(Double.init) }
        if record.q30Percent == nil { record.q30Percent = fields["Q30%"].flatMap(Double.init) }
        if record.estimatedErrorPercent == nil { record.estimatedErrorPercent = fields["EstErr%"].flatMap(Double.init) }
        if record.nPercent == nil, let n = fields["N_Count"] { record.nPercent = n.split(separator: "\t").last.flatMap { Double($0) }.map { $0 * 100 } }
    }

    /// "R2100000000001\tE250000001\tL01\t000006543210\tNULL\tNULL\tPE\t2024-11-13_01:30:10\tNoMapping"
    static func apply(laneLine text: String, to record: inout LaneRecord) {
        guard let line = text.split(whereSeparator: \.isNewline).first else { return }
        let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        if f.count > 6, f[6] == "PE" || f[6] == "SE" { record.readType = f[6] }
        if f.count > 7, let m = f[7].firstMatch(of: /(\d{4}-\d{2}-\d{2})_(\d{2}:\d{2}:\d{2})/) { record.written = "\(m.1) \(m.2)" }
        if record.machineID == nil, let id = f.first, id.hasPrefix("R"), id.count > 8 { record.machineID = id }
    }

    /// "E250000002\tL01\t000006543210\t000006543210\t/DW/Data1/000005/000006543210\tNULL\t2026-04-19_05:14:23\t2026-04-21_21:26:39\t158609162608":
    /// the line of this lane; true when it was there.
    @discardableResult
    static func apply(finished text: String, to record: inout LaneRecord) -> Bool {
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 9, f[0] == record.flowCell, f[1] == record.lane else { continue }
            record.labPath = f[4] == "NULL" ? nil : f[4]
            func when(_ s: String) -> String? { s.firstMatch(of: /(\d{4}-\d{2}-\d{2})_(\d{2}:\d{2}:\d{2})/).map { "\($0.1) \($0.2)" } }
            record.deliveryStart = when(f[6]); record.deliveryEnd = when(f[7])
            record.deliveryBytes = Int64(f[8])
            return true
        }
        return false
    }
}
