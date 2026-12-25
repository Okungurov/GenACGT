import Foundation

/// What forensics found for one input.
public enum InputForensics: Sendable, Equatable {
    case bam(BAMForensics)
    case fastq(FASTQForensics)
    case unreadable(String)
}

/// Reads headers and the first records of inputs with the bundled tools.
public enum ForensicsReader {
    @concurrent
    public static func read(_ input: SequencingInput, samtools: URL?, environment: [String: String]) async -> InputForensics {
        switch input.kind {
        case .bam, .cram:
            guard let samtools else { return .unreadable("samtools is not bundled.") }
            let file = input.files[0].path
            let header = output(samtools, ["view", "-H", "--no-PG", file], environment: environment, limit: 32 << 20)
            guard header.status == 0, !header.text.isEmpty else {
                return .unreadable(header.text.split(separator: "\n").last.map(String.init) ?? "samtools could not read the header.")
            }
            // First reads, for instrument and read length. A CRAM may need its genome, which is not given here: then nothing
            // comes, quietly (no red line in Activity, and never a fetch from the network).
            var readEnvironment = environment
            if input.files[0].isCRAM { readEnvironment["REF_PATH"] = "/nonexistent/%s" }
            let reads = output(samtools, ["view", file], environment: readEnvironment, limit: 256 << 10, lines: 200,
                               failureAnswers: input.files[0].isCRAM)
            var forensics = SAMHeaderParser.forensics(header: header.text, reads: InstrumentDetector.sample(samLines: reads.text))
            forensics.isCRAM = input.files[0].isCRAM
            forensics.labHeader = LabProvenance.labHeaderLines(fromHeader: header.text)
            forensics.isAppBuild = LabProvenance.isAppBuild(header.text.split(separator: "\n"))
            forensics.knownReference = KnownReferences.identify(forensics.contigs, md5: forensics.contigMD5)?.title
            return .bam(forensics)
        case .fastqPair, .fastqSingle:
            let text = head(of: input.files[0], bytes: 64 << 10)
            guard var forensics = FASTQParser.forensics(text) else { return .unreadable("The first records are not FASTQ.") }
            // A pair: R2 must be R1's mate, not a copy of it (a file renamed by mistake).
            if input.kind == .fastqPair, input.files.count > 1 {
                forensics.problems += FASTQPairCheck.problems(r1: input.files[0], r2: input.files[1],
                                                              r1Text: text, r2Text: head(of: input.files[1], bytes: 64 << 10))
            }
            return .fastq(forensics)
        case .ora:
            return .unreadable("Illumina ORA compression needs Illumina's orad decompressor. Decompress to .fastq.gz first.")
        }
    }

    /// A CRAM's first reads with its genome (its read names tell the sequencer, flow cell, and lane; their lengths the read
    /// length), when the reading without one gave none (26 November 2026: a WGS Extract CRAM of Dante's MGI reads said no
    /// sequencer, and the builds from it PL:ILLUMINA).
    @concurrent
    public static func firstReads(of cram: URL, reference: URL, samtools: URL, environment: [String: String]) async -> ReadSample? {
        let reads = output(samtools, ["view", "--reference", reference.path, cram.path], environment: environment, limit: 256 << 10, lines: 200,
                           failureAnswers: true)
        return InstrumentDetector.sample(samLines: reads.text)
    }

    /// The first bytes of a FASTQ, decompressed when it is gzip or bzip2.
    public static func head(of file: URL, bytes: Int) -> String {
        let name = file.lastPathComponent.lowercased()
        // In the app (`GzipPrefix`: BGZF's blocks through libdeflate, a plain gzip through zlib), not /usr/bin/gzip: what
        // the first compressed bytes give, read again with four times as many while that is short of `bytes` and the file
        // goes on (a cut head is no error here).
        if name.hasSuffix(".gz") {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
            defer { try? handle.close() }
            var read = max(64 << 10, bytes)
            while true {
                try? handle.seek(toOffset: 0)
                let packed = (try? handle.read(upToCount: read)) ?? Data()
                let text = GzipPrefix.inflate(packed, limit: bytes)
                if text.count >= bytes || packed.count < read || read >= 256 << 20 { return String(decoding: text, as: UTF8.self) }
                read *= 4
            }
        }
        if name.hasSuffix(".bz2") {
            return output(URL(fileURLWithPath: "/usr/bin/bzip2"), ["-dc", file.path], environment: [:], limit: bytes).text
        }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        return String(decoding: (try? handle.read(upToCount: bytes)) ?? Data(), as: UTF8.self)
    }

    /// Runs a tool and reads its output up to `limit` bytes or `lines` lines, then stops it.
    /// `failureAnswers`: a failure is the answer asked for, not an error (a CRAM read without its genome to learn whether it
    /// needs one): the Activity window lists it as finished, without the tool's complaint in red.
    public static func output(_ tool: URL, _ arguments: [String], environment: [String: String], limit: Int, lines: Int? = nil,
                              failureAnswers: Bool = false) -> (text: String, status: Int32) {
        let process = Process()
        process.executableURL = SamtoolsRS.runnable(tool, arguments)
        process.arguments = arguments
        if !environment.isEmpty { process.environment = environment }
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return ("", -1) }
        let logged = ToolLog.shared.start(tool, arguments, pid: process.processIdentifier)
        // stderr is read while stdout is: read after it, a tool that wrote more than the pipe holds (64 KB of warnings) before
        // closing stdout waited on stderr while this waited on stdout, both for good (as `XZArchive.extract` reads tar's).
        nonisolated(unsafe) var errors = Data()
        let errorReader = Thread { errors = err.fileHandleForReading.readDataToEndOfFile() }
        errorReader.start()
        var data = Data()
        var stoppedEarly = false
        var newlines = 0
        while data.count < limit {
            let chunk = nextChunk(out.fileHandleForReading)
            if chunk.isEmpty { break }
            data.append(chunk)
            // Count only the new chunk: recounting everything made long reads quadratic.
            if let lines {
                newlines += chunk.withUnsafeBytes { raw in raw.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } }
                if newlines >= lines { stoppedEarly = true; break }
            }
        }
        if data.count >= limit { stoppedEarly = true }
        if stoppedEarly, process.isRunning { process.terminate() }
        process.waitUntilExit()
        while !errorReader.isFinished { Thread.sleep(forTimeInterval: 0.01) }
        // Stopped early on purpose (enough was read) is a success.
        ToolLog.shared.end(logged, status: stoppedEarly || failureAnswers ? 0 : process.terminationStatus,
                           message: failureAnswers ? "" : String(decoding: errors, as: UTF8.self))
        if let lines {
            let text = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).prefix(lines).joined(separator: "\n")
            return (text, 0)
        }
        let status = stoppedEarly ? 0 : process.terminationStatus
        return (status == 0 ? String(decoding: data.prefix(limit), as: UTF8.self) : String(decoding: errors, as: UTF8.self), status)
    }

    /// A tool's output a line at a time, as it comes (no line kept): `body` gets each line without its newline. It stops
    /// after `lines` lines or `bytes` bytes, ending the tool, which is then a success (enough was read), as `output` treats
    /// it. Returns the tool's status. For outputs too big to hold (the statistics' 200,000-read sample, 67 MB at 50x).
    @discardableResult
    public static func forEachLine(_ tool: URL, _ arguments: [String], environment: [String: String], lines: Int? = nil,
                                   bytes: Int = .max, body: (Substring) -> Void) -> Int32 {
        let process = Process()
        process.executableURL = SamtoolsRS.runnable(tool, arguments)
        process.arguments = arguments
        if !environment.isEmpty { process.environment = environment }
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return -1 }
        let logged = ToolLog.shared.start(tool, arguments, pid: process.processIdentifier)
        nonisolated(unsafe) var errors = Data()
        let errorReader = Thread { errors = err.fileHandleForReading.readDataToEndOfFile() }
        errorReader.start()
        var carry = Data(), seen = 0, read = 0, stoppedEarly = false
        reading: while true {
            let chunk = nextChunk(out.fileHandleForReading)
            if chunk.isEmpty { break }
            read += chunk.count
            carry.append(chunk)
            var start = carry.startIndex
            while let newline = carry[start...].firstIndex(of: 10) {
                body(Substring(String(decoding: carry[start..<newline], as: UTF8.self)))
                start = carry.index(after: newline)
                seen += 1
                if let lines, seen >= lines { stoppedEarly = true; break reading }
            }
            carry = Data(carry[start...])
            if read >= bytes { stoppedEarly = true; break }
        }
        if !stoppedEarly, !carry.isEmpty { body(Substring(String(decoding: carry, as: UTF8.self))) }
        if stoppedEarly, process.isRunning { process.terminate() }
        process.waitUntilExit()
        while !errorReader.isFinished { Thread.sleep(forTimeInterval: 0.01) }
        let status = stoppedEarly ? 0 : process.terminationStatus
        ToolLog.shared.end(logged, status: status, message: String(decoding: errors, as: UTF8.self))
        return status
    }

    /// The next piece of a pipe, its autoreleased NSData let go at once: read in a loop on a thread with no pool of its own,
    /// every piece stayed until the whole read ended (6 December 2026: the statistics' 44 pileup windows, already counted
    /// line by line, held 67–87 MB of 12 KB pieces until the measuring ended).
    static func nextChunk(_ handle: FileHandle) -> Data {
        autoreleasepool { handle.availableData }
    }
}
