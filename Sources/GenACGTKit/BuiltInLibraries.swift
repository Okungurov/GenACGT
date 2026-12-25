import CLibdeflate
import Foundation

/// Libraries GenACGT carries inside other files, not as files of their own: htslib, htscodecs, and libdeflate are linked
/// into samtools and bcftools, and libdeflate is compiled into GenACGT itself (`Sources/CLibdeflate`). Developer › Bundled Tools
/// lists them under Built In; `tools/versions.json` approves their versions and `tools/check_tools.sh` checks them.
public struct BuiltInLibrary: Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    /// The version it was built at: read from the tools where they say it, else the pin it was built from.
    public let version: String
    /// The files it is inside ("samtools, bcftools, GenACGT").
    public let inside: String
    public let purpose: String
    /// The release page of that version.
    public let upstream: URL

    /// The libdeflate compiled into GenACGT, from its own header.
    public static let appLibdeflate = LIBDEFLATE_VERSION_STRING

    /// What samtools says of the htslib it carries (`samtools --version`): "Using htslib 1.25", and the features line
    /// with "libdeflate=yes" and "htscodecs=1.6.7".
    public struct HTSlibReport: Sendable, Equatable {
        public var htslib: String?
        public var htscodecs: String?
        public var hasLibdeflate = false

        public init(samtoolsVersionOutput text: String) {
            if let match = text.firstMatch(of: /Using htslib ([0-9][0-9A-Za-z.\-+]*)/) { htslib = String(match.1) }
            if let match = text.firstMatch(of: /htscodecs=([0-9][0-9A-Za-z.\-+]*)/) { htscodecs = String(match.1) }
            hasLibdeflate = text.contains("libdeflate=yes")
        }
    }

    /// The built-in libraries, with htslib's and htscodecs' versions as samtools reports them (nil while not read yet).
    /// libdeflate's version is GenACGT's own header's: the tools' htslib is built from the same release (`versions.json`,
    /// checked by `tools/check_tools.sh`), and samtools says only that it has one.
    public static func list(report: HTSlibReport?) -> [BuiltInLibrary] {
        var libraries: [BuiltInLibrary] = []
        let tools = report?.hasLibdeflate == true ? "samtools, bcftools, GenACGT" : "GenACGT"
        libraries.append(BuiltInLibrary(
            name: "libdeflate", version: appLibdeflate, inside: tools,
            purpose: "Packs and unpacks the gzip blocks of BAM, VCF, and FASTQ files, faster than zlib.",
            upstream: URL(string: "https://github.com/ebiggers/libdeflate/releases/tag/v\(appLibdeflate)")!))
        if let htslib = report?.htslib {
            libraries.append(BuiltInLibrary(
                name: "htslib", version: htslib, inside: "samtools, bcftools",
                purpose: "Reads and writes BAM, CRAM, and VCF files for samtools and bcftools.",
                upstream: URL(string: "https://github.com/samtools/htslib/releases/tag/\(htslib)")!))
        }
        if let codecs = report?.htscodecs {
            libraries.append(BuiltInLibrary(
                name: "htscodecs", version: codecs, inside: "htslib",
                purpose: "Compresses the reads, names, and qualities inside CRAM files.",
                upstream: URL(string: "https://github.com/samtools/htscodecs/releases/tag/v\(codecs)")!))
        }
        return libraries
    }
}
