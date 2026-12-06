import AppKit
import GenACGTKit

/// GenACGT › About GenACGT: the standard panel, with who made GenACGT and what it carries under whose licence; Help ›
/// Licences and Notices shows the licence texts the app ships (Contents/Resources/Licenses, from the repository's
/// Licenses folder and LICENSE). MIT and BSD ask for their notices in every copy, the GPL for its text, CC BY for
/// credit where the data is used: the panel names them, the folder holds them.
enum AboutPanel {
    /// The folder of licence texts inside the app.
    static var licences: URL? { Bundle.main.resourceURL?.appending(path: "Licenses", directoryHint: .isDirectory) }

    static func show() {
        // The name stands in the credits, in GenACGT's own type (BrandFont); the panel's own bold system name is left out.
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .applicationName: "", .applicationVersion: AppUpdater.shownText])
        NSApp.activate()
    }

    /// GenACGT's name as it writes it (`Wordmark`): Jost Light, each G, A, C, T in its base's colour, "en" in the label's.
    static func wordmark(size: CGFloat) -> NSAttributedString {
        let font = BrandFont.light(size: size) as NSFont
        let colours: [NSColor] = [.systemGreen, .systemBlue, .systemOrange, .systemRed]
        let text = NSMutableAttributedString()
        for part in Wordmark.parts {
            text.append(NSAttributedString(string: part.text, attributes: [
                .font: font, .foregroundColor: part.base.map { colours[$0] } ?? NSColor.labelColor,
            ]))
        }
        return text
    }

    /// The list of what the app carries, selected in Finder beside the licence texts.
    static func showLicences() {
        guard let folder = licences else { return }
        // Inside GenACGT.app Finder will not select a file: the folder opens, NOTICES.txt in it.
        NSWorkspace.shared.open(folder)
    }

    /// The panel's text, in the system's label colours so it reads in light and dark.
    static var credits: NSAttributedString {
        let text = NSMutableAttributedString()
        let size = NSFont.smallSystemFontSize
        func add(_ string: String, bold: Bool = false, secondary: Bool = false, link: URL? = nil) {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size),
                .foregroundColor: secondary ? NSColor.secondaryLabelColor : NSColor.labelColor,
            ]
            if let link { attributes[.link] = link }
            text.append(NSAttributedString(string: string, attributes: attributes))
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.paragraphSpacing = 6
        /// Each work by name, linked to its home, then whose it is and its licence; one line per kind.
        func works(_ title: String, _ items: [(name: String, url: String, by: String)]) {
            add("\(title)\n", bold: true)
            for (index, item) in items.enumerated() {
                if index > 0 { add(" · ", secondary: true) }
                add(item.name, link: URL(string: item.url))
                add(" (\(item.by))", secondary: true)
            }
            add("\n\n")
        }
        text.append(wordmark(size: 34))
        add("\n")
        // The licence itself stands under the panel (NSHumanReadableCopyright).
        add("Oleg Kungurov: the idea, the design, every decision, and the testing on real kits. Claude (Anthropic) wrote the code with the author.\n", secondary: true)
        add("GenACGT stands on the work of the people below, given to everyone. With thanks above all to Randy Harr and ", secondary: true)
        add("WGS Extract", link: URL(string: "https://wgsextract.github.io"))
        add(", without which GenACGT would not exist.\n\n", secondary: true)
        works("Programs it carries", [
            ("samtools, bcftools, htslib", "https://www.htslib.org", "the samtools team, Genome Research Ltd.; MIT/Expat"),
            ("libdeflate, inside htslib and GenACGT", "https://github.com/ebiggers/libdeflate", "Eric Biggers; MIT"),
            ("bwa", "https://github.com/lh3/bwa", "Heng Li; GPL-3.0"),
            ("minibwa", "https://github.com/lh3/minibwa", "Heng Li and Nils Homer, Dana-Farber Cancer Institute; MIT, with Wong Chi Kwong’s bwtgen, N. Jesper Larsson’s QSufSort, Ilya Grebnov’s libsais and Microsoft’s mimalloc: GPL-3.0 as built"),
        ])
        works("Data it carries", [
            ("YFull YTree and MTree", "https://www.yfull.com", "YFull; CC BY 4.0"),
            ("YBrowse Y SNP positions", "https://ybrowse.org", "Thomas Krahn, YSEQ; CC BY 4.0"),
            ("yleaf’s tables", "https://github.com/genid/Yleaf", "Ralf, Montiel González, Zhong, Kayser, Erasmus MC, on ISOGG’s tree; GPL-3.0"),
            ("the 23andMe v5 template", "https://wgsextract.github.io", "WGS Extract; GPL-3.0"),
            ("PhyloTree 17", "https://github.com/genepi/phylotree-rcrs-17", "Mannis van Oven; rCRS-oriented by haplogrep’s team, Innsbruck; MIT"),
            ("GRCh38 to CHM13 chain", "https://github.com/marbl/CHM13", "Telomere-to-Telomere Consortium; CC0"),
            ("liftOver chains", "https://hgdownload.soe.ucsc.edu/downloads.html#liftover", "UCSC Genome Browser"),
            ("rCRS", "https://www.ncbi.nlm.nih.gov/nuccore/NC_012920.1", "Andrews et al. 1999, NCBI"),
        ])
        works("Font", [
            ("Jost", "https://indestructibletype.com/Jost.html", "Owen Earl, indestructible type*; SIL Open Font License 1.1"),
        ])
        works("Downloaded when you ask", [
            ("reference genomes", "https://www.ncbi.nlm.nih.gov/grc", "Genome Reference Consortium, 1000 Genomes, UCSC, NCBI, NCI GDC, T2T Consortium"),
            ("ClinVar", "https://www.ncbi.nlm.nih.gov/clinvar/", "NCBI and its submitters; public domain"),
            ("PharmCAT", "https://pharmcat.org", "PharmGKB/ClinPGx; MPL-2.0, with CPIC’s CC0 and ClinPGx’s CC BY-SA 4.0 guidance, DPWG’s through it"),
            ("Eclipse Temurin", "https://adoptium.net", "Eclipse Adoptium; GPL-2.0 with the Classpath Exception"),
            ("Cyrius", "https://github.com/Illumina/Cyrius", "Xiao Chen et al., Illumina; GPL-3.0"),
            ("AlphaMissense", "https://zenodo.org/records/10813168", "Google DeepMind; CC BY 4.0"),
            ("Orphanet", "https://www.orpha.net", "INSERM; CC BY 4.0"),
            ("UniProt", "https://www.uniprot.org", "the UniProt Consortium; CC BY 4.0"),
        ])
        if let licences {
            add("Licences and Notices", link: licences.appending(path: "NOTICES.txt"))
        }
        add("  ·  ", secondary: true)
        add("Credits, with the papers to cite", link: URL(string: "https://github.com/Okungurov/GenACGT/blob/main/docs/CREDITS.md"))
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        return text
    }
}
