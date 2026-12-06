import Foundation

/// A spreadsheet file (.xlsx, Office Open XML) written with no library: a few small XML files packed by macOS's own zip.
/// Excel, Numbers, and Google Sheets (by uploading the file) open it. Text is stored inline, numbers as numbers, the
/// first row of each sheet is a bold header that stays in view, columns take the width of what they hold, and every
/// sheet has the filter on.
public struct XLSXWriter {
    public enum Cell: Equatable, Sendable {
        case text(String)
        case number(Double)
        case empty

        /// A cell from a value that may be a number: "93.2" is a number, "R-Y601254" is text.
        public static func guess(_ value: String?) -> Cell {
            guard let value, !value.isEmpty else { return .empty }
            if let number = Double(value), value.first != "0" || value == "0" || value.hasPrefix("0."), !value.hasPrefix("+") { return .number(number) }
            return .text(value)
        }
    }

    public struct Sheet: Sendable {
        public var name: String
        public var header: [String]
        public var rows: [[Cell]]
        public init(name: String, header: [String], rows: [[Cell]]) { self.name = name; self.header = header; self.rows = rows }
    }

    public enum Failure: Error, LocalizedError {
        case zip(String)
        public var errorDescription: String? { if case .zip(let why) = self { "The spreadsheet could not be packed: \(why)" } else { nil } }
    }

    public var sheets: [Sheet]
    public init(sheets: [Sheet]) { self.sheets = sheets }

    /// Writes the workbook to `url` (replacing a file there).
    public func write(to url: URL) throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appending(path: "genacgt-xlsx-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        func put(_ path: String, _ text: String) throws {
            let file = work.appending(path: path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        let sheets = self.sheets.isEmpty ? [Sheet(name: "Sheet1", header: [], rows: [])] : self.sheets
        let names = Self.uniqueNames(sheets.map(\.name))
        try put("[Content_Types].xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>\(sheets.indices.map { "<Override PartName=\"/xl/worksheets/sheet\($0 + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>" }.joined())</Types>
        """)
        try put("_rels/.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """)
        try put("xl/workbook.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>\(names.enumerated().map { "<sheet name=\"\(Self.escape($1))\" sheetId=\"\($0 + 1)\" r:id=\"rId\($0 + 1)\"/>" }.joined())</sheets></workbook>
        """)
        try put("xl/_rels/workbook.xml.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(sheets.indices.map { "<Relationship Id=\"rId\($0 + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\($0 + 1).xml\"/>" }.joined())<Relationship Id="rId\(sheets.count + 1)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
        """)
        // Style 0 is plain, 1 is the bold header on a light fill.
        try put("xl/styles.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FFE8EEF7"/><bgColor indexed="64"/></patternFill></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
        """)
        for (index, sheet) in sheets.enumerated() { try put("xl/worksheets/sheet\(index + 1).xml", Self.worksheet(sheet)) }
        try? fm.removeItem(at: url)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        // The content types file first, as the format asks; no extra file attributes.
        zip.arguments = ["-q", "-X", "-r", url.path, "[Content_Types].xml", "_rels", "xl"]
        zip.currentDirectoryURL = work
        let errors = Pipe()
        zip.standardError = errors
        zip.standardOutput = FileHandle.nullDevice
        try zip.run()
        let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw Failure.zip(said.isEmpty ? "zip ended with \(zip.terminationStatus)" : said) }
    }

    // MARK: Pieces

    /// "A", "B", … "Z", "AA": a column's letters.
    static func column(_ index: Int) -> String {
        var n = index, letters = ""
        repeat { letters = String(UnicodeScalar(UInt8(65 + n % 26))) + letters; n = n / 26 - 1 } while n >= 0
        return letters
    }

    /// Sheet names are at most 31 characters, with none of : \ / ? * [ ], and each one only once.
    static func uniqueNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.map { raw in
            var name = String(raw.map { ":\\/?*[]".contains($0) ? "-" : $0 }.prefix(31))
            if name.isEmpty { name = "Sheet" }
            var candidate = name, n = 2
            while seen.contains(candidate.lowercased()) { candidate = String(name.prefix(28)) + " \(n)"; n += 1 }
            seen.insert(candidate.lowercased())
            return candidate
        }
    }

    /// Text inside XML: the five characters that mean something, and none of the control characters XML forbids.
    static func escape(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            case "\t", "\n", "\r": out.unicodeScalars.append(scalar)
            default: if scalar.value >= 0x20 && scalar.value != 0xFFFE && scalar.value != 0xFFFF { out.unicodeScalars.append(scalar) }
            }
        }
        return out
    }

    static func worksheet(_ sheet: Sheet) -> String {
        let width = max(sheet.header.count, sheet.rows.map(\.count).max() ?? 0)
        // A column is as wide as its longest text (to 60 characters), at least 8.
        var widths = [Double](repeating: 8, count: max(width, 1))
        func measure(_ column: Int, _ text: String) { widths[column] = min(60, max(widths[column], Double(text.count) + 2)) }
        for (c, title) in sheet.header.enumerated() { measure(c, title) }
        for row in sheet.rows { for (c, cell) in row.enumerated() { if case .text(let t) = cell { measure(c, t.split(separator: "\n").first.map(String.init) ?? t) } } }
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
        xml += "<sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/></sheetView></sheetViews>"
        xml += "<cols>" + widths.enumerated().map { "<col min=\"\($0 + 1)\" max=\"\($0 + 1)\" width=\"\(String(format: "%.1f", $1))\" customWidth=\"1\"/>" }.joined() + "</cols><sheetData>"
        if !sheet.header.isEmpty {
            xml += "<row r=\"1\">" + sheet.header.enumerated().map { "<c r=\"\(column($0))1\" s=\"1\" t=\"inlineStr\"><is><t>\(escape($1))</t></is></c>" }.joined() + "</row>"
        }
        for (r, row) in sheet.rows.enumerated() {
            let number = r + 2
            xml += "<row r=\"\(number)\">"
            for (c, cell) in row.enumerated() {
                let ref = "\(column(c))\(number)"
                switch cell {
                case .text(let t): xml += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escape(t))</t></is></c>"
                case .number(let n): xml += "<c r=\"\(ref)\"><v>\(n.rounded() == n && abs(n) < 1e15 ? String(Int64(n)) : String(n))</v></c>"
                case .empty: break
                }
            }
            xml += "</row>"
        }
        xml += "</sheetData>"
        if !sheet.header.isEmpty { xml += "<autoFilter ref=\"A1:\(column(max(width, 1) - 1))\(max(sheet.rows.count + 1, 1))\"/>" }
        return xml + "</worksheet>"
    }
}
