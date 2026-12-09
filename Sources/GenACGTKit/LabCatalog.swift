import Foundation

/// What GenACGT knows about labs and enrichment panels, read from `BundledResources/labs/catalog.json` (docs/LABS.md is made
/// from it): a lab is told by its kit-ID pattern, a capture panel by the words a lab's report uses. To teach GenACGT another,
/// add a line to the file: no code changes.
public struct LabCatalog: Sendable, Codable {
    public struct Lab: Sendable, Codable {
        public var name: String
        public var site: String?
        /// A regular expression the whole kit ID matches; none for a lab told some other way (Biocampus's padded numbers).
        public var kitID: String?
        public var tests: [String]
        public var note: String?
        /// The lab's Y capture test's name (Genopoisk's Strelka): a library enriched for the Y, like FTDNA's Big Y.
        public var yCapture: String?
    }

    public struct Panel: Sendable, Codable {
        public var name: String
        /// Lower-case words a report may use for it.
        public var aliases: [String]
        public var snps: String
        public var about: String
        public var source: String?
        /// The panel names the test ("Capture · 1240K"); the Y and mitochondrial modules do not.
        public var namesTest: Bool

        enum CodingKeys: String, CodingKey { case name, aliases, snps, about, source, namesTest = "names_test" }
    }

    public struct Words: Sendable, Codable {
        public var capture: [String]
        public var ancient: [String]
    }

    public var version: Int
    public var labs: [Lab]
    public var panels: [Panel]
    public var report: Words

    /// The catalog that ships with the app (its resources, else GENACGT_LABS, else the source tree a test runs in). Empty if none
    /// is found: then no lab is known by its pattern.
    public static let shared: LabCatalog = load() ?? LabCatalog(version: 0, labs: [], panels: [], report: Words(capture: [], ancient: []))

    public static func load() -> LabCatalog? {
        var places: [URL] = []
        if let path = ProcessInfo.processInfo.environment["GENACGT_LABS"] { places.append(URL(fileURLWithPath: path)) }
        if let resources = Bundle.main.resourceURL { places.append(resources.appending(path: "BundledResources/labs/catalog.json")) }
        // The source tree (swift test, swift run): Sources/GenACGTKit/LabCatalog.swift is two folders under the package. Debug
        // builds only: a release would carry the path of the Mac it was built on.
        #if DEBUG
        places.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BundledResources/labs/catalog.json"))
        #endif
        for place in places {
            if let data = try? Data(contentsOf: place), let catalog = try? decode(data) { return catalog }
        }
        return nil
    }

    public static func decode(_ data: Data) throws -> LabCatalog { try JSONDecoder().decode(LabCatalog.self, from: data) }

    /// The lab whose kit-ID pattern the whole kit ID matches.
    public func lab(forKitID kit: String) -> String? {
        labs.first { lab in
            guard let pattern = lab.kitID, let expression = try? NSRegularExpression(pattern: "^(?:\(pattern))$") else { return false }
            return expression.firstMatch(in: kit, range: NSRange(kit.startIndex..., in: kit)) != nil
        }?.name
    }

    /// The name of a lab's Y capture test (Genopoisk: Strelka).
    public func yCaptureName(lab: String?) -> String? {
        guard let lab else { return nil }
        return labs.first { $0.name.caseInsensitiveCompare(lab) == .orderedSame }?.yCapture
    }

    /// The panels a report text names, in the catalog's order.
    public func panels(in text: String) -> [Panel] {
        let lower = text.lowercased()
        return panels.filter { panel in panel.aliases.contains { lower.contains($0) } }
    }
}
