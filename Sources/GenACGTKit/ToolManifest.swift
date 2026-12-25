import Foundation

extension BinaryCatalog {
    /// BundledResources/upstream.tsv, written by scripts/bundle_binaries.sh and shipped with the app: each program's
    /// version and the upstream page of the release it was built from. It names no path of the Mac it was built on
    /// (MANIFEST.txt does, and stays out of the app).
    public static let upstreamsName = "upstream.tsv"

    /// The upstream page of each program's release, by tool name. A missing file gives none.
    public static func upstreams(in folder: URL) -> [String: URL] {
        guard let text = try? String(contentsOf: folder.appending(path: upstreamsName), encoding: .utf8) else { return [:] }
        return parseUpstreams(text)
    }

    /// Lines of tool, version, and upstream page, tab-separated. `#` starts a comment; a line without a page is skipped.
    public static func parseUpstreams(_ text: String) -> [String: URL] {
        var pages: [String: URL] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count >= 3, !fields[0].isEmpty, let url = URL(string: fields[2]), url.scheme == "https" else { continue }
            pages[fields[0]] = url
        }
        return pages
    }
}

/// What GenACGT uses each bundled program for, in the words the Tools window shows.
public enum ToolPurpose {
    public static func text(for tool: String) -> String? {
        switch tool {
        case "samtools":
            return "Sorts, indexes, and reads BAM and CRAM files; the Y and mtDNA pileups."
        case "bcftools":
            return "Calls variants: VCF and gVCF files, microarray exports, health reads."
        case BWAMem4.toolName:
            return "bwa mem in Rust, with the same records: Build CRAM's option, and the T2T of the haplogroup data."
        case "minibwa":
            return "The default aligner for GRCh37, GRCh38, and T2T; picks T2T candidates."
        case SamtoolsRS.folderName:
            return "samtools, bcftools, and minibwa in Rust, with the same output: it runs their commands, and builds minibwa’s index."
        default:
            return nil
        }
    }
}
