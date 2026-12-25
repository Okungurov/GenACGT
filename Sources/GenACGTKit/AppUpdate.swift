import Foundation

/// A version of GenACGT as its releases are tagged: 27, 27.1, 27.2 (Apple's style), a leading v allowed. Compared part by
/// part, a missing part read as 0, so 27 and 27.0 are the same.
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]

    public init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("v") { text.removeFirst() }
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard !pieces.isEmpty else { return nil }
        var parts: [Int] = []
        for piece in pieces {
            guard let number = Int(piece), number >= 0 else { return nil }
            parts.append(number)
        }
        self.parts = parts
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    private func part(_ index: Int) -> Int { index < parts.count ? parts[index] : 0 }

    public static func == (a: AppVersion, b: AppVersion) -> Bool {
        (0..<max(a.parts.count, b.parts.count)).allSatisfy { a.part($0) == b.part($0) }
    }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for index in 0..<max(a.parts.count, b.parts.count) where a.part(index) != b.part(index) {
            return a.part(index) < b.part(index)
        }
        return false
    }
}

/// A release on GitHub, as its API's releases/latest answers (only the fields GenACGT reads).
public struct AppRelease: Decodable, Equatable, Sendable {
    public let tag: String
    public let name: String?
    public let page: URL
    public let notes: String?
    public let published: Date?
    public let draft: Bool
    public let prerelease: Bool
    /// The release's files, each with the SHA-256 GitHub works out for it.
    public let assets: [Asset]

    /// One file of a release.
    public struct Asset: Decodable, Equatable, Sendable {
        public let name: String
        public let url: URL
        public let size: Int64?
        /// GitHub's "sha256:<hex>", as hex; nil when GitHub gives none.
        public let sha256: String?

        enum CodingKeys: String, CodingKey { case name, url = "browser_download_url", size, digest }

        public init(name: String, url: URL, size: Int64? = nil, sha256: String? = nil) {
            self.name = name; self.url = url; self.size = size; self.sha256 = sha256
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            url = try c.decode(URL.self, forKey: .url)
            size = try c.decodeIfPresent(Int64.self, forKey: .size)
            let digest = try c.decodeIfPresent(String.self, forKey: .digest)
            sha256 = digest.flatMap { text -> String? in
                guard text.lowercased().hasPrefix("sha256:") else { return nil }
                let hex = text.dropFirst("sha256:".count).lowercased()
                return hex.count == 64 && hex.allSatisfy(\.isHexDigit) ? String(hex) : nil
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case tag = "tag_name", name, page = "html_url", notes = "body", published = "published_at", draft, prerelease, assets
    }

    public init(tag: String, name: String? = nil, page: URL, notes: String? = nil, published: Date? = nil, draft: Bool = false,
                prerelease: Bool = false, assets: [Asset] = []) {
        self.tag = tag; self.name = name; self.page = page; self.notes = notes; self.published = published
        self.draft = draft; self.prerelease = prerelease; self.assets = assets
    }

    /// The app's zip, GenACGT-<tag>.zip, when GitHub gives its SHA-256: what a copy not installed by Homebrew updates from.
    public var appZip: Asset? {
        assets.first { $0.name == "GenACGT-\(tag).zip" && $0.sha256 != nil }
    }

    /// The zip's signature by GenACGT's own key (`UpdateSignature`), a small file beside it; nil when the release has none.
    public var appZipSignature: Asset? {
        guard let appZip else { return nil }
        return assets.first { $0.name == UpdateSignature.fileName(forZip: appZip.name) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tag = try c.decode(String.self, forKey: .tag)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        page = try c.decode(URL.self, forKey: .page)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        published = (try? c.decodeIfPresent(String.self, forKey: .published)).flatMap { $0.flatMap { ISO8601DateFormatter().date(from: $0) } }
        draft = try c.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        prerelease = try c.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        assets = (try? c.decodeIfPresent([Asset].self, forKey: .assets)) ?? []
    }

    public var version: AppVersion? { AppVersion(tag) }

    /// The release notes cut to their first lines, for an alert.
    public func notesExcerpt(lines: Int = 8) -> String? {
        guard let notes else { return nil }
        let kept = notes.replacingOccurrences(of: "\r", with: "").split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let text = kept.prefix(lines).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return kept.count > lines ? text + "\n…" : text
    }
}

/// Whether a newer GenACGT is out, and how this copy is updated. It asks GitHub for the newest release (one request:
/// nothing about the Mac or the kits goes with it); a copy Homebrew installed is updated through Homebrew
/// (`HomebrewInstall`: `brew upgrade --formula okungurov/genacgt/genacgt`, or `--cask`), else the release's page has it.
public enum AppUpdate {
    /// The formula's and the cask's name in GenACGT's tap. The cask is the way in (9 December 2026): one command puts
    /// GenACGT in Applications, and its postflight takes off the quarantine mark so an app signed ad hoc opens at once;
    /// the formula (3 December 2026) stays for those who installed it.
    public static let brewName = "genacgt"
    /// The tap's formula or cask by its whole name. Homebrew 7.0.20 and later load a tap's formula or cask only when it is
    /// trusted (16 December 2026, the M1: `brew upgrade genacgt` looked at the tap's cask of the same name too and stopped
    /// at "Refusing to load cask okungurov/genacgt/genacgt from untrusted tap"). The kind named and the whole name make
    /// brew upgrade trust that one and load nothing else; an older Homebrew takes the same command.
    public static let fullName = "okungurov/genacgt/\(brewName)"
    /// The formula's command.
    public static let formulaCommand = "brew upgrade --formula \(fullName)"
    /// The cask's command.
    public static let caskCommand = "brew upgrade --cask \(fullName)"

    public enum Status: Equatable, Sendable {
        case upToDate(AppVersion)
        case available(AppRelease)
        /// A tag that is no version (a test release), or a draft or pre-release: no offer.
        case unknown
    }

    public static func status(current: AppVersion, latest: AppRelease) -> Status {
        guard !latest.draft, !latest.prerelease, let version = latest.version else { return .unknown }
        return version > current ? .available(latest) : .upToDate(current)
    }

    /// "owner/repo", as Info.plist's GenACGTRepository holds it; nil when this build names none.
    public static func repository(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let parts = text.split(separator: "/")
        guard parts.count == 2, parts.allSatisfy({ $0.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) } }) else { return nil }
        return text
    }

    public static func latestReleaseURL(repository: String) -> URL? {
        URL(string: "https://api.github.com/repos/\(repository)/releases/latest")
    }

    /// A test of the whole update path with nothing published (defaults updates.url): the answer GitHub would give,
    /// served on this Mac. Only an address on this Mac is taken, so the setting can never send the check elsewhere.
    public static func localTestURL(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              ["127.0.0.1", "localhost", "::1"].contains(url.host()?.lowercased() ?? "") else { return nil }
        return url
    }

    /// How Homebrew updates this copy, nil when Homebrew did not install it: the formula's app lies in its Cellar (opened
    /// there or through a link in Applications), the cask's is recorded in its Caskroom.
    public static func brewCommand(bundle: URL = Bundle.main.bundleURL,
                                   caskrooms: [URL] = [URL(fileURLWithPath: "/opt/homebrew/Caskroom"), URL(fileURLWithPath: "/usr/local/Caskroom")],
                                   fileManager: FileManager = .default) -> String? {
        if bundle.resolvingSymlinksInPath().path.contains("/Cellar/\(brewName)/") { return formulaCommand }
        if caskrooms.contains(where: { fileManager.fileExists(atPath: $0.appending(path: brewName).path) }) { return caskCommand }
        return nil
    }

    /// A week between checks once released: releases come every few months, a fix sooner, and a week late is no loss.
    public static let interval: TimeInterval = 7 * 24 * 3600
    /// A day while the build is a beta (Info.plist's GenACGTStage): fixes come often then, and should reach people the
    /// day they are released (6 December 2026, the person's wish).
    public static let betaInterval: TimeInterval = 24 * 3600

    public static func isDue(lastCheck: Date?, now: Date = Date(), beta: Bool = false) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= (beta ? betaInterval : interval) || lastCheck > now
    }
}

/// A copy Homebrew installed, and how GenACGT updates it itself (9 December 2026, the person's wish: an update with no
/// Terminal, and the app in Applications with no second command). The formula's app lies in Homebrew's Cellar, where
/// Launchpad and Spotlight don't look: GenACGT links itself into /Applications through Homebrew's opt link, which
/// follows every upgrade. An update is `brew upgrade` run by GenACGT, so Homebrew always knows the version it has.
public struct HomebrewInstall: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case formula, cask }
    public let kind: Kind
    /// Homebrew's prefix: /opt/homebrew on Apple silicon.
    public let prefix: URL

    public var brew: URL { prefix.appending(path: "bin/brew") }
    /// The formula's app through opt/genacgt, the link Homebrew moves to each new version; the cask's stays where it is.
    public var optApp: URL? { kind == .formula ? prefix.appending(path: "opt/\(AppUpdate.brewName)/GenACGT.app") : nil }
    public var upgradeArguments: [String] {
        kind == .formula ? ["upgrade", "--formula", AppUpdate.fullName] : ["upgrade", "--cask", AppUpdate.fullName]
    }
    /// brew's own cleanup would delete the version still running (its Cellar folder) the moment the new one is in:
    /// it goes at Homebrew's next cleanup instead, after GenACGT has restarted.
    public static let environment = ["HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_ENV_HINTS": "1", "HOMEBREW_NO_COLOR": "1"]

    public init(kind: Kind, prefix: URL) { self.kind = kind; self.prefix = prefix }

    /// nil when Homebrew did not install this copy, or its brew is not there to run.
    public static func detect(bundle: URL = Bundle.main.bundleURL,
                              prefixes: [URL] = [URL(fileURLWithPath: "/opt/homebrew"), URL(fileURLWithPath: "/usr/local")],
                              fileManager: FileManager = .default) -> HomebrewInstall? {
        let path = bundle.resolvingSymlinksInPath().path
        if let range = path.range(of: "/Cellar/\(AppUpdate.brewName)/") {
            let install = HomebrewInstall(kind: .formula, prefix: URL(fileURLWithPath: String(path[..<range.lowerBound])))
            return fileManager.isExecutableFile(atPath: install.brew.path) ? install : nil
        }
        for prefix in prefixes where fileManager.fileExists(atPath: prefix.appending(path: "Caskroom/\(AppUpdate.brewName)").path) {
            let install = HomebrewInstall(kind: .cask, prefix: prefix)
            if fileManager.isExecutableFile(atPath: install.brew.path) { return install }
        }
        return nil
    }

    public enum LinkStep: Equatable, Sendable { case none, create, replace }

    /// What to do at `link` (/Applications/GenACGT.app) so it opens `target`: make it when nothing is there, put it
    /// right when it is a link to nothing or to another Homebrew copy; never touch an app or a link of the person's own.
    public static func linkStep(at link: URL, target: URL, fileManager: FileManager = .default) -> LinkStep {
        guard let destination = try? fileManager.destinationOfSymbolicLink(atPath: link.path) else {
            return (try? fileManager.attributesOfItem(atPath: link.path)) == nil ? .create : .none
        }
        if destination == target.path { return .none }
        let dangling = !fileManager.fileExists(atPath: link.path)
        let homebrews = destination.contains("/Cellar/\(AppUpdate.brewName)/") || destination.contains("/opt/\(AppUpdate.brewName)/")
        return dangling || homebrews ? .replace : .none
    }
}
