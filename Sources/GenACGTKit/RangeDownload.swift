import Foundation

/// One byte range of a download written straight into its place in the target as it arrives (pwrite at the range's offset):
/// no temporary file written and read again, and no piece held in memory (5 December 2026: a 64 MB piece was written twice,
/// so a 4 GB index cost 8 GB of writing). The app's `ChunkedDownload` fetches its pieces with it.
public enum RangeDownload {
    public enum Failure: Error, Equatable {
        /// The server's answer (206 for a range), or 0 when none came.
        case status(Int)
        /// Fewer or more bytes than the range holds.
        case length(Int64)
        case write
    }

    /// Fetches bytes `first...last` of `url` into `descriptor` at offset `first`. Returns the bytes written (the range's length).
    /// `written` hears the bytes in place so far after each chunk, so a try cut off midway can ask only for the rest.
    public static func fetch(_ url: URL, _ first: Int64, _ last: Int64, into descriptor: Int32,
                             session: URLSession = .shared, timeout: TimeInterval = 60,
                             written reached: (@Sendable (Int64) -> Void)? = nil) async throws -> Int64 {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("bytes=\(first)-\(last)", forHTTPHeaderField: "Range")
        let writer = Writer(descriptor: descriptor, offset: first, reached: reached)
        let task = session.dataTask(with: request)
        task.delegate = writer
        let written: Int64 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                writer.start(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        guard written == last - first + 1 else { throw Failure.length(written) }
        return written
    }

    /// The task's delegate: each chunk written at the next offset as it comes; the end resumes the caller once.
    private final class Writer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let descriptor: Int32
        private let lock = NSLock()
        private var position: Int64
        private let first: Int64
        private var failure: Error?
        private var continuation: CheckedContinuation<Int64, Error>?
        private let reached: (@Sendable (Int64) -> Void)?

        init(descriptor: Int32, offset: Int64, reached: (@Sendable (Int64) -> Void)?) {
            self.descriptor = descriptor
            self.position = offset
            self.first = offset
            self.reached = reached
        }

        func start(_ continuation: CheckedContinuation<Int64, Error>) {
            lock.lock(); self.continuation = continuation; lock.unlock()
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 206 else {
                lock.withLock { failure = Failure.status(status) }
                return .cancel
            }
            return .allow
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock(); defer { lock.unlock() }
            guard failure == nil else { return }
            var ok = true
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                var done = 0
                while done < raw.count {
                    let n = pwrite(descriptor, raw.baseAddress! + done, raw.count - done, off_t(position + Int64(done)))
                    if n <= 0 { ok = false; return }
                    done += n
                }
            }
            if ok { position += Int64(data.count); reached?(position - first) } else { failure = Failure.write; dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            let continuation = self.continuation
            self.continuation = nil
            let result: Result<Int64, Error> = if let failure { .failure(failure) } else if let error { .failure(error) } else { .success(position - first) }
            lock.unlock()
            continuation?.resume(with: result)
        }
    }
}
