import Foundation

/// The tests of one person: kits with the same Person, drawn as one group in Previous Kits. Each kit stays its own
/// (its files, its runs, its window); the group only shows them together and answers from the best of them.
public enum PersonGroups {
    /// One row of the list: a kit, or a person with their kits under it.
    public enum Row<Item> {
        case kit(Item)
        case person(name: String, tests: [Item])
    }

    /// Names compared without case, accents, or doubled spaces: "alex  Smith" is Alex Smith.
    public static func key(_ name: String?) -> String? {
        let key = (name ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return key.isEmpty ? nil : key
    }

    /// The list's order is kept: a person stands where their first kit does. One test is an ordinary row, unless the
    /// person has another out of this list (`elsewhere`, the open kit).
    public static func rows<Item>(_ items: [Item], elsewhere: [String?] = [], person: (Item) -> String?) -> [Row<Item>] {
        let keys = items.map { key(person($0)) }
        let count = Dictionary((keys + elsewhere.map { key($0) }).compactMap { $0 }.map { ($0, 1) }, uniquingKeysWith: +)
        var drawn = Set<String>()
        return zip(items, keys).compactMap { item, key in
            guard let key, count[key, default: 0] > 1 else { return .kit(item) }
            guard drawn.insert(key).inserted else { return nil }
            return .person(name: person(item) ?? "", tests: zip(items, keys).filter { $0.1 == key }.map(\.0))
        }
    }
}

/// A person's best answers over all their tests: the Y and the mtDNA from the deepest branch, health and the file for
/// relative matching from the deepest genome, each with the test it comes from and what the others say.
public struct PersonBest: Sendable, Equatable {
    public struct Test: Sendable {
        public var id: UUID
        /// The test's sign in words: "WGS", "Big Y-700", "Chip".
        public var label: String
        public var card: KitCard
        /// The branches from the root to the kit's own, when a tree placed it.
        public var yPath: [String], mtPath: [String]
        public init(id: UUID, label: String, card: KitCard, yPath: [String] = [], mtPath: [String] = []) {
            self.id = id; self.label = label; self.card = card; self.yPath = yPath; self.mtPath = mtPath
        }
    }

    public enum Question: String, Sendable, CaseIterable {
        case y = "Y", mt = "mtDNA", health = "Health", matches = "Matches"
    }

    public struct Answer: Sendable, Equatable, Identifiable {
        public var id: String { question.rawValue }
        public var question: Question
        /// "R-FGC5494", "Health Report"; nil when no test of the person can answer.
        public var value: String?
        public var note: String
        /// The kit the answer comes from.
        public var test: UUID?
        /// Two tests put the person on branches that exclude each other.
        public var disagrees = false
    }

    public var answers: [Answer]

    public init(_ all: [Test]) {
        // A sample of more than one person answers nothing, unless there is nothing else.
        let clean = all.filter { $0.card[.health]?.hasPrefix("Unusable") != true }
        let tests = clean.isEmpty ? all : clean
        var answers: [Answer] = []
        if !tests.allSatisfy(\.card.isFemale) { answers.append(Self.branch(.y, tests)) }
        answers.append(Self.branch(.mt, tests))

        // A genome read deep enough for health findings, the deepest first.
        let genomes = tests.filter { Self.isGenome($0.card) }.sorted { ($0.card.coverage ?? 0) > ($1.card.coverage ?? 0) }
        if let best = genomes.first, (best.card.coverage ?? 0) >= HealthReportDocument.thinCoverage {
            let thin = tests.count > 1 && genomes.dropFirst().allSatisfy { ($0.card.coverage ?? 0) < HealthReportDocument.thinCoverage }
            answers.append(Answer(question: .health, value: "Health Report",
                                  note: thin ? "Only this one is deep enough" : genomes.count > 1 ? "The deepest genome" : "", test: best.id))
        } else {
            answers.append(Answer(question: .health, value: nil, note: "Needs a genome read at \(Int(HealthReportDocument.thinCoverage))x or deeper"))
        }
        let chip = tests.filter { Self.isChip($0.card) }
        if let best = genomes.first, (best.card.coverage ?? 0) >= KitCard.lowPassCoverage {
            answers.append(Answer(question: .matches, value: "Microarray file",
                                  note: chip.isEmpty ? "Made from the genome, for GEDmatch and others" : "Made from the genome: more SNPs than the chip read", test: best.id))
        } else if let chip = chip.first {
            answers.append(Answer(question: .matches, value: "The chip’s own file", note: "For GEDmatch and others", test: chip.id))
        } else {
            answers.append(Answer(question: .matches, value: nil, note: "Needs a genome or a chip test"))
        }
        self.answers = answers
    }

    static func isChip(_ card: KitCard) -> Bool { card[.testType]?.hasPrefix("Microarray") == true }
    static func isGenome(_ card: KitCard) -> Bool {
        !isChip(card) && !card.isYTest && !card.isCapture && card[.testType]?.hasPrefix("Y and MT") != true && card.coverage != nil
    }

    /// How far a test's word on a line is to be trusted before its depth counts: a chip, a low-pass genome, a real test of it.
    private static func rank(_ card: KitCard) -> Int {
        isChip(card) ? 0 : isGenome(card) && (card.coverage ?? 0) < KitCard.lowPassCoverage ? 1 : 2
    }

    private static func depth(_ test: Test, _ question: Question) -> Double {
        if question == .y, let y = test.card[.yCoverage].flatMap({ Double($0.filter { "0123456789.".contains($0) }) }) { return y }
        return test.card.coverage ?? 0
    }

    private static func branch(_ question: Question, _ tests: [Test]) -> Answer {
        let key: KitCard.Key = question == .y ? .yHaplogroup : .mtHaplogroup
        func path(_ test: Test) -> [String] { question == .y ? test.yPath : test.mtPath }
        let read = tests.filter { $0.card[key] != nil }.sorted { a, b in
            let ra = rank(a.card), rb = rank(b.card)
            if ra != rb { return ra > rb }
            if path(a).count != path(b).count { return path(a).count > path(b).count }
            return depth(a, question) > depth(b, question)
        }
        guard let best = read.first, let value = best.card[key] else {
            return Answer(question: question, value: nil, note: "Not read in any test")
        }
        var same: [String] = [], short: [String] = [], other: [String] = []
        for test in read.dropFirst() {
            guard let theirs = test.card[key] else { continue }
            if plain(theirs) == plain(value) { same.append(test.label) }
            else if path(best).contains(where: { plain($0) == plain(theirs) }) { short.append("\(test.label) stops at \(theirs)") }
            else if !path(best).isEmpty, !path(test).isEmpty { other.append("\(test.label) reads \(theirs), another line") }
            else { short.append("\(test.label) reads \(theirs)") }
        }
        let agree = same.isEmpty ? [] : ["\(list(same)) \(Set(same).count == 1 ? "gives" : "give") the same branch"]
        return Answer(question: question, value: value, note: (other + agree + short).joined(separator: "; "), test: best.id, disagrees: !other.isEmpty)
    }

    /// A branch without its marks of doubt: "H26a1?" and "R-M269*" are H26a1 and R-M269.
    static func plain(_ branch: String) -> String { branch.trimmingCharacters(in: CharacterSet(charactersIn: "?*")) }

    /// "WGS", "WGS and Chip", "WGS, lpWGS and Chip", each once.
    static func list(_ words: [String]) -> String {
        var seen = Set<String>()
        let once = words.filter { seen.insert($0).inserted }
        return once.count < 2 ? once.joined() : once.dropLast().joined(separator: ", ") + " and " + once[once.count - 1]
    }
}

/// What a kit's DNA says of whose test it is, against the other kits (`KitDNA`), for the question or the warning over Source.
public enum SamePerson {
    public struct Kit: Sendable {
        public var id: UUID
        public var person: String?
        public var dna: KitDNA?
        /// A test of the Y alone has no autosomes: its branch, the path to it, and how old the branch is (years).
        public var isYTest: Bool
        public var yBranch: String?, yPath: [String], yAge: Int?
        public init(id: UUID, person: String?, dna: KitDNA?, isYTest: Bool = false, yBranch: String? = nil, yPath: [String] = [], yAge: Int? = nil) {
            self.id = id; self.person = person; self.dna = dna; self.isYTest = isYTest
            self.yBranch = yBranch; self.yPath = yPath; self.yAge = yAge
        }
    }

    public enum Finding: Sendable, Equatable {
        /// The whole genome says the same person, under another name or none.
        case same(UUID)
        /// A Y test on the same recent branch: can be the person, a father, a brother or a cousin.
        case yFits(UUID)
        /// Under one name, but another person's DNA.
        case notSame(UUID)
    }

    /// A branch this old at most is a family's; an older one is shared by thousands of men and says nothing.
    static let recentBranch = 1_500

    /// The first thing worth saying of `kit`; nil when all is as it should be, or nothing can be said.
    public static func finding(_ kit: Kit, among others: [Kit]) -> Finding? {
        let mine = PersonGroups.key(kit.person)
        let named = others.filter { mine != nil && PersonGroups.key($0.person) == mine }
        let compared = others.compactMap { other -> (Kit, KitDNA.Verdict)? in
            guard let a = kit.dna, let b = other.dna else { return nil }
            return (other, KitDNA.compare(a, b).verdict)
        }
        // A mix-up first: it makes every joint answer wrong.
        if let wrong = compared.first(where: { pair in pair.1 == .different && named.contains { $0.id == pair.0.id } }) { return .notSame(wrong.0.id) }
        // One with a name first: that name is what the kit is offered.
        let same = compared.filter { $0.1 == .same && (mine == nil || PersonGroups.key($0.0.person) != mine) }.map(\.0)
        if let match = same.first(where: { $0.person != nil }) ?? same.first { return .same(match.id) }
        guard mine == nil, kit.isYTest || others.contains(where: \.isYTest) else { return nil }
        let fits = others.filter { other in
            guard kit.isYTest || other.isYTest, let a = kit.yBranch, let b = other.yBranch else { return false }
            let (upper, whole) = kit.yPath.count <= other.yPath.count ? (kit, other) : (other, kit)
            guard a == b || whole.yPath.contains(upper.yBranch ?? "") else { return false }
            return upper.yAge.map { $0 <= recentBranch } ?? false
        }
        return (fits.first { $0.person != nil } ?? fits.first).map { .yFits($0.id) }
    }
}
