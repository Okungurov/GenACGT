import Testing
import Foundation
@testable import GenACGTKit

/// An ancient-DNA lab's text report (ДНК-Наследие, 21 November 2026), cut to what GenACGT reads.
private let report = """
Тотальная геномная библиотека синтезировалась с использованием KAPA HyperPrep Kit (Roche).
Затем проводился также захват и обогащение библиотеки ДНК с помощью набора «MyBaits Expert Human Affinities Kit».
Набор включает Prime 1240K, Ancestral 850K, Y-хромосома 46K и MitoTrio.

Секвенирование выполнено на MGI DNBSEQ-T7/DNBSEQ-T7 с применением картриджа реагентов для секвенирования MGI PE150.
Количество ридов до и после тримминга
Measure\t\tBefore_trimming, fastq1\tBefore_trimming, fastq2\tAfter_trimming, fastq1\tAfter_trimming, fastq2
Total Sequences\t26520078\t\t\t26520078\t\t\t25708501\t\t\t25708501
Sequence length\t150\t\t\t150\t\t\t25-150\t\t\t25-150

Дезаминирование - признак древности ДНК
nDNA_rescaled_q30/5pCtoT\t0.0268
mtDNA_rescaled_q30/5pCtoT\t0.0206
ISOGG\tR1a1a1b1a2b3a3a2~ (R1a1a1b1a2b3a3a2b~ - определена с меньшей надёжностью), см. файл x.xlsx
yfull\tR-2902 -> R-286226, см. файл x.xlsx
MT-гаплогруппа\tКачество\tFound_Polys
H1j+152!\t\t0.9416\t73A 146T 152T!
"""

@Test func aLabsAncientDNAReportIsReadForItsCaptureReadsAndHaplogroups() throws {
    let r = try #require(LabReport.parse(report, file: "brg3.txt"))
    #expect(r.isCapture && r.panel == "1240K" && r.isAncient && r.testType == "Capture · 1240K")
    #expect(r.sequencer == "MGI DNBSEQ-T7" && r.pairsBeforeTrimming == 26_520_078 && r.pairsAfterTrimming == 25_708_501 && r.readLength == 150)
    #expect(r.damage5CtoT == 0.0268)
    #expect(r.yYFull == "R-286226" && r.yISOGG == "R1a1a1b1a2b3a3a2~" && r.mtHaplogroup == "H1j+152!" && r.mtQuality == 0.9416)
    #expect(r.summary.contains("R-286226") && r.summary.contains("H1j+152!") && r.summary.contains("2.7%"))
    // The lab's words go into the card as the Test (a capture is never low pass), the exact pairs, and the report's line.
    var card = KitCard()
    card.add(.testType, "Whole genome", source: "typed")
    card.take(report: r)
    #expect(card[.testType] == "Whole genome")
    var found = KitCard()
    found.take(report: r)
    #expect(found[.testType] == "Capture · 1240K" && found.isCapture && found[.readPairs] == r.pairsBeforeTrimming?.formatted())
    #expect(found[.labReport]?.hasPrefix("The lab’s report (brg3.txt)") == true)
}

@Test func aTextThatIsNoLabReportIsLeftAlone() {
    #expect(LabReport.parse("Hello\nThis is a note about the kit.\n", file: "notes.txt") == nil)
    // One sign alone is not enough: a line that happens to say capture.
    #expect(LabReport.parse("Screen capture of the app.\n", file: "x.txt") == nil)
    // A report of a plain genome (no capture) still reads, with no capture Test.
    let plain = LabReport.parse("Дезаминирование - признак древности\nTotal Sequences\t10\t10\t9\t9\n", file: "a.txt")
    #expect(plain?.testType == nil && plain?.pairsBeforeTrimming == 10)
}

@Test func aReportIsFoundByTheKitsSampleNameAndNotLentToANeighbour() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "genacgt-labreport-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    let kit = root.appending(path: "@X000001/drive-download-1", directoryHint: .isDirectory)
    let other = root.appending(path: "@Y999999/download", directoryHint: .isDirectory)
    try fm.createDirectory(at: kit, withIntermediateDirectories: true)
    try fm.createDirectory(at: other, withIntermediateDirectories: true)
    try Data(report.utf8).write(to: kit.appending(path: "brg3.txt"))
    try Data(report.utf8).write(to: other.appending(path: "brg7.txt"))
    #expect(LabReport.find(sampleNames: ["brg3"], in: [root])?.file == "brg3.txt")
    #expect(LabReport.find(sampleNames: ["brg3"], in: [other]) == nil)
    #expect(LabReport.find(sampleNames: ["brg9"], in: [root]) == nil)
    #expect(LabReport.find(sampleNames: [], in: [root]) == nil)
}

@Test func aLabReportSaysHowTheKitWasMade() throws {
    let text = """
    ДНК экстрагировали из костного порошка массой 0,2 г в соответствии с протоколом (Dabney et al. 2019) при отрицательном контрольном образце
    Тотальная геномная библиотека синтезировалась с использованием KAPA HyperPrep Kit (Roche).
    Затем проводился также захват и обогащение библиотеки ДНК с помощью набора «MyBaits Expert Human Affinities Kit» версии 1 (Arbor Biosences). Набор включает четыре отдельных модуля: Prime 1240K,
    Ancestral 850K, Y 46K, MitoTrio.
    Дезаминирование - признак древности ДНК
    Total Sequences\t26520078\t\t26520078\t\t25708501\t\t25708501
    """
    let report = try #require(LabReport.parse(text, file: "brg3.txt"))
    #expect(report.material == "Bone powder, 0.2 g")
    #expect(report.extraction == "Dabney et al. 2019")
    #expect(report.libraryKit == "KAPA HyperPrep Kit (Roche)")
    #expect(report.captureKit == "MyBaits Expert Human Affinities Kit v1 (Arbor Biosciences): Prime 1240K, Ancestral 850K, Y 46K, MitoTrio")
    var card = KitCard()
    card.take(report: report)
    #expect(card[.libraryKit] == "KAPA HyperPrep Kit (Roche)" && card[.captureKit]?.hasPrefix("MyBaits") == true)
}

@Test func theLabCatalogKnowsTheLabsByTheirKitIDs() throws {
    let catalog = LabCatalog.shared
    #expect(catalog.version == 1 && !catalog.panels.isEmpty)
    for (kit, lab) in [("NG00000002", "Nebula"), ("DN000002", "Dante"), ("GFX0000003", "Dante"), ("TSBC0001", "Dante"), ("WGS00001", "YSEQ"),
                       ("ULMEDCB00001", "tellmeGen"), ("SQWN0001", "Sequencing"), ("GRC000000002", "MyHeritage"), ("X000001", "DNK-Nasledie"),
                       ("X000001-2", "DNK-Nasledie"), ("000006543210", "Biocampus")] {
        #expect(KitCard.lab(forKitID: kit) == lab, "\(kit)")
    }
    #expect(KitCard.lab(forKitID: "SQABCDEF") == nil)      // Sequencing's kit has a digit
    #expect(KitCard.lab(forKitID: "brg3") == nil)
    #expect(KitCard.knownLabs.contains("Genotek") && KitCard.knownLabs.contains("DNK-Nasledie"))
    #expect(catalog.panels(in: "Prime 1240K, MitoTrio").map(\.name) == ["1240K", "MitoTrio"])
}
