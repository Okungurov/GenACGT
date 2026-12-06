import Foundation
import GenACGTKit

extension AppModel {
    /// The sequencing centre's small files beside a kit's lanes (MGI's report, statistics, sums, the lane's line, finished.txt):
    /// once what they say is in the lane's record (the database) and the files themselves are kept in it, compressed
    /// (keepsakes), they go to the Trash: the kit's folder holds the reads. A lane whose record lacks anything its files
    /// said (counts, the run, a sum) keeps its files. The lab's sums become the expected sums for Verify MD5. A test store
    /// touches /tmp only. One line in the kit's history; the Source list is brought up to date so it is not read as files lost.
    func settleLaneFiles(_ workspace: SessionWorkspace) {
        let id = workspace.sessionID
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        let fm = FileManager.default
        var trashed: [URL] = []
        var finished: Set<URL> = []
        var allDone = true
        for input in workspace.fastqInputs {
            guard let r1 = input.files.first, let record = workspace.lanes[input.id] else { allDone = false; continue }
            let files = SequencingDelivery.companionFiles(for: r1)
            if let finish = SequencingDelivery.finishedFile(for: r1) { finished.insert(finish) }
            guard !files.isEmpty else { continue }
            // The record must be in the database as read, and complete.
            guard SequencingDelivery.isComplete(record, for: r1),
                  let stored = FileResults.read("lane", for: r1), (try? JSONDecoder().decode(LaneRecord.self, from: stored)) == record else { allDone = false; continue }
            guard files.allSatisfy({ (try? vault.keep($0, in: id)) != nil && ((try? vault.keepsakeData($0.path, in: id)) != nil) }) else { allDone = false; continue }
            for (name, sum) in record.md5 {
                let file = r1.deletingLastPathComponent().appending(path: name)
                let key = ChecksumStore.expectedKey(file)
                if session.overrides[key] == nil {
                    try? vault.setOverride(id, key: key, value: sum)
                    cacheOverride(id, key: key, value: sum)
                }
            }
            for file in files where !(Store.isOverridden && !Store.isTemporary(file)) {
                if (try? fm.trashItem(at: file, resultingItemURL: nil)) != nil { trashed.append(file) }
            }
        }
        // finished.txt describes the whole delivery: it goes when every lane's record holds what it said.
        if allDone, !workspace.fastqInputs.isEmpty, workspace.fastqInputs.allSatisfy({ workspace.lanes[$0.id]?.deliveryEnd != nil }) {
            for file in finished where fm.fileExists(atPath: file.path) && (try? vault.keep(file, in: id)) != nil && !(Store.isOverridden && !Store.isTemporary(file)) {
                if (try? fm.trashItem(at: file, resultingItemURL: nil)) != nil { trashed.append(file) }
            }
        }
        guard !trashed.isEmpty else { return }
        updateSourceList(id, removing: trashed)
        note(.storage, "Lab’s lane files read and kept: \(trashed.count) to the Trash",
             "What they say (machine, when each run began, read counts, quality, library, the lab’s sums) is in the kit’s database, and the files themselves are kept in it, compressed. The reads stay.\n"
             + trashed.map(\.lastPathComponent).sorted().joined(separator: "\n"), session: id)
    }
}
