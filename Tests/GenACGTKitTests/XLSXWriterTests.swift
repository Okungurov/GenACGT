import Foundation
import Testing
@testable import GenACGTKit

@Suite struct XLSXWriterTests {
    @Test func theColumnsAreLettersAndTheTextIsSafe() {
        #expect([0, 1, 25, 26, 27, 51, 52, 701, 702].map(XLSXWriter.column) == ["A", "B", "Z", "AA", "AB", "AZ", "BA", "ZZ", "AAA"])
        #expect(XLSXWriter.escape("a & b < c > \"d\" 'e'") == "a &amp; b &lt; c &gt; &quot;d&quot; &apos;e&apos;")
        #expect(XLSXWriter.escape("x\u{0}y\u{8}z\tw") == "xyz\tw")
        #expect(XLSXWriter.uniqueNames(["Kits", "kits", "A/B:C", String(repeating: "x", count: 40), ""]) == ["Kits", "kits 2", "A-B-C", String(repeating: "x", count: 31), "Sheet"])
        #expect(XLSXWriter.Cell.guess("93.2") == .number(93.2) && XLSXWriter.Cell.guess("R-Y601254") == .text("R-Y601254") && XLSXWriter.Cell.guess(nil) == .empty)
        // An ID with leading zeros is text, not a number that loses them.
        #expect(XLSXWriter.Cell.guess("000006543210") == .text("000006543210") && XLSXWriter.Cell.guess("0") == .number(0) && XLSXWriter.Cell.guess("0.5") == .number(0.5))
    }

    @Test func aWorkbookIsAZipOfXMLThatOfficeCanOpen() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "genacgt-xlsx-test-\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: file) }
        let kits = XLSXWriter.Sheet(name: "Kits", header: ["Kit", "Lab", "Coverage", "Notes"], rows: [
            [.text("654321"), .text("Biocampus"), .number(74.0), .text("two runs: 2024 & 2026 <ok>\nsecond line")],
            [.text("GFX0000001"), .text("Dante"), .number(8.9), .empty],
        ])
        let runs = XLSXWriter.Sheet(name: "Runs", header: ["Run"], rows: [])
        try XLSXWriter(sheets: [kits, runs]).write(to: file)
        // Zip-valid, with the parts the format needs.
        let list = Process(); list.executableURL = URL(fileURLWithPath: "/usr/bin/unzip"); list.arguments = ["-Z1", file.path]
        let out = Pipe(); list.standardOutput = out
        try list.run()
        let names = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
        list.waitUntilExit()
        #expect(list.terminationStatus == 0 && names.first == "[Content_Types].xml")
        for part in ["_rels/.rels", "xl/workbook.xml", "xl/styles.xml", "xl/_rels/workbook.xml.rels", "xl/worksheets/sheet1.xml", "xl/worksheets/sheet2.xml"] { #expect(names.contains(part), "\(part)") }
        // Every part is well-formed XML.
        for part in names where part.hasSuffix(".xml") || part.hasSuffix(".rels") {
            let read = Process(); read.executableURL = URL(fileURLWithPath: "/usr/bin/unzip"); read.arguments = ["-p", file.path, part.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")]  // unzip reads [ ] as a pattern
            let pipe = Pipe(); read.standardOutput = pipe
            try read.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            read.waitUntilExit()
            let parser = XMLParser(data: data)
            #expect(parser.parse(), "\(part): \(parser.parserError?.localizedDescription ?? "")")
        }
    }
}
