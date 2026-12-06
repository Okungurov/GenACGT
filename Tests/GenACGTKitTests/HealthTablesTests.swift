import Testing
import Foundation
@testable import GenACGTKit

/// The two Health Report tables made on this Mac from Orphanet and UniProt (`HealthTables`), by the rules of the scripts
/// that made the files shipped until 2 December 2026.
@Suite("Health tables from their sources")
struct HealthTablesTests {
    private let product9 = """
    <?xml version="1.0" encoding="UTF-8"?>
    <JDBOR date="2026-06-23 07:57:31">
      <DisorderList>
        <Disorder><OrphaCode>586</OrphaCode><Name lang="en">Cystic fibrosis</Name>
          <TypeOfInheritanceList><TypeOfInheritance><Name lang="en">Autosomal recessive</Name></TypeOfInheritance></TypeOfInheritanceList>
        </Disorder>
        <Disorder><OrphaCode>98896</OrphaCode><Name lang="en">Duchenne muscular dystrophy</Name>
          <TypeOfInheritanceList><TypeOfInheritance><Name lang="en">X-linked recessive</Name></TypeOfInheritance></TypeOfInheritanceList>
        </Disorder>
        <Disorder><OrphaCode>1</OrphaCode><Name lang="en">No inheritance known</Name></Disorder>
      </DisorderList>
    </JDBOR>
    """
    private let product6 = """
    <?xml version="1.0" encoding="UTF-8"?>
    <JDBOR date="2026-06-23 07:57:31">
      <DisorderList>
        <Disorder><OrphaCode>586</OrphaCode>
          <DisorderGeneAssociationList>
            <DisorderGeneAssociation><Gene><Name lang="en">CF transmembrane conductance regulator</Name><Symbol>CFTR</Symbol></Gene>
              <DisorderGeneAssociationType><Name lang="en">Disease-causing germline mutation(s) in</Name></DisorderGeneAssociationType></DisorderGeneAssociation>
            <DisorderGeneAssociation><Gene><Symbol>MODX</Symbol></Gene>
              <DisorderGeneAssociationType><Name lang="en">Modifying germline mutation in</Name></DisorderGeneAssociationType></DisorderGeneAssociation>
          </DisorderGeneAssociationList>
        </Disorder>
        <Disorder><OrphaCode>98896</OrphaCode>
          <DisorderGeneAssociationList>
            <DisorderGeneAssociation><Gene><Symbol>DMD</Symbol></Gene>
              <DisorderGeneAssociationType><Name lang="en">Disease-causing germline mutation(s) (loss of function) in</Name></DisorderGeneAssociationType></DisorderGeneAssociation>
          </DisorderGeneAssociationList>
        </Disorder>
      </DisorderList>
    </JDBOR>
    """

    @Test("Orphanet's genes and inheritance make one line per disease-causing gene")
    func inheritanceFromXML() throws {
        let made = try #require(HealthTables.inheritanceTable(product6: Data(product6.utf8), product9: Data(product9.utf8)))
        #expect(made.genes == 2)
        #expect(made.text.hasPrefix("# Orphanet 2026-06-23 (www.orpha.net), CC BY 4.0"))
        #expect(made.text.contains("\nCFTR\tAR\n") && made.text.contains("\nDMD\tXLR\n") && !made.text.contains("MODX"))
        let file = FileManager.default.temporaryDirectory.appending(path: "inheritance-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: file) }
        try made.text.write(to: file, atomically: true, encoding: .utf8)
        #expect(HealthInheritance.load(file)?.modes("CFTR") == ["AR"])
    }

    @Test("Something that is not Orphanet's XML makes no table")
    func notOrphanet() {
        #expect(HealthTables.inheritanceTable(product6: Data("<html>error</html>".utf8), product9: Data(product9.utf8)) == nil)
    }

    @Test("UniProt's TSV gives each protein its first gene name")
    func geneNames() throws {
        let tsv = "Entry\tGene Names (primary)\nP13569\tCFTR\nQ9XXX1\t\nP11532\tDMD DMD2\n"
        let made = try #require(HealthTables.geneNamesTable(uniprotTSV: tsv))
        #expect(made.proteins == 2 && made.text.contains("\nP11532\tDMD\n") && made.text.contains("\nP13569\tCFTR\n"))
        let file = FileManager.default.temporaryDirectory.appending(path: "genes-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: file) }
        try made.text.write(to: file, atomically: true, encoding: .utf8)
        #expect(ProteinGenes.load(file) != nil)
    }

    /// With Orphanet's real files in GENACGT_HEALTH_SOURCES (en_product6.xml, en_product9_ages.xml, and, for the second check,
    /// uniprot.tsv with shipped_alphamissense_genes.tsv): the table made here is the one the script made from the same release.
    @Test("Orphanet's real release makes the table the script made", .enabled(if: ProcessInfo.processInfo.environment["GENACGT_HEALTH_SOURCES"] != nil))
    func sameAsTheScript() throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GENACGT_HEALTH_SOURCES"]!)
        let made = try #require(HealthTables.inheritanceTable(product6: try Data(contentsOf: folder.appending(path: "en_product6.xml")),
                                                              product9: try Data(contentsOf: folder.appending(path: "en_product9_ages.xml"))))
        let shipped = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/orphanet_inheritance.tsv"), encoding: .utf8)
        #expect(made.text == shipped)
        let genes = try #require(HealthTables.geneNamesTable(uniprotTSV: try String(contentsOf: folder.appending(path: "uniprot.tsv"), encoding: .utf8)))
        let now = Dictionary(uniqueKeysWithValues: genes.text.split(separator: "\n").dropFirst().map { line -> (String, String) in
            let f = line.split(separator: "\t"); return (String(f[0]), String(f[1])) })
        let old = try String(contentsOf: folder.appending(path: "shipped_alphamissense_genes.tsv"), encoding: .utf8).split(separator: "\n").dropFirst()
        let differ = old.filter { line in let f = line.split(separator: "\t"); return now[String(f[0])] != String(f[1]) }
        // UniProt renames and retires a few names between releases: almost every shipped name stays.
        #expect(Double(differ.count) < Double(old.count) * 0.01, "\(differ.count) of \(old.count) differ")
    }
}
