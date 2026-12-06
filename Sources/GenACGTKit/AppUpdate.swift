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

    enum CodingKeys: String, CodingKey {
        case tag = "tag_name", name, page = "html_url", notes = "body", published = "published_at", draft, prerelease
    }

    public init(tag: String, name: String? = nil, page: URL, notes: String? = nil, published: Date? = nil, draft: Bool = false, prerelease: Bool = false) {
        self.tag = tag; self.name = name; self.page = page; self.notes = notes; self.published = published
        self.draft = draft; self.prerelease = prerelease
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

/// Whether a newer GenACGT is out, and how this copy is updated. GenACGT never downloads or installs itself: it asks
/// GitHub for the newest release (one request: nothing about the Mac or the kits goes with it) and says how to update,
/// with Homebrew when it was installed so (`brew upgrade genacgt`, or `--cask` for the cask), else from the release's page.
public enum AppUpdate {
    /// The formula's and the cask's name in GenACGT's tap. The formula is the way in (3 December 2026): what a formula
    /// installs carries no quarantine mark, so an app signed ad hoc opens at once; the cask's needs Open Anyway.
    public static let brewName = "genacgt"
    /// The formula's command, the one the README gives.
    public static let formulaCommand = "brew upgrade \(brewName)"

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
        if caskrooms.contains(where: { fileManager.fileExists(atPath: $0.appending(path: brewName).path) }) { return "brew upgrade --cask \(brewName)" }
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
