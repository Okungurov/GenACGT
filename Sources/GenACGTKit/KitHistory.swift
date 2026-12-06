import Foundation

/// The rules of a kit's history: the journal (the events table), shown with the kit's runs in Kit History.
///
/// A line says once what happened to the kit: what came into Source and went, what GenACGT did with the files (moved,
/// sent to the Trash, made), what was found or checked, and what the person changed. A line that says again what the
/// history already says is not written (`isRepeat`). GenACGT's own decisions ("no Y search: a woman's kit"), its failed
/// tries (Problems shows those while they stand), clicks, and a run's start (the run is a line of its own) are not
/// history; nor is a health finding: a health line says what was read, never what was found. Until 20 November 2026 the
/// journal held all of them, 45% of it lines said before.
public enum KitHistory {
    /// The event says again what the history says: word for word the kit's last line, or, for a haplogroup, the same branch
    /// as the last call of its kind (Y, mtDNA, a split), whatever file or build it was read from this time.
    public static func isRepeat(_ event: JournalEvent, after earlier: [JournalEvent]) -> Bool {
        if let call = haplogroupCall(event) {
            let last = earlier.filter { $0.kind == .haplogroup && haplogroupCall($0)?.key == call.key }.max { $0.at < $1.at }
            return last.flatMap(haplogroupCall)?.branch == call.branch
        }
        guard let last = earlier.max(by: { $0.at < $1.at }) else { return false }
        return last.kind == event.kind && last.title == event.title && last.detail == event.detail
    }

    /// A haplogroup line's kind of call and the branch it names: "Y R-Y601254 · GRCh37" is (Y, R-Y601254), "mtDNA H2a2a1 ·
    /// new MTree" (mtDNA, H2a2a1); a split by person is one call of its own, named by its whole line.
    static func haplogroupCall(_ event: JournalEvent) -> (key: String, branch: String)? {
        guard event.kind == .haplogroup else { return nil }
        for key in ["Y", "mtDNA"] where event.title.hasPrefix(key + " ") {
            let rest = event.title.dropFirst(key.count + 1)
            let branch = rest.components(separatedBy: " · ").first ?? String(rest)
            return (key, branch.trimmingCharacters(in: .whitespaces))
        }
        return ("other", event.title)
    }
}
