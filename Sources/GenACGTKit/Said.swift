import Foundation
import os

/// A text of GenACGT in the person's language; the same text when GenACGT speaks English or the text has no translation yet.
///
/// Every text is English in the code, and stays English wherever it is kept, compared, logged, or tested: a run's title in the
/// database, a kit card's value, a check's verdict. Only what a window, a menu, or a document SHOWS goes through here. So the
/// language changes nothing GenACGT does, a database reads the same on every Mac, and an old line of a kit's history comes out in
/// the language of today.
public func said(_ english: String) -> String { SaidTable.current?.said(english) ?? english }

/// One language's texts, from the app's `<language>.lproj`: Apple's own `Localizable.strings` and `.stringsdict`, so SwiftUI finds
/// its literals in them by itself (tools/texts.py writes them from Localization/). This finds the texts the code puts together too: "Index kit.bam" by its pattern "Index %@".
public final class SaidTable: Sendable {
    /// The table of the language macOS chose for GenACGT (System Settings › General › Language & Region); none for English.
    public static let current: SaidTable? = {
        guard let language = Bundle.main.preferredLocalizations.first, !language.hasPrefix("en"),
              let folder = Bundle.main.url(forResource: language, withExtension: "lproj") else { return nil }
        return SaidTable(folder: folder, language: language)
    }()

    struct Pattern: Sendable {
        /// The key as the table has it, the table it bends in, and the translation with every value as a text.
        let key: String, table: String?, translation: String
        /// The text between the places: "Index %@ of %@" is ["Index ", " of ", ""].
        let parts: [String]
        /// Letters of its own: the pattern with more of them is the closer one.
        let letters: Int
        /// "%@ of %@" fits half the sentences there are: with only such words of its own, every value has to be a number or a known text.
        let isLoose: Bool
        /// The places that carry a number the translation bends to (1 file, 2 files), counted from 0.
        let plurals: [Int]
    }

    let language: String
    private let locale: Locale
    private let bundle: Bundle?
    private let exact: [String: String]
    /// Patterns by their first word; those that begin with a place or a part of a word stand under "".
    private let patterns: [Substring: [Pattern]]
    private let known = OSAllocatedUnfairLock(initialState: [String: String]())
    private let misses: OSAllocatedUnfairLock<FileHandle?>

    public init?(folder: URL, language: String) {
        guard let strings = NSDictionary(contentsOf: folder.appending(path: "Localizable.strings")) as? [String: String] else { return nil }
        func counted(_ table: String) -> [String: [String: Any]] {
            NSDictionary(contentsOf: folder.appending(path: table + ".stringsdict")) as? [String: [String: Any]] ?? [:]
        }
        // SwiftUI's own (a whole number written into its text) and GenACGT's (a number the code has made a text of).
        let bends = counted("Localizable").mapValues { ($0, String?.none) }.merging(counted("Said").mapValues { ($0, "Said") }) { $1 }
        self.language = language
        locale = Locale(identifier: Locale.current.region.map { "\(language)_\($0.identifier)" } ?? language)
        bundle = Bundle(url: folder)
        let isPattern = { (key: String) in key.contains("%@") || key.contains("%lld") }
        exact = strings.filter { !isPattern($0.key) }
        var all: [Substring: [Pattern]] = [:]
        for (key, text) in strings where isPattern(key) {
            let translation = text.replacingOccurrences(of: "$lld", with: "$@")
            let parts = key.replacingOccurrences(of: "%lld", with: "%@").components(separatedBy: "%@").map { $0.replacingOccurrences(of: "%%", with: "%") }
            guard Self.places(translation).allSatisfy({ $0 < parts.count - 1 }) else { continue }
            let plurals = (bends[key]?.0.keys.compactMap { $0.hasPrefix("n") ? Int($0.dropFirst()) : nil } ?? []).map { $0 - 1 }.sorted()
            let pattern = Pattern(key: key, table: bends[key]?.1, translation: translation, parts: parts,
                                  letters: parts.reduce(0) { $0 + $1.count(where: \.isLetter) },
                                  isLoose: parts.allSatisfy { $0.split { !$0.isLetter }.allSatisfy { Self.small.contains($0) || $0.count == 1 } }, plurals: plurals)
            all[parts[0].contains(" ") ? parts[0].prefix { $0 != " " } : "", default: []].append(pattern)
        }
        patterns = all.mapValues { $0.sorted { ($0.letters, $0.key) > ($1.letters, $1.key) } }
        // What was shown and not found: a run over every page writes the list of what is still English.
        let list = ProcessInfo.processInfo.environment["GENACGT_SAID_MISSES"].flatMap { path in
            FileManager.default.createFile(atPath: path, contents: nil) ? FileHandle(forWritingAtPath: path) : nil
        }
        misses = OSAllocatedUnfairLock(uncheckedState: list)
    }

    public func said(_ english: String) -> String {
        if let ready = known.withLock({ $0[english] }) { return ready }
        let found = find(english, depth: 0)
        if found == nil, english.contains(where: \.isLetter) {
            misses.withLock { try? $0?.write(contentsOf: Data((english.replacingOccurrences(of: "\n", with: "\\n") + "\n").utf8)) }
        }
        known.withLock {
            if $0.count > 20_000 { $0.removeAll(keepingCapacity: true) } // progress lines, one a second for hours
            $0[english] = found ?? english
        }
        return found ?? english
    }

    private static let small: Set<Substring> = ["of", "and", "or", "in", "on", "at", "to", "for", "from", "by", "with", "the", "an", "is", "as", "than"]

    // MARK: Finding

    private func find(_ text: String, depth: Int) -> String? {
        guard depth < 6, text.contains(where: \.isLetter) else { return nil }
        if let whole = exact[text] { return whole }
        if text.first?.isWhitespace == true || text.last?.isWhitespace == true {
            let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let said = find(core, depth: depth + 1), let place = text.range(of: core) else { return nil }
            return text[..<place.lowerBound] + said + text[place.upperBound...]
        }
        for pattern in (patterns[text.prefix { $0 != " " }] ?? []) + (patterns[""] ?? []) {
            guard let values = Self.match(text, pattern.parts) else { continue }
            let shown = values.map { find($0, depth: depth + 1) }
            if pattern.isLoose, !zip(values, shown).allSatisfy({ $1 != nil || Self.isAmount($0) }) { continue }
            return fill(pattern, values: values, shown: zip(values, shown).map { $1 ?? $0 })
        }
        return pieces(text, depth: depth)
    }

    /// The values standing at the places, or nil when the text is not of this pattern. Each place holds something.
    static func match(_ text: String, _ parts: [String]) -> [String]? {
        guard let first = parts.first, let last = parts.last, parts.count > 1, text.hasPrefix(first), text.hasSuffix(last),
              text.count > first.count + last.count else { return nil }
        var rest = text.dropFirst(first.count).dropLast(last.count), values: [String] = []
        for part in parts[1 ..< parts.count - 1] {
            guard !part.isEmpty, let place = rest.dropFirst().range(of: part) else { return nil }
            values.append(String(rest[..<place.lowerBound])); rest = rest[place.upperBound...]
        }
        guard !rest.isEmpty else { return nil }
        return values + [String(rest)]
    }

    private func fill(_ pattern: Pattern, values: [String], shown: [String]) -> String {
        var arguments: [any CVarArg] = shown
        if !pattern.plurals.isEmpty, let bundle {
            let numbers = pattern.plurals.map { $0 < values.count ? Self.number(values[$0]) : nil }
            if !numbers.contains(nil) {
                for (place, number) in zip(pattern.plurals, numbers) { arguments[place] = number ?? 0 }
                return String(format: bundle.localizedString(forKey: pattern.key, value: pattern.translation, table: pattern.table), locale: locale, arguments: arguments)
            }
        }
        return String(format: pattern.translation, locale: locale, arguments: arguments)
    }

    /// A text of several: lines, facts between dots, sentences, a title and what follows it, a list.
    private func pieces(_ text: String, depth: Int) -> String? {
        for glue in ["\n", " · "] where text.contains(glue) {
            let parts = text.components(separatedBy: glue), said = parts.map { find($0, depth: depth + 1) }
            return said.contains { $0 != nil } ? zip(parts, said).map { $1 ?? $0 }.joined(separator: glue) : nil
        }
        let sentences = Self.sentences(text)
        if sentences.count > 1 {
            let said = sentences.map { find($0, depth: depth + 1) }
            if said.contains(where: { $0 != nil }) { return zip(sentences, said).map { $1 ?? $0 }.joined(separator: " ") }
        }
        if let colon = text.range(of: ": "), let title = find(String(text[..<colon.lowerBound]), depth: depth + 1) {
            let rest = String(text[colon.upperBound...])
            return title + ": " + (find(rest, depth: depth + 1) ?? rest)
        }
        for glue in ["; ", ", ", " and "] where text.contains(glue) {
            let parts = text.components(separatedBy: glue), said = parts.map { find($0, depth: depth + 1) }
            guard said.contains(where: { $0 != nil }), zip(parts, said).allSatisfy({ $1 != nil || Self.isAmount($0) }) else { continue }
            let between = glue == " and " ? " " + (exact["and"] ?? "and") + " " : glue
            return zip(parts, said).map { $1 ?? $0 }.joined(separator: between)
        }
        return nil
    }

    static func sentences(_ text: String) -> [String] {
        var all: [String] = [], start = text.startIndex, i = text.startIndex
        while i < text.endIndex {
            let next = text.index(after: i)
            if ".!?…".contains(text[i]), next < text.endIndex, text[next] == " ", let after = text[next...].dropFirst().first,
               after.isUppercase || after.isNumber || "“\"(".contains(after) {
                all.append(String(text[start ..< next])); start = text.index(after: next)
            }
            i = next
        }
        return all + [String(text[start...])]
    }

    /// "12 GB", "≈3", "−4%": a value that stays as it is in every language.
    static func isAmount(_ text: String) -> Bool {
        guard let first = text.first(where: { !"≈~<>≤≥+−-(".contains($0) }) else { return true }
        return first.isNumber || !text.contains(where: \.isLetter)
    }

    /// "1,234", "1 234", "1.234" and "1234" are the whole number 1234; "1.5" is none.
    static func number(_ text: String) -> Int? {
        let groups = text.split(omittingEmptySubsequences: false) { !$0.isASCII || !$0.isNumber }
        guard let first = groups.first, !first.isEmpty, groups.count == 1 || first.count <= 3, groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
        return Int(groups.joined())
    }

    /// The places a translation names, counted from 0: "%2$@: %1$@" is [1, 0], "%@" is [0].
    static func places(_ translation: String) -> [Int] {
        var all: [Int] = [], next = 0
        for match in translation.matches(of: /%(?:(\d+)\$)?[@%]/) where match.0.last == "@" {
            if let number = match.1.flatMap({ Int($0) }) { all.append(number - 1) } else { all.append(next); next += 1 }
        }
        return all
    }
}
