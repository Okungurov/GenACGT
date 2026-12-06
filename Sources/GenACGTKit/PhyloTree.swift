import Foundation

/// PhyloTree 17 (Mannis van Oven, 2015), as haplogrep keeps it rCRS-oriented (genepi/phylotree-rcrs-17, MIT, Institute of
/// Genetic Epidemiology, Innsbruck): the tree whose names 23andMe and other chip tests print for a mitochondrion. A chip's
/// name for a sample is the haplogroup whose variants at the chip's positions best match the sample's there, by haplogrep's
/// weighted Kulczynski measure; on this Mac's 15 kept haplogrep chip names it gives the same 15 (5 December 2026). PhyloTree
/// has not changed since 2016, so a name made once stays right.
public struct PhyloTree: Sendable {
    public struct Group: Sendable, Equatable {
        public var name: String
        /// The group's bases where they differ from rCRS: every substitution on the path from rCRS (H2a2a1, the root of the
        /// rCRS-oriented tree), a change back to rCRS's base removing one. Insertions and deletions are left out (a chip reads none).
        public var expected: [Int: Character]
    }

    public var groups: [Group]
    /// haplogrep's weight of each substitution ("16311C": 1.6): a variant that arose many times on the tree weighs little.
    public var weights: [String: Double]

    /// tree.xml and weights.txt of the repository, and rCRS as bases.
    public static func parse(xml: Data, weights: String, rCRS: String) -> PhyloTree? {
        let reader = Reader(rCRS: Array(rCRS.uppercased()))
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        guard parser.parse() else { return nil }
        let groups = reader.groups.filter { !$0.name.isEmpty }
        guard !groups.isEmpty else { return nil }
        var table: [String: Double] = [:]
        for line in weights.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            if fields.count >= 2, let weight = Double(fields[1]) { table[String(fields[0])] = weight }
        }
        return PhyloTree(groups: groups, weights: table)
    }

    /// BundledResources/haplogroups: phylotree17/tree.xml.gz (2 MB of XML in 137 kB), phylotree17/weights.txt, rCRS.fa.
    public static func bundled(in folder: URL) -> PhyloTree? {
        let tree = folder.appending(path: "phylotree17", directoryHint: .isDirectory)
        guard let xml = Gzip.text(of: tree.appending(path: "tree.xml.gz")).map({ Data($0.utf8) }),
              let weights = try? String(contentsOf: tree.appending(path: "weights.txt"), encoding: .utf8),
              let fasta = try? String(contentsOf: folder.appending(path: "rCRS.fa"), encoding: .utf8) else { return nil }
        return parse(xml: xml, weights: weights, rCRS: fasta.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix(">") }.joined())
    }

    /// What a chip reading these positions (rCRS numbering) would name the sample: the best-matching group and its quality,
    /// 0 to 1. Only substitutions count. Nil when the chip reads none of the sample's variants and expects none.
    public func chipName(_ polymorphisms: [String], covered: Set<Int>) -> MTHaplogroup? {
        var sample: [Int: Character] = [:]
        for variant in polymorphisms {
            guard let base = variant.last, "ACGT".contains(base), let position = Int(variant.dropLast()), covered.contains(position) else { continue }
            sample[position] = base
        }
        guard !sample.isEmpty else { return nil }
        func weight(_ position: Int, _ base: Character) -> Double { weights["\(position)\(base)"] ?? 1 }
        let sampleWeight = sample.reduce(0) { $0 + weight($1.key, $1.value) }
        var best: (group: Group, quality: Double)?
        for group in groups {
            var expected = 0.0, found = 0.0
            for (position, base) in group.expected where covered.contains(position) {
                let w = weight(position, base)
                expected += w
                if sample[position] == base { found += w }
            }
            guard expected > 0 else { continue }
            let quality = 0.5 * (found / expected + found / sampleWeight)
            if best == nil || quality > best!.quality { best = (group, quality) }
        }
        guard let best, best.quality > 0 else { return nil }
        return MTHaplogroup(haplogroup: best.group.name, quality: (best.quality * 100).rounded() / 100, variants: sample.count)
    }

    /// Walks the nested haplogroups: each takes its parent's bases, then its own substitutions; a base back to rCRS's goes.
    private final class Reader: NSObject, XMLParserDelegate {
        let rCRS: [Character]
        var groups: [Group] = []
        /// Each open group: where it stands in `groups` and its bases so far.
        private var stack: [(index: Int, expected: [Int: Character])] = []
        private var text = ""
        private var inPoly = false

        init(rCRS: [Character]) { self.rCRS = rCRS }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            switch element {
            // A group stands before its children (written in when it ends): of two groups a chip matches as well, the
            // higher wins, as in haplogrep (a K1c1e genome on a chip without K1c1e's position is K1c1).
            case "haplogroup":
                groups.append(Group(name: attributes["name"] ?? "", expected: [:]))
                stack.append((groups.count - 1, stack.last?.expected ?? [:]))
            case "poly": inPoly = true; text = ""
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { if inPoly { text += string } }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            switch element {
            case "poly":
                inPoly = false
                let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !stack.isEmpty, let base = token.last, "ACGT".contains(base), let position = Int(token.dropLast()),
                      position >= 1, position <= rCRS.count else { return }
                if rCRS[position - 1] == base { stack[stack.count - 1].expected[position] = nil }
                else { stack[stack.count - 1].expected[position] = base }
            case "haplogroup":
                if let open = stack.popLast() { groups[open.index].expected = open.expected }
            default: break
            }
        }
    }
}
