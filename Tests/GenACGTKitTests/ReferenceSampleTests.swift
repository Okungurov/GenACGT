import Foundation
import Testing
@testable import GenACGTKit

@Suite struct ReferenceSampleTests {
    /// A FASTA of two contigs, 10 bases a line: chr1 is ACGT repeated (soft-masked in its second half), chr2 a gap of N
    /// between two stretches of G.
    func fasta() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-refsample-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let chr1 = String(repeating: "ACGT", count: 10) + String(repeating: "acgt", count: 10)   // 80 bases
        let chr2 = String(repeating: "G", count: 1_000) + String(repeating: "N", count: 3_000) + String(repeating: "G", count: 1_000)
        func lines(_ s: String) -> String {
            stride(from: 0, to: s.count, by: 10).map { i in
                let a = s.index(s.startIndex, offsetBy: i), b = s.index(a, offsetBy: min(10, s.count - i))
                return String(s[a..<b])
            }.joined(separator: "\n") + "\n"
        }
        let head1 = ">chr1\n", head2 = ">chr2\n"
        let body1 = lines(chr1)
        let text = head1 + body1 + head2 + lines(chr2)
        let url = folder.appending(path: "ref.fa")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let offset2 = head1.utf8.count + body1.utf8.count + head2.utf8.count
        let fai = "chr1\t80\t\(head1.utf8.count)\t10\t11\nchr2\t\(chr2.count)\t\(offset2)\t10\t11\n"
        try fai.write(to: URL(fileURLWithPath: url.path + ".fai"), atomically: true, encoding: .utf8)
        return url
    }

    @Test func readsTheRealBasesAtEvenPlaces() throws {
        let url = try fasta()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let index = try #require(ReferenceSample.index(of: url))
        let entry = try #require(ReferenceSample.entry(for: "1", in: index))
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        // 8 places: the middles of 10-base stretches, positions 5, 15, … 75; ACGT repeats, so position p is "ACGT"[p % 4].
        let bases = ReferenceSample.bases(of: entry, count: 8, in: file)
        let acgt: [Character] = ["A", "C", "G", "T"]
        let expected: [Character?] = (0..<8).map { (i: Int) -> Character? in acgt[(i * 10 + 5) % 4] }
        #expect(bases == expected)
    }

    @Test func aGapReadsAsNoBase() throws {
        let url = try fasta()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let index = try #require(ReferenceSample.index(of: url))
        let entry = try #require(ReferenceSample.entry(for: "2", in: index))
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let bases = ReferenceSample.bases(of: entry, count: 5, in: file)
        // Places at 500, 1,500, 2,500…: the first in the G before the gap; the second 2,500 N before its end, more than the
        // look-ahead: a gap.
        #expect(bases[0] == "G")
        #expect(bases[1] == nil)
    }

    @Test func namesWithAndWithoutChr() {
        let entry = ReferenceSample.Entry(name: "chrM", length: 16_569, offset: 0, lineBases: 60, lineWidth: 61)
        #expect(ReferenceSample.entry(for: "MT", in: ["chrM": entry]) == entry)
        #expect(ReferenceSample.entry(for: "1", in: ["1": entry]) == entry)
    }
}
