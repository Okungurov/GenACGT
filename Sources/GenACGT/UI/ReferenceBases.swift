import Foundation
import GenACGTKit
import Observation

/// The real bases of the reference a run reads, for the genome strip (16 December 2026, the person's wish): one base a
/// megabase along each chromosome (about 3,100 for a genome), read once a launch per build off the main thread through
/// the FASTA's .fai (Kit `ReferenceSample`: about 3,100 short reads, tens of milliseconds, a few kilobytes kept). Nothing
/// is read until a strip asks; no FASTA here, a compressed one, or no .fai: none, and the strip draws its pattern as before.
@MainActor @Observable
final class ReferenceBases {
    static let shared = ReferenceBases()

    /// The Reference folder, asked when a build's bases are first wanted (set at launch by the app's model).
    @ObservationIgnored var folder: () -> URL? = { nil }

    /// By build, by chromosome as the strip names it ("1", "X", "MT"): the bases, nil where the reference has a gap.
    private(set) var table: [GenomeBuild: [String: [Nucleotide?]]] = [:]
    @ObservationIgnored private var asked: Set<GenomeBuild> = []

    /// One sample per this many bases.
    nonisolated static let spacing = 1_000_000

    /// The bases of a chromosome of the build an assembly names ("GRCh38", "T2T-hg"); nil until read or when they can't be.
    func bases(assembly: String?, chromosome: String) -> [Nucleotide?]? {
        guard let build = Self.build(of: assembly) else { return nil }
        if let found = table[build] { return found[chromosome] }
        load(build)
        return nil
    }

    static func build(of assembly: String?) -> GenomeBuild? {
        switch assembly.flatMap(ReferenceBuild.init(text:)) {
        case .t2t?: .t2t
        case .grch38?: .grch38
        case .grch37?, .hg19?: .grch37
        default: nil
        }
    }

    private func load(_ build: GenomeBuild) {
        guard !asked.contains(build), let folder = folder() else { return }
        asked.insert(build)
        Task {
            let found = await Task.detached(priority: .utility) { Self.read(build, in: folder) }.value
            if let found { table[build] = found }
        }
    }

    /// Every chromosome's samples from the build's FASTA in the folder, or nil.
    nonisolated static func read(_ build: GenomeBuild, in folder: URL) -> [String: [Nucleotide?]]? {
        let statuses = ReferenceGuardian.fastaFiles(in: folder).map { ReferenceGuardian.inspect(fasta: $0) }
        guard let fasta = ReferenceGuardian.reference(for: build, among: statuses.filter { $0.compression == .none })?.fasta,
              let index = ReferenceSample.index(of: fasta), let file = try? FileHandle(forReadingFrom: fasta) else { return nil }
        defer { try? file.close() }
        var table: [String: [Nucleotide?]] = [:]
        for name in (1...22).map(String.init) + ["X", "Y", "MT"] {
            guard let entry = ReferenceSample.entry(for: name, in: index) else { continue }
            let count = max(4, entry.length / spacing)
            table[name] = ReferenceSample.bases(of: entry, count: count, in: file).map { $0.flatMap { Nucleotide(rawValue: String($0)) } }
        }
        return table.isEmpty ? nil : table
    }
}
