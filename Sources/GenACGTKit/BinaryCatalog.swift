import Foundation

/// A command-line tool shipped inside the app (from BundledResources/).
public struct BundledTool: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable {
        /// A Mach-O program.
        case program
        /// A script with a #! line (for example a wrapper around a jar).
        case script
        /// A shared library the programs load (.dylib).
        case library
    }

    public var url: URL
    public var kind: Kind
    public var size: Int64
    public var isExecutable: Bool
    public var id: String { url.path }
    public var name: String { url.lastPathComponent }
}

/// Finds the bundled tools and the environment to run them with.
///   build.sh copies BundledResources/ into GenACGT.app/Contents/Resources/BundledResources/
///   GENACGT_BIN_DIR=<dir> overrides the location (tests, development).
public enum BinaryCatalog {
    public static let folderName = "BundledResources"
    public static let overrideKey = "GENACGT_BIN_DIR"

    public static func locate(resourceURL: URL?, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let path = environment[overrideKey], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        guard let folder = resourceURL?.appending(path: folderName, directoryHint: .isDirectory) else { return nil }
        return FileManager.default.fileExists(atPath: folder.path) ? folder : nil
    }

    /// Every program, script, and library in the folder and its subfolders. samtools-rs' folder is not entered: its programs
    /// have the stock ones' names, and would be taken for them here and on PATH (`SamtoolsRS.Port` finds them).
    public static func scan(_ folder: URL, fileManager: FileManager = .default) -> [BundledTool] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .isExecutableKey]
        guard let enumerator = fileManager.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var tools: [BundledTool] = []
        for case let file as URL in enumerator {
            guard file.lastPathComponent != SamtoolsRS.folderName else {
                enumerator.skipDescendants()
                continue
            }
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let kind = kind(of: file) else { continue }
            tools.append(BundledTool(url: file, kind: kind, size: Int64(values.fileSize ?? 0),
                                     isExecutable: values.isExecutable ?? false))
        }
        return tools.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The tool with this name, or nil.
    public static func tool(named name: String, in tools: [BundledTool]) -> BundledTool? {
        tools.first { $0.name == name && $0.kind != .library }
    }

    /// The base environment with the tool folders first on PATH and the
    /// library folders on DYLD_FALLBACK_LIBRARY_PATH.
    public static func environment(for tools: [BundledTool], base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        func folders(_ kinds: Set<BundledTool.Kind>) -> [String] {
            var seen = Set<String>()
            return tools.filter { kinds.contains($0.kind) }
                .map { $0.url.deletingLastPathComponent().path }
                .filter { seen.insert($0).inserted }
        }
        // The app's malloc setting is the app's: the tools keep their own (`MallocLargeCache`).
        var env = MallocLargeCache.forTools(base)
        let bins = folders([.program, .script])
        if !bins.isEmpty {
            env["PATH"] = (bins + [base["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        }
        let libs = folders([.library])
        if !libs.isEmpty {
            env["DYLD_FALLBACK_LIBRARY_PATH"] = (libs + [base["DYLD_FALLBACK_LIBRARY_PATH"]].compactMap { $0 })
                .joined(separator: ":")
        }
        return env
    }

    /// Mach-O magic numbers and the #! of scripts. Anything else is data.
    static func kind(of file: URL) -> BundledTool.Kind? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count >= 2 else { return nil }
        let bytes = [UInt8](head)
        if bytes.starts(with: [0x23, 0x21]) { return .script }
        guard bytes.count == 4 else { return nil }
        let machO: [[UInt8]] = [
            [0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE], // thin, little endian
            [0xCA, 0xFE, 0xBA, 0xBE], [0xCA, 0xFE, 0xBA, 0xBF], // universal
        ]
        guard machO.contains(bytes) else { return nil }
        return file.pathExtension == "dylib" || file.lastPathComponent.contains(".dylib") ? .library : .program
    }

    /// The tool's version line, from `--version` or, failing that, its usage text.
    /// Runs the tool for at most `timeout` seconds.
    @concurrent
    public static func probeVersion(_ tool: BundledTool, environment: [String: String], timeout: Double = 3) async -> String? {
        guard tool.kind != .library else { return nil }
        for arguments in [["--version"], ["version"], []] {
            if let line = versionLine(in: run(tool.url, arguments, environment: environment, timeout: timeout), tool: tool.name) {
                return line
            }
        }
        return nil
    }

    /// Picks the line that names a version: "samtools 1.21", "Version: 0.7.18".
    public static func versionLine(in output: String, tool: String) -> String? {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let pattern = /\d+\.\d+/
        if let line = lines.first(where: { $0.lowercased().hasPrefix("version") && $0.contains(pattern) }) { return line }
        if let line = lines.first(where: { $0.lowercased().contains(tool.lowercased()) && $0.contains(pattern) }) { return line }
        return lines.first { $0.contains(pattern) && $0.count <= 80 }
    }

    /// What samtools says of the htslib built into it (`samtools --version`), for Developer › Bundled Tools' Built In.
    public static func htslibReport(samtools: BundledTool, environment: [String: String], timeout: Double = 3) async -> BuiltInLibrary.HTSlibReport {
        BuiltInLibrary.HTSlibReport(samtoolsVersionOutput: run(samtools.url, ["--version"], environment: environment, timeout: timeout))
    }

    private static func run(_ executable: URL, _ arguments: [String], environment: [String: String], timeout: Double) -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        // Read while it runs: a tool that says more than the pipe holds (64 kB) would wait for its reader until the timeout. On
        // this one thread: a second one may not get its turn on a busy Mac, and the tool's words were then lost (23 December 2026).
        let deadline = Date.now.addingTimeInterval(timeout)
        let reading = pipe.fileHandleForReading.fileDescriptor
        var said = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        while Date.now < deadline {
            var ready = pollfd(fd: reading, events: Int16(POLLIN), revents: 0)
            let count = poll(&ready, 1, 200)
            // Nothing to read and the tool has ended: something it started may hold the pipe open still.
            if count == 0, !process.isRunning { break }
            guard count > 0 else { continue }
            let read = read(reading, &buffer, buffer.count)
            guard read > 0 else { break }
            if said.count < 16_384 { said.append(contentsOf: buffer[..<read]) }
        }
        while process.isRunning && Date.now < deadline { usleep(20_000) }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        return String(decoding: said.prefix(16_384), as: UTF8.self)
    }
}
