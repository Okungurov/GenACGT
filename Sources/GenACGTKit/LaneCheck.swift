import Foundation

/// Whether a kit's FASTQ lanes are all there and whole: every lane has both mates, and each file's MD5 (read once by
/// GenACGT) is the sum the lab published for it (`LaneRecord.md5`, kept in the database from the lab's .md5 files, so it works
/// after those files are gone). The lab's sum is the proof that a download is whole: it needs every byte. What cannot be told
/// from a folder is a lane the lab sent that never arrived at all: the lab's own list of lanes (its report or e-mail) says that.
public enum LaneCheck {
    public struct File: Sendable, Equatable {
        public var url: URL
        public var labSum: String?
        public var actualSum: String?
        public var matches: Bool? { labSum.flatMap { lab in actualSum.map { $0 == lab } } }
    }

    public struct Summary: Sendable, Equatable {
        public var lanes: Int
        public var files: [File]
        /// Lanes with only one mate.
        public var singleMates: [String]
        public var verified: Int { files.filter { $0.matches == true }.count }
        public var differing: [File] { files.filter { $0.matches == false } }
        /// With a lab sum, not yet read by GenACGT.
        public var toCheck: [File] { files.filter { $0.labSum != nil && $0.actualSum == nil } }
        public var noLabSum: Int { files.filter { $0.labSum == nil }.count }

        public enum Verdict: Sendable { case good, poor, pending, unknown }
        public var verdict: Verdict {
            if !differing.isEmpty || !singleMates.isEmpty { return .poor }
            if files.isEmpty || verified == 0 && noLabSum == files.count { return .unknown }
            return toCheck.isEmpty && noLabSum == 0 ? .good : .pending
        }

        /// One line: "11 lanes · all 22 files match the lab’s sums".
        public var text: String {
            var parts = ["\(lanes) \(lanes == 1 ? "lane" : "lanes")"]
            if !singleMates.isEmpty { parts.append("\(singleMates.count) with one mate only: \(singleMates.prefix(2).joined(separator: ", "))") }
            if !differing.isEmpty { parts.append("\(differing.count) of \(files.count) files differ from the lab’s sum: download \(differing.count == 1 ? "it" : "them") again") }
            else if verdict == .good { parts.append("all \(files.count) files match the lab’s sums") }
            else if files.contains(where: { $0.labSum != nil }) { parts.append("\(verified) of \(files.count) files checked against the lab’s sums") }
            else { parts.append("the lab sent no sums: the files can’t be checked for a complete download") }
            return parts.joined(separator: " · ")
        }
    }

    /// `pairs`: each lane's files (R1, then R2 when there is one); `labSum`: the lab's sum for a file by its name;
    /// `actual`: the sum GenACGT read from the file, when it has.
    public static func evaluate(pairs: [[URL]], labSum: (String) -> String?, actual: (URL) -> String?) -> Summary {
        var files: [File] = [], single: [String] = []
        for pair in pairs {
            if pair.count == 1, !pair[0].lastPathComponent.lowercased().contains("single") { single.append(pair[0].lastPathComponent) }
            for url in pair {
                files.append(File(url: url, labSum: labSum(url.lastPathComponent).map { $0.lowercased() }, actualSum: actual(url).map { $0.lowercased() }))
            }
        }
        return Summary(lanes: pairs.count, files: files, singleMates: single)
    }
}
