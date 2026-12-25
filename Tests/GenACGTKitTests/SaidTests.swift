import Foundation
import Testing
@testable import GenACGTKit

/// A text GenACGT shows, found in a language's table: whole, by its pattern, in pieces, and bent to its number.
@Suite struct SaidTests {
    private func table() throws -> SaidTable {
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-\(UUID().uuidString)/ru.lproj")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        "Coverage" = "Покрытие";
        "Good" = "Хорошо";
        "and" = "и";
        "Male" = "Мужской";
        "The disk is full." = "Диск полон.";
        "Index %@" = "Индекс %@";
        "Index %@ of %@" = "%2$@: индекс %1$@";
        "%@ of %@" = "%1$@ из %2$@";
        "%@ files" = "Файлов: %@";
        "%@%% written" = "Записано %@%%";
        "about %@x" = "около %@x";
        "Broken %@" = "Сломано %3$@";
        """.write(to: folder.appending(path: "Localizable.strings"), atomically: true, encoding: .utf8)
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>%@ files</key><dict><key>NSStringLocalizedFormatKey</key><string>%1$#@n1@</string>
        <key>n1</key><dict><key>NSStringFormatSpecTypeKey</key><string>NSStringPluralRuleType</string><key>NSStringFormatValueTypeKey</key><string>lld</string>
        <key>one</key><string>%lld файл</string><key>few</key><string>%lld файла</string><key>many</key><string>%lld файлов</string><key>other</key><string>%lld файла</string>
        </dict></dict></dict></plist>
        """.write(to: folder.appending(path: "Said.stringsdict"), atomically: true, encoding: .utf8)
        return try #require(SaidTable(folder: folder, language: "ru"))
    }

    @Test(arguments: [
        ("Coverage", "Покрытие"), ("coverage", "coverage"), (" Coverage ", " Покрытие "),
        ("Index kit.bam", "Индекс kit.bam"), ("Index GRCh38 of kit.bam", "kit.bam: индекс GRCh38"),
        ("3 of 12 GB", "3 из 12 GB"), ("a list of names", "a list of names"),
        ("1 files", "1 файл"), ("3 files", "3 файла"), ("11 files", "11 файлов"), ("some files", "Файлов: some"),
        ("40% written", "Записано 40%"), ("about 30.1x", "около 30.1x"),
        ("Good · about 30.1x", "Хорошо · около 30.1x"), ("Coverage: Good", "Покрытие: Хорошо"), ("Coverage: x1", "Покрытие: x1"),
        ("The disk is full. Index kit.bam", "Диск полон. Индекс kit.bam"), ("Good and Male", "Хорошо и Мужской"), ("Good, 12", "Хорошо, 12"),
        ("Good, kit 7", "Good, kit 7"), ("Coverage\nkit", "Покрытие\nkit"), ("Broken arm", "Broken arm"), ("", ""), ("12.5", "12.5"),
    ]) func aTextIsFound(_ english: String, _ russian: String) throws {
        #expect(try table().said(english) == russian)
        #expect(try table().said(russian) == russian) // said twice, it stays
    }

    @Test func numbersAreReadAsTheyAreWritten() {
        #expect(SaidTable.number("1,234") == 1234 && SaidTable.number("1 234") == 1234 && SaidTable.number("12") == 12)
        #expect(SaidTable.number("1.5") == nil && SaidTable.number("chr1") == nil && SaidTable.number("") == nil && SaidTable.number("12345,678") == nil)
        #expect(SaidTable.places("%2$@: %1$@, 5%%") == [1, 0] && SaidTable.places("%@ %@") == [0, 1])
    }

    @Test func withoutATableATextStaysAsItIs() { #expect(said("Coverage") == "Coverage") }
}
