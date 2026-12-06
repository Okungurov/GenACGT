import Foundation

/// A lab's own text report beside a kit (the ancient-DNA lab ДНК-Наследие writes brg3.txt: how the DNA was extracted, the library
/// and its hybridisation capture, the sequencer, the reads before and after trimming, the damage that shows the DNA is old, and
/// the lab's own Y and mtDNA haplogroups). Read when a kit opens; what it says goes into the kit's card as the lab's words, never
/// as GenACGT's own measurement. Only the lab's .txt is read (its .docx repeats it, with typing slips).
public struct LabReport: Sendable, Equatable, Codable {
    /// The report's file name.
    public var file: String
    /// The library was enriched by hybridisation capture: the reads sit on chosen sites, not over the whole genome.
    public var isCapture = false
    /// The capture panel when the report names it ("1240K").
    public var panel: String?
    /// The lab says the DNA is old (damage, "древн…").
    public var isAncient = false
    public var sequencer: String?
    public var pairsBeforeTrimming: Int?
    public var pairsAfterTrimming: Int?
    public var readLength: Int?
    /// The share of C→T at the 5' end of the nuclear reads (mapDamage): 0.0268 is 2.7%.
    public var damage5CtoT: Double?
    public var yISOGG: String?
    public var yYFull: String?
    public var mtHaplogroup: String?
    public var mtQuality: Double?
    /// How the lab made the kit, in its words: the material ("Bone powder, 0.2 g"), the extraction protocol, the library kit,
    /// and the capture kit with its modules.
    public var material: String?
    public var extraction: String?
    public var libraryKit: String?
    public var captureKit: String?

    public init(file: String) { self.file = file }

    /// The Test the report implies: "Capture · 1240K", nil when the library was not enriched.
    public var testType: String? {
        guard isCapture else { return nil }
        return panel.map { "\(KitCard.captureTest) · \($0)" } ?? KitCard.captureTest
    }

    /// One line a person can read: what the lab says of the kit.
    public var summary: String {
        var parts: [String] = []
        if let yYFull { parts.append("Y \(yYFull) (YFull)") }
        if let yISOGG { parts.append("Y \(yISOGG) (ISOGG)") }
        if let mtHaplogroup { parts.append("mtDNA \(mtHaplogroup)" + (mtQuality.map { String(format: " (%.2f)", $0) } ?? "")) }
        if let damage5CtoT { parts.append(String(format: "C→T at read starts %.1f%%", damage5CtoT * 100)) }
        if let sequencer { parts.append(sequencer) }
        if let pairsBeforeTrimming { parts.append("\(pairsBeforeTrimming.formatted()) read pairs before trimming") }
        return "The lab’s report (\(file)): " + parts.joined(separator: "; ")
    }

    /// What a report text says; nil when it is not a lab's report on a kit (fewer than two of its signs: capture, old DNA, a read
    /// table, haplogroups).
    public static func parse(_ text: String, file: String) -> LabReport? {
        var report = LabReport(file: file)
        let lower = text.lowercased()
        let catalog = LabCatalog.shared
        let named = catalog.panels(in: text)
        report.isCapture = !named.isEmpty || (["mybaits"] + catalog.report.capture).contains { lower.contains($0) }
        report.panel = named.first { $0.namesTest }?.name
        report.isAncient = catalog.report.ancient.contains { lower.contains($0) }
        var lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        lines.removeAll { $0.isEmpty }
        func numbers(_ line: String) -> [String] {
            line.split(whereSeparator: { $0 == "\t" || $0 == " " }).dropFirst(line.hasPrefix("Total Sequences") ? 2 : 0).map(String.init)
        }
        for (index, line) in lines.enumerated() {
            let low = line.lowercased()
            if low.hasPrefix("секвенирование") || low.hasPrefix("sequencing") {
                if low.contains("dnbseq-t7") { report.sequencer = "MGI DNBSEQ-T7" }
                else if low.contains("nextseq") { report.sequencer = "Illumina NextSeq" }
                else if low.contains("novaseq") { report.sequencer = "Illumina NovaSeq" }
            } else if low.contains("костного порошка") || low.contains("зубного порошка") || low.contains("порошка") && low.contains("экстрагировали") {
                let kind = low.contains("костного") ? "Bone powder" : low.contains("зубного") ? "Tooth powder" : "Powder"
                if let m = line.firstMatch(of: /массой\s+([0-9]+[,.]?[0-9]*)\s*г/) {
                    report.material = "\(kind), \(m.1.replacingOccurrences(of: ",", with: ".")) g"
                } else { report.material = kind }
                if let m = line.firstMatch(of: /протоколом\s*\(([^)]+)\)/) { report.extraction = String(m.1) }
            } else if low.contains("синтезировалась с использованием") {
                let after = line.components(separatedBy: "использованием").last ?? ""
                let kit = after.trimmingCharacters(in: CharacterSet(charactersIn: " .")).trimmingCharacters(in: .whitespaces)
                if !kit.isEmpty { report.libraryKit = kit }
            } else if low.contains("mybaits") || low.contains("«") && low.contains("kit") && low.contains("версии") {
                if let m = line.firstMatch(of: /«([^»]+)»\s*версии\s*([0-9]+)(?:\s*\(([^)]+)\))?/) {
                    var kit = "\(m.1) v\(m.2)"
                    if let maker = m.3 { kit += " (" + maker.replacingOccurrences(of: "Biosences", with: "Biosciences") + ")" }
                    report.captureKit = kit
                }
            } else if line.hasPrefix("Total Sequences") {
                let n = numbers(line).compactMap { Int($0) }
                // fastq1 and fastq2 before trimming, then fastq1 and fastq2 after.
                if n.count >= 4 { report.pairsBeforeTrimming = n[0]; report.pairsAfterTrimming = n[2] }
                else if let first = n.first { report.pairsBeforeTrimming = first }
            } else if line.hasPrefix("Sequence length"), let first = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).dropFirst(2).first {
                report.readLength = Int(first)
            } else if line.hasPrefix("nDNA_rescaled_q30/5pCtoT"), let value = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).last {
                report.damage5CtoT = Double(value)
            } else if low.hasPrefix("isogg") {
                report.yISOGG = line.dropFirst(5).split(whereSeparator: { $0 == "\t" || $0 == " " }).first.map(String.init)
            } else if low.hasPrefix("yfull") {
                // "R-2902 -> R-286226, см. файл …": the deepest branch the lab names.
                let value = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                let head = value.components(separatedBy: ", ").first ?? value
                let last = head.components(separatedBy: "->").last?.trimmingCharacters(in: .whitespaces)
                report.yYFull = last.flatMap { $0.split(separator: " ").first.map(String.init) }
            } else if low.contains("found_polys"), index + 1 < lines.count {
                let cells = lines[index + 1].split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
                if let first = cells.first, first.first?.isLetter == true {
                    report.mtHaplogroup = first
                    report.mtQuality = cells.dropFirst().first.flatMap(Double.init)
                }
            }
        }
        if report.captureKit != nil {
            let modules = ["Prime 1240K", "Ancestral 850K", "Y 46K", "MitoTrio"].filter { text.contains($0) }
            if !modules.isEmpty { report.captureKit! += ": " + modules.joined(separator: ", ") }
        }
        let signs = [report.isCapture, report.isAncient, report.pairsBeforeTrimming != nil,
                     report.mtHaplogroup != nil || report.yISOGG != nil || report.yYFull != nil].filter { $0 }.count
        return signs >= 2 ? report : nil
    }

    /// A report for this kit among the .txt files in the folders (and the folders inside them, three levels down): one whose name
    /// is a sample name of the kit (brg3.txt for the reads brg3_L00_R1.fq.gz), so a folder of many kits never lends its neighbours'.
    public static func find(sampleNames: [String], in folders: [URL]) -> LabReport? {
        let wanted = Set(sampleNames.map { $0.lowercased() }.filter { $0.count >= 3 })
        guard !wanted.isEmpty else { return nil }
        let fm = FileManager.default
        for folder in folders {
            guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in walker {
                if walker.level > 3 { walker.skipDescendants(); continue }
                guard url.pathExtension.lowercased() == "txt", wanted.contains(url.deletingPathExtension().lastPathComponent.lowercased()),
                      let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0, size < 400_000,
                      let data = try? Data(contentsOf: url) else { continue }
                if let report = parse(String(decoding: data, as: UTF8.self), file: url.lastPathComponent) { return report }
            }
        }
        return nil
    }
}
