import Foundation
import Testing
@testable import GenACGTKit

/// People made of dice, so the thresholds are tried on the same person, close relatives and strangers, by every kind of test.
struct PersonGroupsTests {
    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func chance(_ p: Double) -> Bool { Double.random(in: 0..<1, using: &self) < p }
    }

    /// Two copies of every site, true for the second base.
    typealias Genome = [(Bool, Bool)]
    static let count = 2_379

    static func stranger(_ shares: [Double], _ dice: inout Dice) -> Genome { shares.map { (dice.chance($0), dice.chance($0)) } }
    /// Unlinked sites: harder than life, where a child gets long stretches.
    static func child(_ a: Genome, _ b: Genome, _ dice: inout Dice) -> Genome {
        zip(a, b).map { (dice.chance(0.5) ? $0.0 : $0.1, dice.chance(0.5) ? $1.0 : $1.1) }
    }

    /// The genome read at a mean depth, 0.5% of the bases wrong.
    static func read(_ genome: Genome, depth: Double, _ dice: inout Dice) -> KitDNA {
        KitDNA(calls: String(genome.map { site in
            var n = 0, left = exp(-depth), p = left
            let u = Double.random(in: 0..<1, using: &dice)
            while u > p, n < 200 { n += 1; left *= depth / Double(n); p += left }
            var second = 0
            for _ in 0..<n where (dice.chance(0.5) ? site.0 : site.1) != dice.chance(0.005) { second += 1 }
            return KitDNA.call(first: n - second, second: second)
        }))
    }

    /// A chip that reads 60% of the sites, 0.2% wrong.
    static func chip(_ genome: Genome, _ dice: inout Dice) -> KitDNA {
        KitDNA(calls: String(genome.map { site -> Character in
            guard dice.chance(0.6) else { return "." }
            if dice.chance(0.002) { return "1" }
            return ["0", "1", "2"][(site.0 ? 1 : 0) + (site.1 ? 1 : 0)]
        }))
    }

    @Test(arguments: [1, 2, 3, 4, 5, 6] as [UInt64]) func onePersonsTestsMatchAndARelativesDoNot(seed: UInt64) {
        var dice = Dice(state: seed)
        let shares = (0..<Self.count).map { _ in Double.random(in: 0.15...0.85, using: &dice) }
        let mother = Self.stranger(shares, &dice), father = Self.stranger(shares, &dice)
        let me = Self.child(mother, father, &dice), sister = Self.child(mother, father, &dice), other = Self.stranger(shares, &dice)
        let mine = [Self.read(me, depth: 31, &dice), Self.chip(me, &dice), Self.read(me, depth: 1.1, &dice), Self.read(me, depth: 0.7, &dice),
                    Self.read(me, depth: 15, &dice), Self.read(me, depth: 4, &dice)]
        for i in mine.indices {
            for j in mine.indices where j > i {
                let match = KitDNA.compare(mine[i], mine[j])
                // Two thin low-pass tests may stay unsure; never different.
                let bothThin = [2, 3, 5].contains(i) && [2, 3, 5].contains(j)
                #expect(bothThin ? match.verdict != .different : match.verdict == .same, "tests \(i) and \(j): \(match)")
            }
        }
        for relative in [mother, father, sister, other] {
            let theirs = [Self.read(relative, depth: 31, &dice), Self.chip(relative, &dice), Self.read(relative, depth: 1.1, &dice)]
            for (i, a) in mine.enumerated() {
                for (j, b) in theirs.enumerated() {
                    let match = KitDNA.compare(a, b)
                    let bothThin = [2, 3, 5].contains(i) && j == 2
                    #expect(bothThin ? match.verdict != .same : match.verdict == .different, "tests \(i) and \(j): \(match)")
                }
            }
        }
    }

    @Test func aSiteIsReadFromReadsAndFromAChipOnEitherStrand() {
        #expect(KitDNA.call(first: 30, second: 0) == "0")
        #expect(KitDNA.call(first: 14, second: 16) == "1")
        #expect(KitDNA.call(first: 1, second: 29) == "2")
        #expect(KitDNA.call(first: 1, second: 0) == "a")
        #expect(KitDNA.call(first: 0, second: 3) == "b")
        #expect(KitDNA.call(first: 1, second: 1) == "h")
        #expect(KitDNA.call(first: 0, second: 0) == ".")
        // A third base in many reads: the site is not what the list says.
        #expect(KitDNA.call(first: 10, second: 10, other: 9) == ".")
        let site = KitDNA.Site(rsID: "rs1", chromosome: "1", grch37: 10, grch38: 20, t2t: 30, first: "G", second: "A")
        #expect(KitDNA.call(alleles: ["G", "A"], at: site) == "1")
        #expect(KitDNA.call(alleles: ["T", "T"], at: site) == "2")
        #expect(KitDNA.call(alleles: ["C", "C"], at: site) == "0")
        #expect(KitDNA.call(alleles: [], at: site) == ".")
        let line = "chr1\t20\t.\tG\tA,<*>\t0\t.\tDP=31\tPL:AD\t255,0,255,255,255,255:14,16,1"
        let read = KitDNA.depths(Substring(line))
        #expect(read?.place == "chr1\t20")
        #expect(read?.bases == ["G": 14, "A": 16])
        // No reference given: N stands for its base, the bases seen follow.
        #expect(KitDNA.depths("1\t20\t.\tN\tA,G,<*>\t0\t.\tDP=3\tPL:AD\t0:0,2,1,0")?.bases == ["N": 0, "A": 2, "G": 1])
    }

    @Test func aChipIsReadByItsRsIDs() {
        let sites = KitDNA.parse("# list\nrs1\t1\t10\t20\t30\tG\tA\nrs2\t2\t11\t21\t31\tC\tT\nrs3\t3\t12\t22\t32\tT\tC\n")
        #expect(sites.count == 3)
        #expect(sites[1].position(on: .t2t) == 31)
        #expect(KitDNA.read(chip: "# rsid\tchromosome\tposition\tgenotype\nrs1\t1\t10\tAG\nrs3\t3\t12\tCC\nrs9\t3\t99\tCC\n", isVCF: false, sites: sites).calls == "1.2")
        #expect(KitDNA.read(chip: "rsid,chromosome,position,result\n\"rs2\",\"2\",\"11\",\"CC\"\n", isVCF: false, sites: sites).calls == ".0.")
        #expect(KitDNA.read(chip: "rsid\tchromosome\tposition\tallele1\tallele2\nrs2\t2\t11\tC\tT\n", isVCF: false, sites: sites).calls == ".1.")
        #expect(KitDNA.read(chip: "##fileformat=VCFv4.2\nchr1\t10\trs1\tG\tA\t.\t.\t.\tGT\t1/1\n", isVCF: true, sites: sites).calls == "2..")
    }

    @Test func theBundledSitesAreTwoThousandOnEveryAutosome() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BundledResources/people/sites.tsv.gz")
        let sites = KitDNA.sites(file)
        #expect(sites.count == Self.count)
        #expect(Set(sites.map(\.chromosome)) == Set((1...22).map(String.init)))
        let doubtful = sites.filter { ["AT", "CG"].contains(String([$0.first, $0.second].sorted())) }
        #expect(doubtful.isEmpty)
    }

    // MARK: Groups

    @Test func aPersonsKitsStandUnderThemWhereTheFirstOneWas() {
        let kits = [("a", "Alex"), ("m", "Maria"), ("b", "alex "), ("s", nil), ("c", "Álex")] as [(String, String?)]
        func shown(_ elsewhere: [String?] = []) -> [String] {
            PersonGroups.rows(kits, elsewhere: elsewhere) { $0.1 }.map { row in
                switch row {
                case .kit(let kit): kit.0
                case .person(let name, let tests): "\(name): " + tests.map(\.0).joined()
                }
            }
        }
        #expect(shown() == ["Alex: abc", "m", "s"])
        // Maria's other test is the open kit: she has two tests, one of them in the list.
        #expect(shown(["Maria"]) == ["Alex: abc", "Maria: m", "s"])
    }

    private func test(_ label: String, _ facts: [KitCard.Key: String], y: [String] = [], mt: [String] = []) -> PersonBest.Test {
        var card = KitCard()
        for (key, value) in facts { card.add(key, value, source: "file") }
        return .init(id: UUID(), label: label, card: card, yPath: y, mtPath: mt)
    }

    @Test func theBestAnswerComesFromTheBestTest() {
        let trunk = ["R-M269", "R-L21", "R-FGC5494"]
        let wgs = test("WGS", [.testType: "Whole genome", .coverage: "31.2x", .yCoverage: "15.1x", .yHaplogroup: "R-FGC5494", .mtHaplogroup: "H1a1"], y: trunk, mt: ["H", "H1", "H1a1"])
        let bigY = test("Big Y-700", [.testType: "Big Y-700", .yCoverage: "62x", .yHaplogroup: "R-FGC5494"], y: trunk)
        let low = test("lpWGS", [.testType: KitCard.lowPassTest, .coverage: "1.1x", .yCoverage: "0.5x", .yHaplogroup: "R-L21", .mtHaplogroup: "H1a1"], y: Array(trunk.prefix(2)))
        let chip = test("Chip", [.testType: "Microarray · 640,000 SNPs", .yHaplogroup: "R-M269", .mtHaplogroup: "H1"], y: ["R-M269"], mt: ["H", "H1"])
        let best = PersonBest([low, chip, wgs, bigY]).answers
        #expect(best.map(\.question) == [.y, .mt, .health, .matches])
        #expect(best[0].test == bigY.id)
        #expect(best[0].note == "WGS gives the same branch; lpWGS stops at R-L21; Chip stops at R-M269")
        #expect(best[1].test == wgs.id)
        #expect(best[1].note == "lpWGS gives the same branch; Chip stops at H1")
        #expect(best[2].test == wgs.id && best[2].value == "Health Report")
        #expect(best[2].note == "Only this one is deep enough")
        #expect(best[3].test == wgs.id && best[3].value == "Microarray file")
        #expect(best.filter { $0.disagrees }.isEmpty)
        // A chip and a low-pass genome: no health, and the chip's own file for matches.
        let thin = PersonBest([low, chip]).answers
        #expect(thin[2].value == nil && thin[2].test == nil)
        #expect(thin[3].test == chip.id)
    }

    @Test func aBranchOfAnotherLineIsSaidFirst() {
        let a = test("WGS", [.testType: "Whole genome", .coverage: "30x", .yHaplogroup: "R-L21"], y: ["R", "R-L21"])
        let b = test("Big Y-700", [.testType: "Big Y-700", .yCoverage: "60x", .yHaplogroup: "I-M253"], y: ["I", "I-M253", "I-Z58"])
        let y = PersonBest([a, b]).answers[0]
        #expect(y.disagrees)
        #expect(y.note == "WGS reads R-L21, another line")
    }

    @Test func aWomansTestsHaveNoYRowAndAMixedSampleAnswersNothing() {
        let clean = test("WGS", [.testType: "Whole genome", .coverage: "28x", .sex: ChromosomalSex.female.title, .mtHaplogroup: "U5a1"])
        let mixed = test("WGS", [.testType: "Whole genome", .coverage: "40x", .sex: ChromosomalSex.female.title, .mtHaplogroup: "T2b", .health: "Unusable · mixed sample"])
        let best = PersonBest([mixed, clean]).answers
        #expect(best.map(\.question) == [.mt, .health, .matches])
        #expect(Set(best.map { $0.test }) == [clean.id])
    }

    // MARK: Whose test

    @Test func theDNAOffersAPersonAndWarnsOfAMixUp() {
        var dice = Dice(state: 9)
        let shares = [Double](repeating: 0.4, count: Self.count)
        let alex = Self.stranger(shares, &dice), maria = Self.stranger(shares, &dice)
        let known = SamePerson.Kit(id: UUID(), person: "Alex", dna: Self.read(alex, depth: 31, &dice), yBranch: "R-FGC5494", yPath: ["R-M269", "R-FGC5494"], yAge: 900)
        let hers = SamePerson.Kit(id: UUID(), person: "Maria", dna: Self.read(maria, depth: 31, &dice))
        let new = SamePerson.Kit(id: UUID(), person: nil, dna: Self.read(alex, depth: 1.1, &dice))
        #expect(SamePerson.finding(new, among: [hers, known]) == .same(known.id))
        // Already Alex's: nothing to say.
        #expect(SamePerson.finding(.init(id: UUID(), person: "alex", dna: new.dna), among: [hers, known]) == nil)
        // Named Alex, but Maria's DNA: the mix-up first.
        #expect(SamePerson.finding(.init(id: UUID(), person: "Alex", dna: hers.dna), among: [hers, known]) == .notSame(known.id))
        // A Big Y has no autosomes: its branch fits, and only a young one says so.
        let bigY = SamePerson.Kit(id: UUID(), person: nil, dna: nil, isYTest: true, yBranch: "R-FGC5494", yPath: ["R-M269", "R-FGC5494"], yAge: 900)
        #expect(SamePerson.finding(bigY, among: [hers, known]) == .yFits(known.id))
        var old = bigY
        old.yBranch = "R-M269"; old.yPath = ["R-M269"]; old.yAge = 6_400
        #expect(SamePerson.finding(old, among: [hers, known]) == nil)
        // Two kits without DNA read yet: nothing.
        #expect(SamePerson.finding(.init(id: UUID(), person: nil, dna: nil), among: [known]) == nil)
    }
}
