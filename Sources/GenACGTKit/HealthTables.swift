import Foundation

/// The two small tables a Health Report reads with, made on this Mac from their sources when the person downloads the
/// module's databases (2 December 2026, the person's rule: GenACGT comes without health data; before, both shipped in
/// BundledResources/health). Both sources update: Orphanet about twice a year, UniProt every few weeks, so a download
/// takes the newest.
/// - How each gene's diseases are inherited (Orphanet, CC BY 4.0), for Carrier Status: `HealthInheritance`.
/// - The gene name of each protein (UniProt, CC BY 4.0), for AlphaMissense, which names a protein: `ProteinGenes`.
/// The same rules as `scripts/build_inheritance.py` and `scripts/build_alphamissense_genes.py`, which made the shipped files.
public enum HealthTables {
    public static let inheritanceFile = "orphanet_inheritance.tsv"
    public static let geneNamesFile = "protein_genes.tsv"

    /// Orphanet's genes of rare diseases (en_product6) and their types of inheritance (en_product9).
    public static let orphanetGenes = URL(string: "https://www.orphadata.com/data/xml/en_product6.xml")!
    public static let orphanetInheritance = URL(string: "https://www.orphadata.com/data/xml/en_product9_ages.xml")!
    /// Every human protein's accession and primary gene name.
    public static let uniprot = URL(string: "https://rest.uniprot.org/uniprotkb/stream?query=organism_id:9606&fields=accession,gene_primary&format=tsv")!

    /// Germline mutations in the gene cause the disorder (not a susceptibility, a candidate, a somatic or fusion role).
    static let causing: Set<String> = ["Disease-causing germline mutation(s) in", "Disease-causing germline mutation(s) (loss of function) in",
                                       "Disease-causing germline mutation(s) (gain of function) in"]
    static let modes: [String: String] = ["Autosomal recessive": "AR", "Autosomal dominant": "AD", "Semi-dominant": "AD",
                                          "X-linked recessive": "XLR", "X-linked dominant": "XLD", "Mitochondrial inheritance": "MT",
                                          "Y-linked": "Y"]
    static let order = ["AR", "AD", "XLR", "XLD", "MT", "Y"]

    /// One line per gene, GENE<TAB>AR,AD,XLR,XLD,MT,Y, under a line naming Orphanet's release; nil when either file is
    /// not Orphanet's XML or names no gene.
    public static func inheritanceTable(product6: Data, product9: Data) -> (text: String, genes: Int)? {
        let inheritance = OrphanetReader.inheritance(product9)
        guard !inheritance.isEmpty, let associations = OrphanetReader.genes(product6) else { return nil }
        var genes: [String: Set<String>] = [:]
        for (code, symbol) in associations.pairs {
            if let found = inheritance[code] { genes[symbol, default: []].formUnion(found) }
        }
        guard !genes.isEmpty else { return nil }
        var lines = ["# Orphanet \(associations.date.prefix(10)) (www.orpha.net), CC BY 4.0: how each gene's diseases are inherited, "
                     + "from en_product6 (disease-causing germline mutations) and en_product9 (type of inheritance)"]
        for gene in genes.keys.sorted() { lines.append(gene + "\t" + order.filter { genes[gene]!.contains($0) }.joined(separator: ",")) }
        return (lines.joined(separator: "\n") + "\n", genes.count)
    }

    /// ACCESSION<TAB>GENE for every protein UniProt names a gene for; nil when the text is not UniProt's TSV.
    public static func geneNamesTable(uniprotTSV: String) -> (text: String, proteins: Int)? {
        var names: [String: String] = [:]
        for row in uniprotTSV.split(separator: "\n").dropFirst() {
            let fields = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 2, !fields[0].isEmpty, let gene = fields[1].split(separator: " ").first, !gene.isEmpty else { continue }
            names[String(fields[0])] = String(gene)
        }
        guard !names.isEmpty else { return nil }
        let lines = ["# UniProt (www.uniprot.org), CC BY 4.0: the primary gene name of each human protein"]
            + names.keys.sorted().map { "\($0)\t\(names[$0]!)" }
        return (lines.joined(separator: "\n") + "\n", names.count)
    }
}

/// Orphanet's XML read as it streams (en_product6 is tens of megabytes): only the elements the tables need.
private final class OrphanetReader: NSObject, XMLParserDelegate {
    private var stack: [String] = []
    private var text = ""
    // en_product9: each disorder's code and its types of inheritance (a disorder holds those of the disorders inside it).
    private var frames: [(code: String?, modes: Set<String>)] = []
    private var inheritance: [String: Set<String>] = [:]
    // en_product6: each disorder's code, and each gene association's type and symbol.
    private var codes: [String?] = []
    private var associationType: String?
    private var symbol: String?
    private var pairs: [(String, String)] = []
    private var date = ""
    private var readingGenes = false

    static func inheritance(_ data: Data) -> [String: Set<String>] {
        let reader = OrphanetReader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        _ = parser.parse()
        return reader.inheritance
    }

    static func genes(_ data: Data) -> (pairs: [(String, String)], date: String)? {
        let reader = OrphanetReader()
        reader.readingGenes = true
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse() || !reader.pairs.isEmpty, !reader.pairs.isEmpty else { return nil }
        return (reader.pairs, reader.date)
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if stack.isEmpty, let date = attributes["date"] { self.date = date }
        stack.append(name)
        text = ""
        if name == "Disorder" { readingGenes ? codes.append(nil) : frames.append((nil, [])) }
        if name == "DisorderGeneAssociation" { associationType = nil; symbol = nil }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let parent = stack.count > 1 ? stack[stack.count - 2] : ""
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if readingGenes {
            switch (name, parent) {
            case ("OrphaCode", "Disorder"): if !codes.isEmpty { codes[codes.count - 1] = value }
            case ("Name", "DisorderGeneAssociationType"): associationType = value
            case ("Symbol", "Gene"): symbol = value
            case ("DisorderGeneAssociation", _):
                if let associationType, HealthTables.causing.contains(associationType), let symbol, !symbol.isEmpty {
                    for code in codes.compactMap({ $0 }) { pairs.append((code, symbol)) }
                }
            case ("Disorder", _): if !codes.isEmpty { codes.removeLast() }
            default: break
            }
        } else {
            switch (name, parent) {
            case ("OrphaCode", "Disorder"): if !frames.isEmpty { frames[frames.count - 1].code = value }
            case ("Name", "TypeOfInheritance"):
                if let mode = HealthTables.modes[value] { for index in frames.indices { frames[index].modes.insert(mode) } }
            case ("Disorder", _):
                if let frame = frames.popLast(), let code = frame.code, !frame.modes.isEmpty { inheritance[code] = frame.modes }
            default: break
            }
        }
        stack.removeLast()
        text = ""
    }
}
