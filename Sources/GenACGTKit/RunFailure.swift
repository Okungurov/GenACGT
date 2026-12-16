import Foundation

/// A failed run said plainly, and an error report that is safe to send.
///
/// A tool's own message ("Random alignment retrieval only works for indexed SAM.gz, BAM or CRAM files.") tells the person
/// nothing they can act on. `explain` turns the ones GenACGT knows into what happened and what to do; the tool's words stay
/// under "Details". `report` is the text of Copy Error Report: what failed and the tool's last words with every path,
/// name, and number of a kit taken out. GenACGT sends nothing itself: the person copies the report and sends it, or does not.
public enum RunFailure {
    public struct Explanation: Sendable, Equatable {
        public var what: String
        public var fix: String
    }

    /// Known messages, by a phrase in the tool's own text.
    public static func explain(_ raw: String) -> Explanation? {
        let text = raw.lowercased()
        let table: [(phrase: String, what: String, fix: String)] = [
            ("random alignment retrieval only works for indexed",
             "The file has no index, so a part of it (a chromosome) can’t be read on its own.",
             "Run it again: GenACGT builds the index itself (a few minutes for a genome). Nothing else is needed."),
            ("no space left on device",
             "The disk is full.",
             "Free space on the disk that holds Temp or Results (Settings › Folders), or choose Temp on the Mac’s internal disk, then run again."),
            ("permission denied",
             "macOS did not let GenACGT write or read there.",
             "Open System Settings › Privacy & Security › Files and Folders (or Full Disk Access) and allow GenACGT, or choose another folder."),
            ("operation not permitted",
             "macOS did not let GenACGT write or read there.",
             "Allow GenACGT access to that disk or folder in System Settings › Privacy & Security, then run again."),
            ("failed to find a file header with usable read groups",
             "A tool could not match the file to its read group.",
             "A folder or file name with spaces or unusual characters can cause it. Run again; if it repeats, copy the error report."),
            ("eof marker is absent",
             "The file is cut short: its end is missing. A download or copy did not finish.",
             "Copy or download the file again and check its MD5 (Source › Verify MD5…)."),
            ("truncated file",
             "The file is cut short. A download or copy did not finish.",
             "Copy or download the file again and check its MD5 (Source › Verify MD5…)."),
            ("not sorted",
             "The file is not sorted by position, so it can’t be read by region.",
             "Sort it first (Generate › BAM from its reads), or use the lab’s FASTQ."),
            ("failed to open reference file",
             "The reference genome this file needs is not here: it was moved, renamed, or put in the Trash.",
             "Download it in Settings › References (one in the Trash is taken back from there), or choose the folder that holds it."),
            ("unable to open reference",
             "The reference genome this file needs is not here.",
             "Download it in Settings › References, or choose the folder that holds it."),
            ("reference sequence",
             "The file was aligned to a different reference than the one found.",
             "Choose the reference of the same build (Settings › References)."),
            ("run's folder is gone",
             "The folder this run worked in is gone: its disk was disconnected, or the folder was deleted or moved while the run went.",
             "Connect the disk or put the kit's folder back, then start the run again. Nothing is wrong with GenACGT."),
            // After the reference rows: a missing reference says so above. A file gone to a cloud drive or another disk
            // (PersonP's CRAM, 13 December 2026) was told by its echo down the pipe, "Failed to read from standard input".
            ("no such file or directory",
             "A file this run reads is not on this Mac: it was moved, renamed, put in the Trash, or is kept on a disk or cloud drive that isn’t here.",
             "Put the file back or connect its disk (a cloud drive’s file: download it first), then run again. Details names the file."),
            ("could not start a tool",
             "A tool GenACGT needs could not start.",
             "Reinstall GenACGT, or copy the error report if it repeats."),
        ]
        for row in table where text.contains(row.phrase) { return Explanation(what: row.what, fix: row.fix) }
        return nil
    }

    /// Takes a person's data out of a tool's words: every absolute path becomes <folder>/<file .ext>, Kit IDs and names inside it
    /// go with it, and long digit runs (kit numbers, sample numbers) become #.
    public static func scrubbed(_ text: String) -> String {
        var result = text
        // A path: from a slash to the next space or quote, with spaces allowed inside until a known file ending.
        // A space belongs to the path when another path step follows it before the line ends or a stop character: a kit
        // folder named "@Folder_A Anna Example" left the person's name in the report when the path stopped at its space.
        let pathPattern = #"(?:/(?:[^\s/"'<>|:,;()\[\]]|[ ](?=[^\n"'<>|:,;()\[\]/]*/))+)+"#
        if let regex = try? NSRegularExpression(pattern: pathPattern) {
            let ns = result as NSString
            var out = ""
            var last = 0
            for match in regex.matches(in: result, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
                let path = ns.substring(with: match.range)
                out += placeholder(for: path)
                last = match.range.location + match.range.length
            }
            out += ns.substring(from: last)
            result = out
        }
        if let digits = try? NSRegularExpression(pattern: #"\d{6,}"#) {
            result = digits.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: (result as NSString).length), withTemplate: "#")
        }
        return result
    }

    private static func placeholder(for path: String) -> String {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        // Tools and the app's own folders stay readable; a person's file keeps only its ending.
        if path.contains("/BundledResources/bin/") { return "<tool>/" + name }
        if name.contains(".") {
            let ending = name.split(separator: ".").dropFirst().joined(separator: ".")
            return "<file>." + ending
        }
        return "<folder>"
    }

    /// The text of Copy Error Report.
    public static func report(title: String, raw: String, appVersion: String, system: String, explanation: Explanation? = nil) -> String {
        var lines = ["GenACGT error report", "App: \(appVersion)", "macOS: \(system)", "Run: \(scrubbed(title))"]
        if let explanation { lines.append("Shown to the person: \(explanation.what)") }
        lines.append("Tool’s words: \(scrubbed(raw))")
        lines.append("Left out: file and folder names, kit and sample numbers, people’s names. Nothing was sent: this text was copied.")
        return lines.joined(separator: "\n")
    }
}
