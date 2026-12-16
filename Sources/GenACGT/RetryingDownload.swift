import Foundation
import GenACGTKit

/// A download that survives a dropped connection: a big file (ClinVar's 400 MB from NCBI) lost its connection while
/// another download filled the line, and the whole file was lost with it. Up to five tries, each from where the last
/// stopped when the server allows (URLError's resume data), waiting 5, 10, 15… seconds between them. `progress` hears
/// how much has come, twice a second, and each new try.
enum RetryingDownload {
    struct Progress: Equatable {
        var received: Int64
        /// nil while the server has not said.
        var total: Int64?
        /// The try, from 1; above 1 after a dropped connection.
        var attempt: Int

        var fraction: Double? { total.map { $0 > 0 ? min(1, Double(received) / Double($0)) : 0 } }

        /// "120 MB of 410 MB", "120 MB", with "· try 2 of 5" after a drop.
        var text: String {
            let style = ByteCountFormatStyle(style: .file)
            let amount = total.map { "\(received.formatted(style)) of \($0.formatted(style))" } ?? received.formatted(style)
            return attempt > 1 ? "\(amount) · try \(attempt) of \(RetryingDownload.attempts)" : amount
        }
    }

    static let attempts = 5

    /// The whole file came: 200, or 206 (Partial Content) for the rest of it after a resumed try. Checking for 200
    /// alone refused ClinVar's GRCh37 once a dropped connection had been resumed ("NCBI answered 206").
    static func succeeded(_ response: URLResponse) -> Bool {
        guard let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return status == 200 || status == 206
    }

    /// A download the server refused: who answered what, for what.
    struct Refused: LocalizedError {
        var server: String
        var status: Int
        var what: String
        var errorDescription: String? { "\(server) answered \(status) for \(what)." }
    }

    /// The file as it arrived, the caller's from here: moved into place, or removed (a `defer` right after the call
    /// does both cases). A file the server refused is removed here, and the error says who refused what. URLSession's
    /// async download hands its temporary file over and never removes it: five refused ClinVar downloads, a gigabyte,
    /// sat in the temporary folder.
    static func fetch(_ url: URL, from server: String, what: String, progress: (@MainActor (Progress) -> Void)? = nil) async throws -> URL {
        let (file, response) = try await file(from: url, progress: progress)
        guard url.isFileURL || succeeded(response) else {
            try? FileManager.default.removeItem(at: file)
            throw Refused(server: server, status: (response as? HTTPURLResponse)?.statusCode ?? 0, what: what)
        }
        return file
    }

    static func file(from url: URL, progress: (@MainActor (Progress) -> Void)? = nil) async throws -> (URL, URLResponse) {
        var resume: Data?
        var already: Int64 = 0
        var unreached = 0
        for attempt in 1... {
            let catcher = TaskCatcher(), base = already, tryNumber = attempt - unreached
            let poller = Task { @MainActor in
                while !Task.isCancelled {
                    if let progress, let task = catcher.task {
                        let expected = task.countOfBytesExpectedToReceive
                        progress(Progress(received: base + task.countOfBytesReceived,
                                          total: expected > 0 ? base + expected : nil, attempt: tryNumber))
                    }
                    // Its file in the system's temporary folder, for the next launch to remove if this one is cut off.
                    DownloadTempFiles.note()
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
            defer { poller.cancel() }
            do {
                if let data = resume { return try await URLSession.shared.download(resumeFrom: data, delegate: catcher) }
                return try await URLSession.shared.download(from: url, delegate: catcher)
            } catch let error as URLError where NetworkPath.cannotReach(error) {
                // Nothing gets out from here: wait for the internet, and the try is not counted (the loop's next one is).
                resume = error.downloadTaskResumeData ?? resume
                if resume == nil { already = 0 }
                try await NetworkPath.waitUntilReachable(url)
                unreached += 1
            } catch let error as URLError where attempt - unreached < attempts && retries(error.code) {
                resume = error.downloadTaskResumeData
                // A resumed task counts only what it fetches itself.
                already = resume == nil ? 0 : already + (catcher.task?.countOfBytesReceived ?? 0)
                progress?(Progress(received: already, total: nil, attempt: attempt - unreached + 1))
                try await Task.sleep(for: .seconds(5 * (attempt - unreached)))
            } catch {
                // Given up: the part that came waits in the temporary folder for a resume that will not happen.
                let partial = DownloadLeftovers.partialFile(inResumeData: (error as? URLError)?.downloadTaskResumeData ?? resume,
                                                            tempFolder: FileManager.default.temporaryDirectory)
                if let partial { try? FileManager.default.removeItem(at: partial) }
                throw error
            }
        }
        fatalError("unreachable")
    }

    private static func retries(_ code: URLError.Code) -> Bool {
        [.networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost,
         .resourceUnavailable].contains(code)
    }

    /// Hands over the task URLSession makes, so its byte counts can be read.
    private final class TaskCatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var made: URLSessionTask?
        var task: URLSessionTask? { lock.withLock { made } }

        nonisolated func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            lock.withLock { made = task }
        }
    }
}
