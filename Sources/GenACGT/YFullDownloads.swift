import GenACGTKit
import SwiftUI

/// Downloads YFull's tree and YBrowse's SNP positions, then joins them into GenACGT's marker list.
/// About 55 MB; kept in Application Support/GenACGT/yfull.
@Observable
final class YFullDownloader {
    enum State: Equatable {
        case idle
        case downloading(step: Int, of: Int, name: String)
        case preparing
        case failed(String)
    }

    private(set) var state: State = .idle
    /// Bumped when new data is ready, so views read the version again.
    private(set) var revision = 0
    var isWorking: Bool {
        switch state { case .downloading, .preparing: true; default: false }
    }

    static var folder: URL { Store.supportFolder.appending(path: "yfull", directoryHint: .isDirectory) }
    var data: YFullData { YFullData(folder: Self.folder) }

    /// YFull publishes the YTree once a month and the MTree on the 1st (13 December 2026, the person's word): once this
    /// month's tree has come, GitHub is not asked again until the next month; until then once a day at most (Kit
    /// `TreeSchedule`). The times are kept across launches (defaults yfull.lastCheck, yfull.lastNewTree,
    /// yfull.lastMTreeCheck, yfull.lastNewMTree; a test store keeps them for this launch only).
    private static func stored(_ key: String) -> Date? {
        Store.isOverridden ? nil : UserDefaults.standard.object(forKey: key) as? Date
    }
    private static func store(_ date: Date, _ key: String) {
        if !Store.isOverridden { UserDefaults.standard.set(date, forKey: key) }
    }
    /// When the YTree was last compared with YFull's current version.
    @ObservationIgnored private var lastCheck: Date? = YFullDownloader.stored("yfull.lastCheck") {
        didSet { if let lastCheck { Self.store(lastCheck, "yfull.lastCheck") } }
    }
    /// When a new YTree last arrived.
    @ObservationIgnored private var lastNewTree: Date? = YFullDownloader.stored("yfull.lastNewTree") {
        didSet { if let lastNewTree { Self.store(lastNewTree, "yfull.lastNewTree") } }
    }
    /// When YBrowse's list was last asked for (while the positions are kept ones, again after a day: YBrowse updates every 24 hours).
    @ObservationIgnored private var lastPositionsTry: Date?
    /// Why the last preparation placed the tree with the positions known before (YBrowse not reached, or its list fell
    /// short), for Settings; nil when YBrowse's list was used. This launch only: after it, Settings says it in general.
    private(set) var positionsProblem: String?

    /// Before a Y search and at the daily check: asks GitHub for YFull's current tree version (a few bytes, when
    /// `TreeSchedule` says) and downloads the new tree when it has moved on, then runs `then`. Without a downloaded tree, or offline, `then` runs at once.
    func refreshIfNewer(force: Bool = false, then: @escaping @MainActor () -> Void) {
        // A tree placed with the positions known before (YBrowse not reached): YBrowse is asked again, once a day at most
        // (Thomas Krahn: YBrowse updates every 24 hours), whatever the month's tree did
        // (not from a test store: 37 MB from YSEQ's server for a snapshot).
        let retryPositions = !Store.isOverridden && data.positionsAreKept
            && lastPositionsTry.map { Date.now.timeIntervalSince($0) > 24 * 3600 } ?? true
        let treeDue = force || TreeSchedule.isDue(lastCheck: lastCheck, lastNew: lastNewTree)
        guard data.isReady, !isWorking, treeDue || retryPositions,
              let url = YFullData.sources.first(where: { $0.name == "current_version.txt" })?.url else { then(); return }
        guard treeDue else { download(positionsOnly: true, then: then); return }
        lastCheck = .now
        let current = data.treeVersion
        Task {
            let version = await Self.publishedVersion(url)
            if let version, version != current {
                download {
                    if self.data.treeVersion == version { self.lastNewTree = .now }
                    then()
                }
            }
            else if retryPositions { download(positionsOnly: true, then: then) }
            else { then() }
        }
    }

    // MARK: MTree (mtDNA)

    /// YFull's MTree, read once per version (5 MB of JSON).
    @ObservationIgnored private var mtreeCache: (version: String, tree: YFullMTree)?
    @ObservationIgnored private var lastMTreeCheck: Date? = YFullDownloader.stored("yfull.lastMTreeCheck") {
        didSet { if let lastMTreeCheck { Self.store(lastMTreeCheck, "yfull.lastMTreeCheck") } }
    }
    /// When a new MTree last arrived.
    @ObservationIgnored private var lastNewMTree: Date? = YFullDownloader.stored("yfull.lastNewMTree") {
        didSet { if let lastNewMTree { Self.store(lastNewMTree, "yfull.lastNewMTree") } }
    }
    private(set) var mtreeState: State = .idle

    /// The app's bundled data folder (set once by the model): its haplogroups folder holds the MTree shipped with the app.
    @ObservationIgnored var bundledData: URL?

    /// On a first launch, with no YFull data downloaded yet, the YTree, YBrowse's joined list, and the hg38 to hg19 chain
    /// shipped with the app are copied into the data folder: the Y search works at once and offline, and a newer tree
    /// or list is downloaded later as before. Nothing is replaced; the version file is copied last, so the data is
    /// ready only when all of it is there.
    func seedShipped() {
        guard !Store.isOverridden, let shipped = bundledData?.appending(path: "haplogroups/yfull", directoryHint: .isDirectory) else { return }
        let fm = FileManager.default
        let mine = data
        guard ![mine.treeURL, mine.markersURL, mine.versionURL].contains(where: { fm.fileExists(atPath: $0.path) }) else { return }
        var copied: [URL] = []
        do {
            try fm.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            for name in ["current_tree.json", "markers_hg38.tsv", "hg38ToHg19.over.chain.gz", "version.txt"] {
                let to = Self.folder.appending(path: name)
                guard !fm.fileExists(atPath: to.path) else { continue }
                try fm.copyItem(at: shipped.appending(path: name), to: to)
                copied.append(to)
            }
        } catch {
            // A partial copy is removed, so the next launch tries again from nothing.
            for url in copied { try? fm.removeItem(at: url) }
        }
    }

    /// The downloaded MTree and its version, parsed on first use; before any download, the one shipped with the app, so
    /// the mitochondrion is named on a first launch and with no network.
    var mtree: (version: String, tree: YFullMTree)? {
        guard let (file, version) = mtreeFile else { return nil }
        if let cached = mtreeCache, cached.version == version { return cached }
        guard let raw = try? Data(contentsOf: file), let tree = try? YFullMTree.parse(raw) else { return nil }
        mtreeCache = (version, tree)
        return mtreeCache
    }

    /// The MTree's version alone, from its version file: what the rechecks compare, with no tree read.
    var mtreeVersion: String? { mtreeFile?.version }

    /// The MTree in use: the downloaded one, else the one shipped with the app, and its version.
    private var mtreeFile: (url: URL, version: String)? {
        let data = data
        let shipped = bundledData?.appending(path: "haplogroups", directoryHint: .isDirectory)
        let file = data.hasMTree ? data.mtreeURL : shipped?.appending(path: "current_mtree.json")
        let named = data.hasMTree ? data.mtreeVersion
            : shipped.flatMap { try? String(contentsOf: $0.appending(path: "mtree_version.txt"), encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let file, let named else { return nil }
        return (file, named)
    }

    /// Before an mtDNA call (and when a session opens): with YFull's data chosen in Settings (the YTree is downloaded),
    /// the MTree comes too, and a newer one replaces it (checked as `TreeSchedule` says). Offline, nothing changes.
    func refreshMTreeIfNewer(force: Bool = false, then: @escaping @MainActor () -> Void) {
        guard data.isReady || data.hasMTree, mtreeState == .idle || isFailed(mtreeState),
              force || TreeSchedule.isDue(lastCheck: lastMTreeCheck, lastNew: lastNewMTree),
              let url = YFullData.mtreeSources.first(where: { $0.name == "mtree_version.txt" })?.url else { then(); return }
        lastMTreeCheck = .now
        let current = data.mtreeVersion
        Task {
            let version = await Self.publishedVersion(url)
            if let version, version != current {
                downloadMTree {
                    if self.data.mtreeVersion == version { self.lastNewMTree = .now }
                    then()
                }
            } else { then() }
        }
    }

    /// A tree's version as GitHub has it now (a few bytes, never from a cache); nil offline or empty.
    private static func publishedVersion(_ url: URL) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let data = try? await URLSession.shared.data(for: request).0 else { return nil }
        let version = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }

    private func isFailed(_ state: State) -> Bool { if case .failed = state { true } else { false } }

    /// Both trees against GitHub's current versions when `TreeSchedule` says (daily until the month's tree has come) (launch, then every
    /// 6 hours it looks): a newer one is downloaded.
    func checkForUpdates() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in refreshIfNewer { done.resume() } }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in refreshMTreeIfNewer { done.resume() } }
    }

    func downloadMTree(then: (@MainActor () -> Void)? = nil) {
        guard mtreeState == .idle || isFailed(mtreeState) else { then?(); return }
        let sources = YFullData.mtreeSources
        Task {
            let work = FileManager.default.temporaryDirectory.appending(path: "genacgt-mtree-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: work) }
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                for (i, source) in sources.enumerated() {
                    mtreeState = .downloading(step: i + 1, of: sources.count, name: source.name)
                    let file = try await RetryingDownload.fetch(source.url, from: "GitHub", what: source.name)
                    defer { try? FileManager.default.removeItem(at: file) }
                    try FileManager.default.moveItem(at: file, to: work.appending(path: source.name))
                }
                mtreeState = .preparing
                let data = data
                _ = try await Task.detached { try data.prepareMTree(downloads: work) }.value
                mtreeState = .idle
                revision += 1
                then?()
            } catch {
                mtreeState = .failed(error.localizedDescription)
                then?()
            }
        }
    }

    /// `then` runs once the tree is ready (the session header finds the Y haplogroup again with it), and also when the
    /// download failed or another one was going: a Y search waiting for it starts either way, and so does the next
    /// round of the 6-hourly check (it waited forever on a failed download before 20 November 2026).
    ///
    /// Only YFull's tree and its version must come. YBrowse's list may fail: the new tree is then placed with the
    /// positions known before (`YFullData.prepare`), and YBrowse is asked again later (`positionsOnly`, the list alone).
    /// The chain is fetched once: hg38 to hg19 never changes.
    func download(positionsOnly: Bool = false, then: (@MainActor () -> Void)? = nil) {
        guard !isWorking else { then?(); return }
        let data = data
        let required = positionsOnly ? [] : YFullData.sources.filter { ["current_tree.json", "current_version.txt"].contains($0.name) }
        let optional = YFullData.sources.filter {
            $0.name == "snps_hg38.vcf.gz" || ($0.name == "hg38ToHg19.over.chain.gz" && !FileManager.default.fileExists(atPath: data.hg19ChainURL.path))
        }
        let sources = required + optional
        lastPositionsTry = .now
        Task {
            let work = FileManager.default.temporaryDirectory.appending(path: "genacgt-yfull-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: work) }
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                var ybrowseProblem: String?
                for (i, source) in sources.enumerated() {
                    state = .downloading(step: i + 1, of: sources.count, name: source.name)
                    do {
                        let file = try await RetryingDownload.fetch(source.url, from: source.url.host() ?? "The server", what: source.name)
                        defer { try? FileManager.default.removeItem(at: file) }
                        try FileManager.default.moveItem(at: file, to: work.appending(path: source.name))
                    } catch {
                        // YBrowse's list and the chain may fail; the tree and its version may not.
                        guard optional.contains(where: { $0.name == source.name }) else { throw error }
                        if source.name == "snps_hg38.vcf.gz" { ybrowseProblem = error.localizedDescription }
                    }
                }
                state = .preparing
                let prepared = try await Task.detached { try data.prepare(downloads: work) }.value
                positionsProblem = prepared.keptPositions
                    ? ybrowseProblem ?? "YBrowse’s list placed \((prepared.placedByYBrowse ?? 0).formatted()) of YFull’s SNPs, clearly fewer than before"
                    : nil
                state = .idle
                // Something new to read with: a new tree, or YBrowse's list in place of the kept positions.
                if !(positionsOnly && prepared.keptPositions) { revision += 1 }
                if !positionsOnly { downloadMTree() }
                then?()
            } catch {
                state = .failed(error.localizedDescription)
                then?()
            }
        }
    }
}

/// Settings > References: the YFull tree.
struct YFullSettings: View {
    @Environment(AppModel.self) private var model
    /// Update and Download one width, so the two trees' buttons stand under each other.
    private static let buttonWidth: CGFloat = 88

    var body: some View {
        let downloader = model.yfull
        let data = downloader.data
        let _ = downloader.revision
        Section {
            LabeledContent("YFull YTree") {
                switch downloader.state {
                case .downloading(let step, let of, let name):
                    HStack(spacing: Space.sm) {
                        ProgressView().controlSize(.small)
                        Text("\(step) of \(of): \(said(name))").foregroundStyle(.secondary)
                    }
                case .preparing:
                    HStack(spacing: Space.sm) {
                        ProgressView().controlSize(.small)
                        Text("Placing YFull’s SNPs…").foregroundStyle(.secondary)
                    }
                default:
                    HStack(spacing: Space.sm) {
                        Label(data.treeVersion.map { "YTree v\($0)" } ?? "Not downloaded", systemImage: "tree")
                            .foregroundStyle(.secondary).lineLimit(1)
                        Button(data.isReady ? "Update" : "Download") { downloader.download() }
                            .frame(minWidth: Self.buttonWidth)
                            .help("YFull’s tree (GitHub) and YBrowse’s Y-SNP positions, about 55 MB")
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            if case .failed(let message) = downloader.state {
                Label(message, systemImage: "exclamationmark.triangle").warning(.body)
            }
            if data.positionsAreKept {
                Label(keptText(data, problem: downloader.positionsProblem), systemImage: "exclamationmark.triangle").warning(.body)
            }
            LabeledContent("YFull MTree") {
                switch downloader.mtreeState {
                case .downloading, .preparing:
                    HStack(spacing: Space.sm) {
                        ProgressView().controlSize(.small)
                        Text("Downloading…").foregroundStyle(.secondary)
                    }
                default:
                    HStack(spacing: Space.sm) {
                        // Its version as the bottom bar gives it (1.02.24043), the whole of it in the help.
                        Label(data.mtreeVersion.map { "MTree v\($0.split(separator: "_").first.map(String.init) ?? $0)" }
                              ?? (downloader.mtreeVersion == nil ? "Not downloaded" : "Built in"), systemImage: "tree")
                            .foregroundStyle(.secondary).lineLimit(1)
                            .help(data.mtreeVersion.map { "MTree v\($0)" } ?? "")
                        Button(data.hasMTree ? "Update" : "Download") { downloader.downloadMTree() }
                            .frame(minWidth: Self.buttonWidth)
                            .help("YFull’s mtDNA tree (GitHub), about 5 MB: mtDNA haplogroups by YFull’s names, below PhyloTree’s")
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            if case .failed(let message) = downloader.mtreeState {
                Label(message, systemImage: "exclamationmark.triangle").warning(.body)
            }
        } header: {
            Heading("Y and mtDNA Haplogroups")
        } note: {
            MoreText("Haplogroups read like YFull’s. Trees: YFull (yfull.com); positions: YBrowse (ybrowse.org); both CC BY 4.0.",
                     more: "Places the Y chromosome and the mitochondrion on YFull’s trees, so haplogroups read like YFull’s (E-Y…, D4e4-a1a). Trees: YFull’s YTree and MTree (yfull.com), CC BY 4.0. Positions: YBrowse (ybrowse.org) by Thomas Krahn, YSEQ, CC BY 4.0. Nothing about your files leaves this Mac.")
        }
    }

    /// The tree placed with the positions known before: since when, why, and what follows.
    private func keptText(_ data: YFullData, problem: String?) -> String {
        let since = data.keptSince.map { "Since \($0.formatted(date: .abbreviated, time: .omitted)) the" } ?? "The"
        let why = problem.map { " (\($0))" } ?? ""
        return "\(since) SNP positions are the ones known before: YBrowse could not be used\(why). Branches new in this tree are placed once YBrowse answers; GenACGT asks it again once a day, and checks the kits read meanwhile again then."
    }
}
