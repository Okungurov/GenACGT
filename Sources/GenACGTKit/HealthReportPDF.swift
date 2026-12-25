import CoreGraphics
import CoreText
import Foundation

/// The Health Report as a PDF for the person whose kit it is, to take to their GP: A4, real text (selectable and
/// searchable), every source a link, a finding never split across pages, "page n of m · Not a diagnosis" on every
/// page, and an optional password (the PDF's own encryption, 128-bit). Drawn with Core Text, so it needs no window.
public enum HealthReportPDF {
    /// A4, the paper GPs in England print on.
    static let paper = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)   // grid: ok A4 in PDF points, not a view
    static let margin: CGFloat = 54
    static let top: CGFloat = 54 + 18, bottom: CGFloat = 54 + 22
    static var width: CGFloat { paper.width - 2 * margin }

    /// `predictions`: include AlphaMissense's section (a geneticist's more than a GP's; the window always shows it).
    public static func render(_ document: HealthReportDocument, password: String? = nil, predictions: Bool = true) -> Data {
        var document = document
        if !predictions { document.predictions = nil }
        let pages = paginate(blocks(document))
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { return Data() }
        var box = paper
        var info: [CFString: Any] = [kCGPDFContextTitle: "Genome Health Report · \(document.person)", kCGPDFContextCreator: "GenACGT \(document.appVersion)"]
        if let password, !password.isEmpty {
            info[kCGPDFContextUserPassword] = password
            info[kCGPDFContextOwnerPassword] = password
            info[kCGPDFContextAllowsPrinting] = true
            info[kCGPDFContextAllowsCopying] = true
            info[kCGPDFContextEncryptionKeyLength] = 128
        }
        guard let context = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary) else { return Data() }
        let footer = [document.person, [document.lab, document.kitID].compactMap { $0 }.joined(separator: " "), "Genome Health Report"]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        for (index, page) in pages.enumerated() {
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            for placed in page { draw(placed, in: context) }
            line("\(footer) · page \(index + 1) of \(pages.count)", style: .small, at: CGPoint(x: margin, y: margin), in: context)
            line(HealthReportDocument.notADiagnosis, style: .small, at: CGPoint(x: margin, y: margin - 14), in: context)
            if index > 0 { line("Genome Health Report · \(document.person)", style: .small, at: CGPoint(x: margin, y: paper.height - margin + 6), in: context) }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    // MARK: Text

    enum Style {
        case title, heading, subtitle, lead, body, secondary, small, link

        /// Three sizes in the whole report: the title, the section headings (and the wordmark), and the text. Weight and
        /// grey set the rest apart, never another size.
        static let titleSize: CGFloat = 28, headingSize: CGFloat = 14, textSize: CGFloat = 10

        var size: CGFloat {
            switch self {
            case .title: Style.titleSize
            case .heading: Style.headingSize
            default: Style.textSize
            }
        }

        var font: CTFont {
            switch self {
            // One type in the whole report, GenACGT's own (BrandFont): the title and the section headings in Jost Light, the
            // text in its running faces. It was three until 23 December 2026: positions in Menlo, the rest in the system's.
            case .title, .heading: BrandFont.light(size: size)
            case .lead: BrandFont.text(size: size, emphasized: true)
            default: BrandFont.text(size: size)
            }
        }

        var color: CGColor {
            switch self {
            case .secondary, .subtitle, .small: CGColor(gray: 0.36, alpha: 1)
            case .link: CGColor(red: 0.0, green: 0.36, blue: 0.75, alpha: 1)
            default: CGColor(gray: 0.08, alpha: 1)
            }
        }
    }

    static let linkKey = NSAttributedString.Key("GenACGTLink")

    static func paragraph(spacing: CGFloat = 3, alignment: CTTextAlignment = .natural) -> CTParagraphStyle {
        var lineSpacing: CGFloat = 1.5, after = spacing, align = alignment
        return withUnsafeBytes(of: &lineSpacing) { lineBytes in
            withUnsafeBytes(of: &after) { afterBytes in
                withUnsafeBytes(of: &align) { alignBytes in
                    let settings = [
                        CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: MemoryLayout<CGFloat>.size, value: lineBytes.baseAddress!),
                        CTParagraphStyleSetting(spec: .paragraphSpacing, valueSize: MemoryLayout<CGFloat>.size, value: afterBytes.baseAddress!),
                        CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: alignBytes.baseAddress!),
                    ]
                    return CTParagraphStyleCreate(settings, settings.count)
                }
            }
        }
    }

    /// Text in a style, a link when `url` is set; in the person's language, unless it is `asIs` (a name, a file, an address).
    static func text(_ string: String, _ style: Style, url: URL? = nil, spacing: CGFloat = 3, asIs: Bool = false) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): style.font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): url == nil ? style.color : Style.link.color,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph(spacing: spacing),
        ]
        if let url { attributes[linkKey] = url }
        return NSAttributedString(string: asIs ? string : said(string), attributes: attributes)
    }

    /// GenACGT's name as it writes it (`Wordmark`): Jost Light, each G, A, C, T in its base's colour, "en" in the text's.
    static func wordmark(size: CGFloat, alignment: CTTextAlignment = .natural) -> NSAttributedString {
        joined(Wordmark.parts.map { part in
            let colour = part.base.map { base in
                let c = Wordmark.printColours[base]
                return CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)
            } ?? Style.body.color
            return NSAttributedString(string: part.text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): BrandFont.light(size: size),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour,
                NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph(spacing: 0, alignment: alignment),
            ])
        })
    }

    /// Every A, C, G, T of a title (either case) in its base's colour, as the wordmark writes them.
    static func basesInColour(_ string: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: string)
        let bases: [Character: Int] = ["A": 0, "C": 1, "G": 2, "T": 3]
        for (offset, character) in (string.string as NSString as String).utf16.enumerated() {
            guard let scalar = Unicode.Scalar(character), let base = bases[Character(scalar).uppercased().first!] else { continue }
            let c = Wordmark.printColours[base]
            result.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String),
                                value: CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1), range: NSRange(location: offset, length: 1))
        }
        return result
    }

    static func joined(_ parts: [NSAttributedString]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        parts.forEach(result.append)
        return result
    }

    static func line(_ string: String, style: Style, at point: CGPoint, in context: CGContext) {
        let line = CTLineCreateWithAttributedString(text(string, style))
        context.textPosition = point
        CTLineDraw(line, context)
    }

    // MARK: Blocks

    /// A paragraph or a group kept on one page.
    struct Block {
        var text: NSAttributedString
        var spaceBefore: CGFloat = 0
        /// A heading stays with the block after it.
        var keepWithNext = false
        /// A tinted box behind it (the summary, Not a diagnosis).
        var tint: CGColor?
    }

    static func blocks(_ document: HealthReportDocument) -> [Block] {
        var blocks: [Block] = []
        let report = document.report
        // The wordmark centred on the title page, the title under it.
        let centred = NSMutableAttributedString(attributedString: joined([wordmark(size: Style.headingSize, alignment: .center), text("\n", .small, spacing: 0)]))
        centred.addAttribute(NSAttributedString.Key(kCTParagraphStyleAttributeName as String), value: paragraph(spacing: 0, alignment: .center),
                             range: NSRange(location: 0, length: centred.length))
        blocks.append(Block(text: joined([centred, basesInColour(text("Genome Health Report", .title, spacing: 4))])))
        var identity = [joined([text("For: ", .secondary), text(document.person + "\n", .body, asIs: true)])]
        let kit = [document.lab, document.kitID].compactMap { $0 }.joined(separator: " · ")
        if !kit.isEmpty { identity.append(joined([text("Kit: ", .secondary), text(kit + "\n", .body, asIs: true)])) }
        identity.append(joined([text("Test: ", .secondary), text(document.test + "\n", .body)]))
        identity.append(joined([text("Read from: ", .secondary), text("\(document.file), on \(report.build)\n", .body)]))
        identity.append(joined([text("Analysis: ", .secondary), text("\(report.madeAt.formatted(date: .long, time: .omitted)) · ClinVar release \(report.clinvar) · prepared \(document.preparedOn.formatted(date: .long, time: .omitted)) with GenACGT \(document.appVersion)", .body)]))
        blocks.append(Block(text: joined(identity), spaceBefore: 10))
        blocks.append(Block(text: joined([text("Summary\n", .lead, spacing: 2), text(document.summary, .body)]), spaceBefore: 16,
                            tint: CGColor(red: 0.93, green: 0.95, blue: 0.99, alpha: 1)))
        // What is in this report and where each part comes from, in the order the pages follow.
        var listed: [(String, Int, String)] = document.sections.map { ($0.section.title, $0.findings.count, $0.section.sourceName) }
        if let medicines = document.medicines, !listed.contains(where: { $0.0 == HealthReportSection.medicines.title }) {
            listed.append((HealthReportSection.medicines.title, medicines.notable.count, HealthReportSection.medicines.sourceName))
        }
        if !document.shownPredictions.isEmpty, !listed.contains(where: { $0.0 == HealthReportSection.predicted.title }) {
            listed.append((HealthReportSection.predicted.title, document.shownPredictions.count, HealthReportSection.predicted.sourceName))
        }
        if !listed.isEmpty {
            var rows = [text("In this report\n", .lead, spacing: 2)]
            for (title, count, source) in listed { rows.append(text("\(title) · \(count) · from \(source)\n", .body, spacing: 2)) }
            blocks.append(Block(text: joined(rows), spaceBefore: 14))
        }
        blocks.append(Block(text: joined([text("What to do\n", .lead, spacing: 2),
                                          text("Take this report to your GP. For any finding under Discuss with a Doctor, ask whether a referral to NHS clinical genetics is right: a clinical laboratory should confirm a variant before any medical decision. Each finding names its sources; the links open the public records it rests on.", .body)]),
                            spaceBefore: 14))
        blocks.append(Block(text: text(HealthReportDocument.purpose + " " + HealthReportDocument.yourChoice + " " + HealthReportDocument.notADiagnosis + " This report reads a consumer genome against public databases; it was not made by an accredited laboratory.", .body),
                            spaceBefore: 14, tint: CGColor(red: 1.0, green: 0.96, blue: 0.86, alpha: 1)))
        if document.isThin, let coverage = document.coverage {
            blocks.append(Block(text: text(String(format: "This genome was read at %.1fx coverage: most positions have only a few reads, so most findings below are uncertain. A 30x genome is the usual floor for health findings.", coverage), .body),
                                spaceBefore: 10, tint: CGColor(red: 1.0, green: 0.93, blue: 0.9, alpha: 1)))
        }

        // Medicines after Discuss with a Doctor, as HealthReportSection orders them.
        var medicinesPlaced = false
        func placeMedicines() {
            guard !medicinesPlaced, let medicines = document.medicines else { return }
            medicinesPlaced = true
            blocks.append(Block(text: joined([text(HealthReportSection.medicines.title + "\n", .heading, spacing: 2), text(HealthReportSection.medicines.subtitle, .subtitle)]),
                                spaceBefore: 22, keepWithNext: true))
            for gene in medicines.notable { blocks += medicineBlocks(gene, medicines: medicines) }
            var rest: [NSAttributedString] = []
            if !medicines.usual.isEmpty {
                rest.append(joined([text("Usual results: ", .lead), text(medicines.usual.map { "\($0.gene) \($0.diplotype)" }.joined(separator: ", ") + ": the guidelines leave prescribing as usual for the medicines they guide.\n", .body, spacing: 2)]))
            }
            if !medicines.notCalled.isEmpty {
                rest.append(joined([text("Not determined: ", .lead), text(medicines.notCalled.map(\.gene).joined(separator: ", ") + " (they need another method than this genome's reads).", .body, spacing: 2)]))
            }
            if !rest.isEmpty { blocks.append(Block(text: joined(rest), spaceBefore: 12)) }
        }
        var predictionsPlaced = false
        func placePredictions() {
            let shown = document.shownPredictions
            guard !predictionsPlaced, !shown.isEmpty else { return }
            predictionsPlaced = true
            blocks.append(Block(text: joined([text(HealthReportSection.predicted.title + "\n", .heading, spacing: 2), text(HealthReportSection.predicted.subtitle, .subtitle)]),
                                spaceBefore: 22, keepWithNext: true))
            for (hit, gene) in shown {
                var parts = [text("\(gene) · \(hit.protein) · AlphaMissense \(String(format: "%.3f", hit.score))\n", .lead, spacing: 2),
                             text("\(hit.copies == 2 ? "Two copies" : "One copy") · \(hit.altReads) of \(hit.depth) reads carry it\n", .body, spacing: 2),
                             text("Position: \(hit.chrom):\(hit.position) \(hit.ref)>\(hit.alt) (GRCh38) · ", .body, spacing: 2)]
                if let url = hit.uniProtURL { parts.append(text("UniProt \(hit.uniprot)", .link, url: url, spacing: 2)) }
                if let url = hit.alphaFoldURL { parts += [text(" · ", .body, spacing: 2), text("AlphaFold", .link, url: url, spacing: 2)] }
                parts.append(text("\n", .body, spacing: 2))
                parts.append(joined([text("What it means: ", .lead), text(document.meaning(of: hit, gene: gene) + "\n", .body, spacing: 2)]))
                parts.append(joined([text("What to do: ", .lead), text("No step on this prediction alone. A clinical geneticist can judge it if the person or their family has signs of \(gene)’s conditions.", .body, spacing: 2)]))
                blocks.append(Block(text: joined(parts), spaceBefore: 10))
            }
        }
        for (section, findings) in document.sections {
            if section != .discuss { placeMedicines() }
            if section == .uncertain { placePredictions() }
            blocks.append(Block(text: joined([text(section.title + "\n", .heading, spacing: 2), text(section.subtitle, .subtitle)]),
                                spaceBefore: 22, keepWithNext: true))
            for finding in findings { blocks.append(Block(text: findingText(finding, build: report.build, document: document), spaceBefore: 12)) }
        }
        placeMedicines()
        placePredictions()
        if document.sections.isEmpty {
            blocks.append(Block(text: joined([text("Findings\n", .heading, spacing: 2), text(document.summary, .body)]), spaceBefore: 22))
        }

        blocks.append(Block(text: text("How this report was made", .heading), spaceBefore: 24, keepWithNext: true))
        blocks.append(Block(text: joined(document.methods.map { text("• \($0)\n", .body, spacing: 2) }), spaceBefore: 6))
        blocks.append(Block(text: text("Validation", .heading), spaceBefore: 18, keepWithNext: true))
        blocks.append(Block(text: text(HealthReportDocument.validation, .body), spaceBefore: 6))
        blocks.append(Block(text: text("What this report cannot see", .heading), spaceBefore: 18, keepWithNext: true))
        blocks.append(Block(text: joined(document.limitations.map { text("• \($0)\n", .body, spacing: 2) }), spaceBefore: 6))
        blocks.append(Block(text: text("Words used", .heading), spaceBefore: 18, keepWithNext: true))
        blocks.append(Block(text: joined(HealthReportDocument.glossary.map { joined([text("\($0.0): ", .lead), text("\($0.1)\n", .body, spacing: 2)]) }), spaceBefore: 6))
        blocks.append(Block(text: text("Sources", .heading), spaceBefore: 18, keepWithNext: true))
        blocks.append(Block(text: joined(HealthReportDocument.sources.map { joined([text("\($0.0): ", .body), text("\($0.1)\n", .link, url: URL(string: $0.1), spacing: 2, asIs: true)]) }), spaceBefore: 6))
        return blocks
    }

    /// One finding: what, how sure, where to check, what it means, what to do.
    static func findingText(_ finding: HealthFinding, build: String, document: HealthReportDocument) -> NSAttributedString {
        let site = finding.site
        var parts = [text("\(site.gene ?? "Gene not named") · \(finding.conditionText)\n", .lead, spacing: 2)]
        parts.append(text([finding.copiesText, finding.readsText].compactMap { $0 }.joined(separator: " · ") + "\n", .body, spacing: 2))
        parts.append(text("ClinVar: \(site.significance) · \(finding.starsText) · Variation \(site.variation): ", .body, spacing: 2))
        if let url = finding.clinVarURL { parts.append(text(url.absoluteString.replacingOccurrences(of: "https://", with: "") + "\n", .link, url: url, spacing: 2, asIs: true)) }
        parts.append(text("Position: \(finding.positionText) (\(build))", .body, spacing: 2))
        if let rsid = site.rsid, let url = finding.dbSNPURL {
            parts.append(text(" · ", .body, spacing: 2))
            parts.append(text(rsid, .link, url: url, spacing: 2))
        }
        parts.append(text("\n", .body, spacing: 2))
        if let frequency = site.frequency, frequency > 0 {
            let share = frequency >= 0.01 ? String(format: "%.1f%%", frequency * 100) : frequency >= 0.0001 ? String(format: "%.2f%%", frequency * 100) : "under 0.01%"
            parts.append(text("How common: about \(share) of people carry it (ClinVar's population frequency)\n", .secondary, spacing: 2))
        }
        if let doubt = finding.doubt { parts.append(text("Why uncertain: \(doubt)\n", .secondary, spacing: 2)) }
        parts.append(joined([text("What it means: ", .lead), text(document.meaning(of: finding) + "\n", .body, spacing: 2)]))
        parts.append(joined([text("What to do: ", .lead), text(document.nextStep(of: finding), .body, spacing: 2)]))
        if let url = finding.geneReviewsURL, finding.doubt == nil {
            parts.append(text("\nAbout the condition: ", .body, spacing: 2))
            parts.append(text("GeneReviews for \(site.gene ?? "the gene")", .link, url: url, spacing: 2))
        }
        return joined(parts)
    }

    /// One gene that changes how medicines work: its call (kept with its first advice), each guideline's advice as a
    /// block of its own, so a gene with many medicines flows across pages instead of leaving one half empty.
    static func medicineBlocks(_ gene: MedicinesReport.Gene, medicines: MedicinesReport) -> [Block] {
        var blocks = [Block(text: text("\(gene.gene) · \(gene.diplotype) · \(gene.phenotypeText)", .lead, spacing: 2), spaceBefore: 14, keepWithNext: true)]
        let notDetermined = Set(medicines.notCalled.map(\.gene))
        for item in medicines.advice(for: gene.gene) {
            let strength = item.classification.lowercased()
            let others = item.genes.keys.filter { $0 != gene.gene }.sorted().map { notDetermined.contains($0) ? "\($0) not determined" : "with \($0)" }
            var parts = [text("\(item.drug.capitalized(with: Locale(identifier: "en_GB"))), the \(item.source) guideline says\(([strength] + others).filter { !$0.isEmpty }.isEmpty ? "" : " (" + ([strength] + others).filter { !$0.isEmpty }.joined(separator: "; ") + ")"): ", .lead),
                         text(item.text + (item.population.map { " For: \($0)." } ?? "") + " ", .body, spacing: 2)]
            if let link = item.url.flatMap(URL.init(string:)) { parts.append(text("Guideline", .link, url: link, spacing: 2)) }
            if let pmid = item.pmids.first, let link = URL(string: "https://pubmed.ncbi.nlm.nih.gov/\(pmid)/") {
                parts.append(text(" · ", .body, spacing: 2))
                parts.append(text("PMID \(pmid)", .link, url: link, spacing: 2))
            }
            blocks.append(Block(text: joined(parts), spaceBefore: 4))
        }
        blocks.append(Block(text: joined([text("What to do: ", .lead), text("These are the guidelines' words, not GenACGT's advice. Do not start, stop, or change any medicine yourself. Show this to your GP or pharmacist; they can decide whether and how the guideline applies to you.", .body, spacing: 2)]), spaceBefore: 4))
        return blocks
    }

    // MARK: Pages

    /// A block's text, or a part of it, at its place on a page (y from the top of the paper).
    struct Placed {
        var framesetter: CTFramesetter
        var range: CFRange
        var rect: CGRect
        var tint: CGColor?
    }

    static func height(_ framesetter: CTFramesetter, from start: Int = 0) -> CGFloat {
        ceil(CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: start, length: 0), nil,
                                                          CGSize(width: width, height: .greatestFiniteMagnitude), nil).height)
    }

    static func paginate(_ blocks: [Block]) -> [[Placed]] {
        var pages: [[Placed]] = [[]]
        var y = top
        let limit = paper.height - bottom
        let framesetters = blocks.map { CTFramesetterCreateWithAttributedString($0.text as CFAttributedString) }
        let heights = framesetters.map { height($0) }
        func newPage() { pages.append([]); y = top }
        for (index, block) in blocks.enumerated() {
            let framesetter = framesetters[index]
            let blockHeight = heights[index]
            let before = pages[pages.count - 1].isEmpty ? 0 : block.spaceBefore
            var needed = before + blockHeight
            // A heading and the block after it go together.
            if block.keepWithNext, index + 1 < blocks.count { needed += blocks[index + 1].spaceBefore + min(heights[index + 1], limit - top) }
            if y + needed > limit, !pages[pages.count - 1].isEmpty { newPage() }
            y += pages[pages.count - 1].isEmpty ? 0 : block.spaceBefore
            if blockHeight <= limit - y {
                pages[pages.count - 1].append(Placed(framesetter: framesetter, range: CFRange(location: 0, length: 0),
                                                     rect: CGRect(x: margin, y: y, width: width, height: blockHeight), tint: block.tint))
                y += blockHeight
                continue
            }
            // Taller than what is left: page by page.
            var start = 0
            let length = block.text.length
            while start < length {
                let room = limit - y
                let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: room), transform: nil)
                let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: start, length: 0), path, nil)
                let visible = CTFrameGetVisibleStringRange(frame)
                if visible.length == 0 { newPage(); continue }
                let used = min(room, height(framesetter, from: start))
                pages[pages.count - 1].append(Placed(framesetter: framesetter, range: CFRange(location: start, length: visible.length),
                                                     rect: CGRect(x: margin, y: y, width: width, height: used), tint: block.tint))
                start += visible.length
                y += used
                if start < length { newPage() }
            }
        }
        return pages
    }

    static func draw(_ placed: Placed, in context: CGContext) {
        // Core Text draws from the bottom of the page up.
        let rect = CGRect(x: placed.rect.minX, y: paper.height - placed.rect.maxY, width: placed.rect.width, height: placed.rect.height)
        if let tint = placed.tint {
            context.setFillColor(tint)
            context.addPath(CGPath(roundedRect: rect.insetBy(dx: -8, dy: -6), cornerWidth: 6, cornerHeight: 6, transform: nil))   // grid: ok a PDF box
            context.fillPath()
        }
        let frame = CTFramesetterCreateFrame(placed.framesetter, placed.range, CGPath(rect: rect, transform: nil), nil)
        CTFrameDraw(frame, context)
        // Each link's words become a link on the page.
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        for (index, line) in lines.enumerated() {
            var ascent: CGFloat = 0, descent: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard let url = attributes[linkKey] as? URL else { continue }
                let range = CTRunGetStringRange(run)
                let start = CTLineGetOffsetForStringIndex(line, range.location, nil)
                let end = CTLineGetOffsetForStringIndex(line, range.location + range.length, nil)
                let box = CGRect(x: rect.minX + origins[index].x + start, y: rect.minY + origins[index].y - descent,
                                 width: end - start, height: ascent + descent)
                context.setURL(url as CFURL, for: box)
            }
        }
    }
}
