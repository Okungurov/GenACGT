import AppKit
import SwiftUI

/// The references in one color each, everywhere a build is named: each takes the colour of a letter of GenACGT
/// (`Nucleotide`, the genome browsers' colours): T2T is T's red, GRCh38 G's orange, GRCh37 C's blue, and hg19, GRCh37's
/// coordinates under other names, C's blue paler. System colors, so each follows light and dark mode and Increase Contrast.
/// Warnings are yellow (`Palette.warning`), as macOS's own; errors stay red, always with their octagon and words.
enum ReferenceBuild: String, CaseIterable, Sendable {
    case ncbi36, hg19, grch37, grch38, t2t

    /// The build a text names: "T2T-CHM13", "T2T-hg", "chm13v2.0.fa", "GRCh37 · hs37d5.fa", "BAM-38", "hg19".
    init?(text: String) {
        guard let first = Self.all(in: text).first else { return nil }
        self = first
    }

    /// Every build a text names, T2T first.
    static func all(in text: String) -> [ReferenceBuild] {
        // "GRCh37 (hg19)" is GRCh37's title, not a second build: its hg19 names the same one.
        var t = text.lowercased()
        for alias in ["grch37 (hg19)", "grch37-hg19", "grch37_hg19"] { t = t.replacingOccurrences(of: alias, with: "grch37") }
        return [ReferenceBuild.t2t, .grch38, .hg19, .grch37, .ncbi36].filter { build in build.names.contains { t.contains($0) } }
    }

    /// Where the text names it ("GRCh37" in "BAM · GRCh37 · Illumina").
    func range(in text: String) -> Range<String.Index>? {
        names.lazy.compactMap { text.range(of: $0, options: .caseInsensitive) }.first
    }

    private var names: [String] {
        switch self {
        case .t2t: ["t2t", "chm13"]
        case .grch38: ["grch38", "hg38", "bam-38"]
        case .hg19: ["hg19"]
        case .grch37: ["grch37", "hs37", "b37", "bam-37"]
        case .ncbi36: ["ncbi36", "hg18"]
        }
    }

    var short: String {
        switch self {
        case .ncbi36: "NCBI36"
        case .hg19: "hg19"
        case .grch37: "GRCh37"
        case .grch38: "GRCh38"
        case .t2t: "T2T"
        }
    }

    var color: Color { Palette.build(self) }

    /// In a small circle: 19, 37, 38, T2T.
    var badge: String {
        switch self {
        case .ncbi36: "36"
        case .hg19: "19"
        case .grch37: "37"
        case .grch38: "38"
        case .t2t: "T2T"
        }
    }

    /// What the build is, for the badge's help.
    var detail: String {
        switch self {
        case .ncbi36: "NCBI36 (hg18): an old reference from 2006; realign to GRCh37, GRCh38, or T2T."
        case .hg19: "hg19 (UCSC): GRCh37's coordinates with chr1, chr2… names."
        case .grch37: "GRCh37 (hs37d5, hg19 coordinates): the build GEDmatch, 23andMe, and most labs use; its Y is half gaps."
        case .grch38: "GRCh38 (hg38): the current reference of most tools and clinics."
        case .t2t: "T2T-CHM13: the complete genome without gaps; reads Y and haplogroups best."
        }
    }
}

/// The four letters of DNA, and of GenACGT's name, in the genome browsers' colours (IGV's: A green, C blue, G orange, T red):
/// the builds take them (T2T T, GRCh38 G, GRCh37 C) and so does a run's progress, so a colour means one letter everywhere.
enum Nucleotide: String, CaseIterable, Sendable {
    case a = "A", c = "C", g = "G", t = "T"
}

extension Palette {
    /// One colour per letter: A green, C blue, G orange, T red.
    static func nucleotide(_ letter: Nucleotide) -> Color {
        switch letter {
        case .a: .green
        case .c: .blue
        case .g: .orange
        case .t: .red
        }
    }

    /// One color per reference build (see ReferenceBuild), by its letter.
    static func build(_ build: ReferenceBuild) -> Color {
        switch build {
        case .ncbi36: .gray
        case .hg19: paleBlue
        case .grch37: nucleotide(.c)
        case .grch38: nucleotide(.g)
        case .t2t: nucleotide(.t)
        }
    }

    /// Something to look at, not a failure: yellow, as macOS's caution sign, deepened in light mode so it reads on white.
    /// (Orange is G's.)
    static let warning = Color(nsColor: NSColor(name: "warning") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .systemYellow
            : NSColor.systemYellow.blended(withFraction: 0.4, of: .black) ?? .systemYellow
    })

    /// One color per kind of test, in the hues ACGT's letters leave free (red, orange, blue, green are the builds', yellow
    /// warnings'): a genome purple, a low-pass genome purple paler (the same test, thinner, as hg19 is GRCh37 paler), a chip
    /// brown (pink was taken for T's red), a Y-only test (Big Y, a Y cut) teal, a mixed sample the warning's yellow (with its
    /// triangle), a cut-out genome grey.
    static func test(_ kind: TestKind) -> Color {
        switch kind {
        case .genome: .purple
        case .lowPass: Color.purple.mix(with: .gray, by: 0.45)
        case .chip: .brown
        case .yOnly: .teal
        // Reads enriched by hybridisation capture (an ancient-DNA lab's 1240K): indigo, since pink was left to T's red.
        case .capture: .indigo
        case .mixed: warning
        // A genome the lab cut Y and MT out of: grey, a WGS that tells no haplogroup.
        case .cutOut: .gray
        case .none: .secondary
        case .onBuild(let build): Palette.build(build)
        }
    }

    /// hg19: C's blue paler, the same genome as GRCh37 under other names (chr1…).
    private static let paleBlue = Color(nsColor: NSColor(name: "hg19") { appearance in
        NSColor.systemBlue.blended(withFraction: 0.35, of: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .gray : .white) ?? .systemBlue
    })
}

/// A build as its number or name in its colour (37, 38, T2T) whose help says what it is and what it is for; with a label,
/// the full name (Settings › References).
struct BuildTag: View {
    let build: ReferenceBuild
    var label: String?
    /// Added to the help: what is on this build ("Coverage measured on …").
    var context: String?

    var body: some View {
        Group {
            // The build's colour alone, no circle or capsule round it (the person's choice, 19 November 2026: only Original
            // and Yours keep a shape). The slot keeps one width, so names after it still line up.
            if let label {
                Text(label)
            } else {
                Text(build.badge)
                    .frame(minWidth: 16, minHeight: 16)
            }
        }
        .font(.caption2.weight(.bold))
        .foregroundStyle(build.color)
        .lineLimit(1)
        .fixedSize()
        .help([build.detail, context].compactMap { $0 }.joined(separator: "\n\n"))
        .accessibilityLabel(build.short)
    }
}

/// The builds of a set of files as circles, each saying which files are on it.
struct BuildBadges: View {
    /// File name and the build it is on.
    let files: [(name: String, build: ReferenceBuild)]

    var body: some View {
        let builds = ReferenceBuild.allCases.filter { build in files.contains { $0.build == build } }
        HStack(spacing: 2) {
            ForEach(builds, id: \.self) { build in
                let names = files.filter { $0.build == build }.map(\.name)
                BuildTag(build: build, context: "On it: " + names.prefix(8).joined(separator: ", ") + (names.count > 8 ? ", …" : ""))
            }
        }
    }
}

/// Text that names a build: the name in its build's color, the rest as it was ("BAM · **GRCh37** · Illumina").
/// A list of several builds ("BAM-37, BAM-38, T2T") colors each.
struct BuildText: View {
    let text: String

    var body: some View {
        Text(attributed)
    }

    private var attributed: AttributedString {
        var result = AttributedString(text)
        result.foregroundColor = nil
        for build in ReferenceBuild.all(in: text) {
            guard let range = build.range(in: text),
                  let start = AttributedString.Index(range.lowerBound, within: result),
                  let end = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[start..<end].foregroundColor = build.color
            result[start..<end].inlinePresentationIntent = .stronglyEmphasized
        }
        return result
    }
}


/// The kind of test a kit is, for its badge's color.
enum TestKind: Hashable {
    case genome, lowPass, chip, yOnly, capture, mixed, cutOut, none
    /// A Y test (Big Y, a Y capture, a Y cut) in the colour of the build its reads are on: Big Y on GRCh38 orange, Strelka on
    /// T2T red (9 December 2026, the person's rule); `yOnly`'s teal when the build is not known.
    case onBuild(ReferenceBuild)
}
