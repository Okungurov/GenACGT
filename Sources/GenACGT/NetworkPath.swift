import AppKit
import Foundation
import Network
import Synchronization

/// Whether this Mac has a network now, and whether it is a metered one (`NWPathMonitor`): a download that loses the network
/// waits for it to come back instead of using up its tries, and a big one on a phone's hotspot or with Low Data Mode on is
/// asked for first (13 December 2026, #11). The download's line says what it waits for.
nonisolated enum NetworkPath {
    private struct Now { var online = true; var metered = false }
    private static let now = Mutex(Now())
    private static let monitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let state = Now(online: path.status == .satisfied, metered: path.isExpensive || path.isConstrained)
            now.withLock { $0 = state }
            Task { @MainActor in
                NetworkState.shared.isOnline = state.online
                NetworkState.shared.isMetered = state.metered
                if !state.metered { MeteredAsk.answer = nil }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.genacgt.network"))
        return monitor
    }()

    /// A download this big or bigger is asked for on a metered network.
    static let bigDownload: Int64 = 500 << 20

    /// Starts watching (once); called at launch so the first answer is in before a download asks.
    static func start() { _ = monitor }

    static var isOnline: Bool {
        start()
        return now.withLock { $0.online }
    }

    /// A phone's hotspot (expensive) or Low Data Mode (constrained).
    static var isMetered: Bool {
        start()
        return now.withLock { $0.metered }
    }

    /// Returns once the network is back; throws when the task is cancelled meanwhile.
    static func waitUntilOnline() async throws {
        while !isOnline {
            try await Task.sleep(for: .seconds(2))
        }
    }

    /// A failure that says the server cannot be reached from here, not that it refused: no internet, a name not found.
    /// macOS counts any connected link as a network (a Thunderbolt bridge between two Macs, a router with its line down), so
    /// `isOnline` stays true while nothing gets out (15 December 2026: the M1, cabled to the M5 and offline, failed an index
    /// download at once).
    static func cannotReach(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [.notConnectedToInternet, .dnsLookupFailed, .cannotFindHost, .cannotConnectToHost, .internationalRoamingOff,
                .dataNotAllowed].contains(code)
    }

    /// Returns once `url`'s server answers (any answer), asking every 15 s; throws when the task is cancelled meanwhile.
    /// The downloads' lines say they wait for the internet.
    static func waitUntilReachable(_ url: URL) async throws {
        await MainActor.run { NetworkState.shared.waitsForInternet += 1 }
        defer { Task { @MainActor in NetworkState.shared.waitsForInternet -= 1 } }
        while true {
            try await waitUntilOnline()
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.httpMethod = "HEAD"
            do {
                _ = try await URLSession.shared.data(for: request)
                return
            } catch {
                try Task.checkCancellation()
                // An answer of another kind (a timeout, a reset): the download's own tries take it from here.
                guard cannotReach(error) else { return }
            }
            try await Task.sleep(for: .seconds(15))
        }
    }

    /// Before `bytes` are fetched: on a metered network the person is asked once; told to wait, the download waits until
    /// the Mac is on another network, and goes on by itself.
    static func mayFetch(bytes: Int64, what: String) async throws {
        guard bytes >= bigDownload else { return }
        while isMetered {
            if await MeteredAsk.allows(bytes: bytes, what: what) { return }
            await MainActor.run { NetworkState.shared.waitsForUnmetered = true }
            defer { Task { @MainActor in NetworkState.shared.waitsForUnmetered = false } }
            try await Task.sleep(for: .seconds(5))
        }
    }
}

/// The person's answer for this metered network: asked once, kept until the Mac leaves it.
@MainActor
enum MeteredAsk {
    static var answer: Bool?
    private static var asking: Task<Bool, Never>?

    static func allows(bytes: Int64, what: String) async -> Bool {
        if Store.isOverridden { return true }
        if let answer { return answer }
        if let asking { return await asking.value }
        let task = Task { @MainActor () -> Bool in
            let alert = NSAlert()
            alert.messageText = "Download \(bytes.formatted(.byteCount(style: .file))) on this network?"
            alert.informativeText = "This Mac is on a network macOS counts as metered (a phone’s hotspot, or Low Data Mode). GenACGT wants to download \(what). Download it now, or wait: it goes on by itself once the Mac is on another network."
            alert.addButton(withTitle: "Wait for Another Network")
            alert.addButton(withTitle: "Download Now")
            return alert.runModal() == .alertSecondButtonReturn
        }
        asking = task
        let allowed = await task.value
        asking = nil
        answer = allowed
        return allowed
    }
}

/// The network's state for views.
@MainActor @Observable
final class NetworkState {
    static let shared = NetworkState()
    var isOnline = true
    var isMetered = false
    /// A download waits for a network that is not metered.
    var waitsForUnmetered = false
    /// Downloads waiting for the internet on a network that does not reach it (`NetworkPath.waitUntilReachable`).
    var waitsForInternet = 0
    /// No network, or one with no way out: a download's line says it waits.
    var isCutOff: Bool { !isOnline || waitsForInternet > 0 }
}
