import CLZMA
import Foundation

/// Unpacks a .tar.xz on every core: liblzma's multithreaded decoder (the liblzma macOS ships) feeds /usr/bin/tar, which
/// reads the tar from its standard input. /usr/bin/tar -xJf decodes xz on one core: GRCh38's minibwa index (4 GB packed,
/// 7 GB out, 278 blocks) took 107 s on an M5 Pro and about 4 minutes on an M1 Pro; on every core it took 7 s on the M5 Pro
/// (25 November 2026). An archive packed in one block (xz without -T) decodes on one core either way. A liblzma older
/// than 5.4 (no multithreaded decoder) leaves it to tar -xJf.
public enum XZArchive {
    public enum Failure: LocalizedError {
        case decode(Int32)
        case tar(String)
        public var errorDescription: String? {
            switch self {
            case .decode(let code): "The archive could not be unpacked (xz error \(code))."
            case .tar(let said): said
            }
        }
    }

    /// Whether the file starts with xz's magic bytes (FD 37 7A 58 5A 00).
    public static func isXZ(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 6)).map { [UInt8]($0) } == [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]
    }

    /// liblzma 5.4.0 and later have lzma_stream_decoder_mt.
    public static var decodesOnEveryCore: Bool { lzma_version_number() >= 50_040_002 }

    /// Unpacks `archive` into `folder` (the members named, else all of it).
    public static func extract(_ archive: URL, into folder: URL, members: [String] = []) throws {
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        let errors = Pipe()
        tar.standardError = errors
        tar.standardOutput = FileHandle.nullDevice
        guard decodesOnEveryCore else {
            tar.arguments = ["-xJf", archive.path, "-C", folder.path] + members
            try tar.run()
            let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            tar.waitUntilExit()
            guard tar.terminationStatus == 0 else { throw Failure.tar(lastLine(said, tar.terminationStatus)) }
            return
        }
        let input = Pipe()
        // A tar that ends early makes the next write fail with EPIPE, not SIGPIPE, which would end the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        tar.standardInput = input
        tar.arguments = ["-xf", "-", "-C", folder.path] + members
        try tar.run()
        // tar's complaints are read while it runs, so a full stderr pipe never stops it.
        nonisolated(unsafe) var said = Data()
        let reader = Thread { said = errors.fileHandleForReading.readDataToEndOfFile() }
        reader.start()
        var decodeError: Error?
        do { try decode(archive, to: input.fileHandleForWriting) } catch { decodeError = error }
        try? input.fileHandleForWriting.close()
        tar.waitUntilExit()
        while !reader.isFinished { Thread.sleep(forTimeInterval: 0.01) }
        if let decodeError { throw decodeError }
        guard tar.terminationStatus == 0 else {
            throw Failure.tar(lastLine(String(decoding: said, as: UTF8.self), tar.terminationStatus))
        }
    }

    /// Decodes the .xz into `output`, on as many threads as the Mac has cores, a quarter of its memory at most for them.
    public static func decode(_ archive: URL, to output: FileHandle) throws {
        let source = try FileHandle(forReadingFrom: archive)
        defer { try? source.close() }
        var stream = clzma_stream()
        var options = clzma_mt()
        options.threads = UInt32(max(1, ProcessInfo.processInfo.activeProcessorCount))
        options.memlimit_threading = ProcessInfo.processInfo.physicalMemory / 4
        options.memlimit_stop = .max
        let started = lzma_stream_decoder_mt(&stream, &options)
        guard started == Int32(CLZMA_OK.rawValue) else { throw Failure.decode(started) }
        defer { lzma_end(&stream) }

        let inSize = 8 << 20, outSize = 4 << 20
        let input = UnsafeMutablePointer<UInt8>.allocate(capacity: inSize)
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: outSize)
        defer { input.deallocate(); out.deallocate() }
        let descriptor = source.fileDescriptor
        var atEnd = false
        while true {
            if stream.avail_in == 0, !atEnd {
                let got = read(descriptor, input, inSize)
                guard got >= 0 else { throw CocoaError(.fileReadUnknown) }
                atEnd = got == 0
                stream.next_in = UnsafePointer(input)
                stream.avail_in = got
            }
            stream.next_out = out
            stream.avail_out = outSize
            let code = lzma_code(&stream, Int32(atEnd ? CLZMA_FINISH.rawValue : CLZMA_RUN.rawValue))
            let produced = outSize - stream.avail_out
            if produced > 0 { try output.write(contentsOf: Data(bytesNoCopy: out, count: produced, deallocator: .none)) }
            if code == Int32(CLZMA_STREAM_END.rawValue) { return }
            guard code == Int32(CLZMA_OK.rawValue) else { throw Failure.decode(code) }
        }
    }

    private static func lastLine(_ said: String, _ status: Int32) -> String {
        said.split(separator: "\n").last.map(String.init) ?? "tar ended with \(status)"
    }
}
