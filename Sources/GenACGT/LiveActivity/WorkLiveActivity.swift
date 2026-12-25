import AppKit
import Foundation
import GenACGTKit
import os

/// Whether a Live Activity is in the menu bar now (C2, 21 December 2026, the person's concept): while it is, the window's
/// own Active badge steps aside, since the menu bar shows the same.
@Observable @MainActor
final class LiveActivityState {
    static let shared = LiveActivityState()
    var isShowing = false
    /// defaults: show Active in the title bar too, with the Live Activity on (Settings › General).
    nonisolated static let alsoInWindowKey = "active.alsoInWindow"
}

#if canImport(ActivityKit, _version: 313)          // see WorkAttributes.swift
import ActivityKit

/// What Active shows (`AppModel.baseActivity`), in the menu bar as one Live Activity (macOS 27.3 and later), so work can be
/// followed with GenACGT's window closed. Asks Active once a second, as the Dock does, never a view's changes. Every kind of
/// work belongs to a group with its own rules (Kit `LiveGroup`). When the work ends the activity says how (done, the Y
/// branch, a failure in plain words) for as long as its group says, then goes.
@MainActor
final class WorkLiveActivity {
    static let shared = WorkLiveActivity()
    private var watch: Timer?
    private weak var model: AppModel?
    private let log = Logger(subsystem: "com.genacgt.app", category: "live-activity")

    /// Since when Active has had something (nil: nothing), and the kinds of work seen since.
    private var busySince: Date?
    private var current: Any?
    private var sent: WorkStateKey?
    private var sentAt = Date.distantPast
    /// How many bases have flowed through the strand, and its pace now (bases a second, following the load softly).
    private var flow = 0.0
    private var pace = 0.0
    private var flowedAt = Date.distantPast
    /// What was going on, for the end: a run, a search.
    private var lastKind = ""
    private var lastGroup = LiveGroup.make
    /// The haplogroups looked for in this work, the ones that were seen unread, and how far each has come out.
    private var places: [Activity.Place] = []
    private var lastKit: String?
    private var unread: Set<String> = [], out: [String: Int] = [:]
    private var runOutcomeBefore: String?
    /// When one was last asked for: one the system took away (the person dismissed it, or the first ask for permission went
    /// unanswered) is asked for again a minute later at most, never every second.
    private var requestedAt = Date.distantPast
    static let askAgainAfter: TimeInterval = 60

    /// Settings › General › Live Activities, and Window › Live Activities (on unless turned off).
    nonisolated static let enabledKey = "liveActivity.enabled"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// None: Active and the Live Activity are one (19 December 2026, the person's main rule), so it shows from the first second.
    static let shortest: TimeInterval = 0
    /// While the strand flows, an update a second carries its new place and macOS glides it there (`FlowingStrand`); at rest
    /// (paused, no network, nobody at the Mac) the numbers alone, now and then.
    static let updateEvery: TimeInterval = 1, updateAtRest: TimeInterval = 15
    /// The flow costs about 0.85 of a core (measured on the M5, 22 December 2026: macOS draws the menu bar at every
    /// frame), so it is only for someone to see: with no key or mouse touched for this long and no card held open, or the
    /// display asleep, the strand comes to rest and the cores go to the work; it flows again at the first touch.
    static let nobodyAfter: TimeInterval = 3 * 60
    /// With no update for this long the app is gone (an update goes at least every 15 s while it works): the activity shows
    /// stopped (`shownState` in the extension). A copy of GenACGT started later ends it (`endLeftovers`).
    static let staleAfter: TimeInterval = 120

    func start(model: AppModel) {
        guard #available(macOS 27.3, *), watch == nil else { return }
        endLeftovers()
        // APP_LIVE_DEMO=1 with a test store: a made-up build in the menu bar, to check the extension shows; a greater number is
        // how many seconds it lasts. "haplo": made-up haplogroups being found, to look at how they appear.
        let wanted = ProcessInfo.processInfo.environment["APP_LIVE_DEMO"]
        let seconds = wanted == "haplo" ? 30 : wanted.flatMap(Double.init) ?? 0
        let demo = Store.isOverridden && seconds > 0
        // GENACGT_LIVE_ACTIVITY=1 with a test store: the real runs of that copy show in the menu bar too (17 December 2026: the
        // full builds on the M5 run in a test copy and showed nothing there; the person wanted to see them).
        let live = Store.isOverridden && ProcessInfo.processInfo.environment["GENACGT_LIVE_ACTIVITY"] == "1"
        guard demo || live || !Store.isOverridden else { return }
        self.model = model
        let started = Date.now
        // In the common modes: in the default one alone no update goes while a menu of GenACGT is open or a window is dragged.
        let watch = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let model = self.model else { return }
                // Turned off: nothing to show, so one showing now ends.
                self.tick(demo ? wanted == "haplo" ? Self.demoHaplogroups(since: started) : Self.demoActivity(since: started, lasts: max(100, seconds)) : Self.isEnabled ? model.baseActivity(at: .now) : nil, model: model)
            }
        }
        RunLoop.main.add(watch, forMode: .common)
        self.watch = watch
    }

    /// Activities a copy of GenACGT that quit or was stopped left in the menu bar: their work is over.
    @available(macOS 27.3, *)
    private func endLeftovers() {
        for activity in ActivityKit.Activity<WorkAttributes>.activities {
            nonisolated(unsafe) let leftover = activity
            Task { await leftover.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// GenACGT quits: its activity goes with it. It stayed in the menu bar, its strand standing still and its time running on,
    /// until the next start (23 December 2026, the person: "the ladder has stopped"). The app waits for macOS to take it,
    /// a second at most.
    func endAtQuit() {
        guard #available(macOS 27.3, *), let shown = current as? ActivityKit.Activity<WorkAttributes> else { return }
        current = nil
        watch?.invalidate()
        nonisolated(unsafe) let ending = shown
        let gone = DispatchSemaphore(value: 0)
        Task.detached {
            await ending.end(nil, dismissalPolicy: .immediate)
            gone.signal()
        }
        _ = gone.wait(timeout: .now() + 1)
    }

    private func tick(_ activity: Activity?, model: AppModel) {
        defer {
            let showing = current != nil
            if LiveActivityState.shared.isShowing != showing { LiveActivityState.shared.isShowing = showing }
        }
        guard #available(macOS 27.3, *) else { return }
        // Whatever Active shows, every kind (the person's main rule: our Active is the Live Activity).
        guard let activity else {
            busySince = nil
            if current != nil { end(model: model) }
            return
        }
        let now = Date.now
        if busySince == nil {
            busySince = now
            runOutcomeBefore = model.runs.lastOutcome.map { "\($0.0.rawValue)|\($0.1)" }
        }
        lastKind = activity.kind
        lastGroup = activity.group
        var state = Self.state(of: activity, now: now)
        let flows = moveStrand(activity, model: model, now: now)
        state.flow = flow
        state.flowing = flows
        // Another kit's work began without a gap: its places start empty.
        let kit = activity.kit ?? activity.live.kit
        if kit != lastKit { forgetPlaces() }
        lastKit = kit
        // A place seen once stays to the end: a search that ended leaves its answer where it was read.
        for place in activity.live.places {
            if let i = places.firstIndex(where: { $0.name == place.name }) { places[i] = place } else { places.append(place) }
        }
        places.sort { $0.kind == .y && $1.kind != .y }
        if !activity.live.places.isEmpty { state.answers = answers(model) }
        // One the system took away (19 December 2026, the M1: made at a click, gone 0.7 s later while the app went on updating
        // it, so nothing showed for the rest of the build): forgotten, so a new one is asked for.
        if let shown = current as? ActivityKit.Activity<WorkAttributes>, shown.activityState == .dismissed || shown.activityState == .ended {
            log.notice("Live Activity was taken away (\(String(describing: shown.activityState), privacy: .public)); asking again later")
            current = nil
            sent = nil
        }
        if let shown = current as? ActivityKit.Activity<WorkAttributes> {
            let key = WorkStateKey(state)
            guard key != sent || now.timeIntervalSince(sentAt) >= (flows ? Self.updateEvery - 0.2 : Self.updateAtRest) else { return }
            sent = key
            sentAt = now
            nonisolated(unsafe) let updating = shown
            Task { await updating.update(ActivityContent(state: state, staleDate: .now + Self.staleAfter)) }
            return
        }
        // ActivityKit starts one only while GenACGT is the app in front (else it refuses: visibility): work that began in the
        // background shows once the person comes back to GenACGT.
        guard let since = busySince, now.timeIntervalSince(since) >= Self.shortest, NSApp.isActive,
              now.timeIntervalSince(requestedAt) >= Self.askAgainAfter,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        requestedAt = now
        do {
            current = try ActivityKit.Activity.request(attributes: WorkAttributes(started: since),
                                                       content: ActivityContent(state: state, staleDate: .now + Self.staleAfter))
            sent = WorkStateKey(state)
            sentAt = now
        } catch {
            // Asked again a minute later (requestedAt), never given up for the rest of the work.
            log.error("Live Activity not started: \(String(describing: error), privacy: .public)")
        }
    }

    /// Moves the strand on by the time gone since the last look; whether it flows at all.
    private func moveStrand(_ activity: Activity, model: AppModel, now: Date) -> Bool {
        let still = !Self.isWatched || activity.kind == "Paused" || activity.live.waits
        let target = activity.group.pace(cpuLoad: model.hardware.history.last?.cpu ?? 0.5, waits: still)
        let gone = min(2, max(0, now.timeIntervalSince(flowedAt)))
        flowedAt = now
        // It stops at once (the last glide slows it down by itself), and follows the load a little at a time.
        pace = still ? 0 : pace == 0 ? target : pace + (target - pace) * 0.3
        flow += pace * gone
        // At rest its letters stand whole.
        if still { flow.round(.up) }
        return pace > 0
    }

    @available(macOS 27.3, *)
    private func end(model: AppModel) {
        guard let shown = current as? ActivityKit.Activity<WorkAttributes> else { current = nil; return }
        current = nil
        sent = nil
        var state = shown.content.state
        state.fraction = 1
        state.ends = nil
        state.outcome = .done
        state.message = nil
        flow.round(.up)
        state.flow = flow
        state.flowing = false
        state.answers = nil
        // A run's own outcome, when it ended in this stretch of work.
        if let (status, message) = model.runs.lastOutcome, "\(status.rawValue)|\(message)" != runOutcomeBefore,
           ["Run", "Paused"].contains(lastKind) {
            switch status {
            case .failed:
                state.outcome = .failed
                state.message = said(RunFailure.explain(message)?.what ?? String(message.suffix(140)))
            case .cancelled, .interrupted:
                state.outcome = .stopped
                state.message = message.isEmpty ? nil : said(String(message.suffix(140)))
            default: break
            }
        } else {
            // The haplogroups found, each in its place; a search that found none (a woman's Y, a failure) leaves none.
            let found = answers(model).filter { $0.value != nil }
            if !found.isEmpty { state.answers = found }
        }
        forgetPlaces()
        // What went wrong stays as long as news does, whatever the group.
        let stays = state.outcome == .done ? lastGroup.staysFor : LiveGroup.make.staysFor
        nonisolated(unsafe) let ending = shown
        let last = state
        Task {
            var state = last
            if stays > 0, var answers = state.answers {
                // The answers come out letter by letter, and the strand flows until the last one stands.
                while answers.contains(where: { $0.value != nil && $0.out < $0.all }) {
                    state.flowing = Self.isWatched
                    await ending.update(ActivityContent(state: state, staleDate: .now + Self.staleAfter))
                    try? await Task.sleep(for: .seconds(Self.updateEvery))
                    for i in answers.indices where answers[i].value != nil { answers[i].out = Self.isWatched ? min(answers[i].out + 1, answers[i].all) : answers[i].all }
                    state.answers = answers
                    state.flow = ((state.flow ?? 0) + 4 * Self.updateEvery).rounded(.up)
                }
                state.flowing = false
            }
            await ending.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: stays > 0 ? .after(.now + stays) : .immediate)
        }
    }

    private func forgetPlaces() {
        places = []
        unread = []
        out = [:]
    }

    /// The haplogroups as they stand now. One that was seen unread is sent with none of its letters first (`out` 0),
    /// and its letters come with the next updates, one after another (the person, 23 December 2026: "a haplogroup should appear
    /// one character at a time, festively"); one known from the start, or found with nobody there, just stands there.
    @available(macOS 27.3, *)
    private func answers(_ model: AppModel) -> [WorkAttributes.Answer] {
        places.map { place in
            let value = place.file.flatMap { model.haploStore.found(place.kind, file: $0) } ?? place.known
            guard value != nil else {
                unread.insert(place.name)
                return .init(name: place.name)
            }
            var answer = WorkAttributes.Answer(name: place.name, value: value, asked: unread.contains(place.name))
            answer.out = answer.asked && Self.isWatched ? min((out[place.name] ?? -1) + 1, answer.all) : answer.all
            out[place.name] = answer.out
            return answer
        }
    }

    /// Whether someone may be looking: a key or the mouse touched not long ago or a card held open, the display awake,
    /// motion wanted.
    private static var isWatched: Bool {
        CGDisplayIsAsleep(CGMainDisplayID()) == 0
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && (CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) <= nobodyAfter
                || isCardOpen)
    }

    /// A card open under the menu bar: MenuBarAgent has a window on the screen only then (seen on macOS 27.3). Whoever holds
    /// it open is looking, without touching anything (23 December 2026: the strand came to rest under the person's eyes).
    private static var isCardOpen: Bool {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { $0[kCGWindowOwnerName as String] as? String == "MenuBarAgent" }
    }

    @available(macOS 27.3, *)
    static func state(of activity: Activity, now: Date) -> WorkAttributes.ContentState {
        let words = activity.live.run.map { LiveGroup.words(run: $0, title: activity.title ?? activity.line, build: activity.reference?.badge) }
        return WorkAttributes.ContentState(
            kind: activity.kind,
            // Words only in the title, the numbers are the LA's own (21 December 2026, the person's screenshot: "72% · statistics,
            // rea…" as the title, then 72% three times).
            title: said(words?.name ?? activity.live.name ?? activity.title ?? activity.kind),
            short: (words?.short ?? activity.live.word).map(said),
            step: Self.words(of: activity.step ?? activity.line).map(said),
            kit: activity.kit ?? activity.live.kit,
            fraction: activity.fraction,
            // Rounded to the minute, so a countdown that moves a few seconds is not an update.
            ends: activity.left.map { Date(timeIntervalSinceReferenceDate: ((now + $0).timeIntervalSinceReferenceDate / 60).rounded() * 60) },
            build: (activity.reference ?? activity.live.build)?.rawValue,
            outcome: activity.kind == "Paused" ? .paused : .running,
            message: nil,
            stops: activity.stops?.map(said), stopIndex: activity.stopIndex, stopShares: activity.stopShares,
            trackFraction: activity.trackFraction, from: activity.from, to: activity.to, rate: activity.rate)
    }

    /// The step's words without its share and its time, which the card shows once, at its bar and at the right:
    /// "72% · statistics, reading the whole file · about 4 min left" → "statistics, reading the whole file".
    static func words(of step: String) -> String? {
        let kept = step.components(separatedBy: " · ").filter { part in
            let t = part.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && !t.hasSuffix("left") && !t.hasSuffix("l…") && !(t.hasSuffix("%") && Double(t.dropLast()) != nil)
        }
        return kept.isEmpty ? nil : kept.joined(separator: " · ")
    }

    /// A made-up build for APP_LIVE_DEMO: steps along the genome, then nothing (so it ends).
    private static func demoHaplogroups(since start: Date) -> Activity? {
        let t = Date.now.timeIntervalSince(start)
        guard t < 30 else { return nil }
        return Activity(kind: "Haplogroup", line: "Haplogroups being read", help: "", kit: "DEMO123", reference: .t2t,
                        live: .init(name: "Haplogroups", word: "Y mt", kit: "DEMO123", build: .t2t,
                                    places: [.init(kind: .y, known: t < 18 ? nil : "R-FTA13294"), .init(kind: .mt, known: t < 9 ? nil : "H2a1f4*")]))
    }

    private static func demoActivity(since start: Date, lasts: Double) -> Activity? {
        let t = Date.now.timeIntervalSince(start)
        guard t < lasts else { return nil }
        let share = min(1, max(0, (t - 5) / (lasts - 10)))
        return Activity(kind: "Run", line: "\(Int(share * 100))% · Build T2T with minibwa", fraction: share, help: "",
                        kit: "DEMO123", reference: .t2t, title: "Build T2T with minibwa",
                        step: "Step \(min(7, Int(share * 7) + 1)) of 7", left: max(0, lasts - 5 - t),
                        stops: ["align", "sort", "write", "measure"], stopIndex: [0.7, 0.85, 0.94].filter { $0 <= share }.count,
                        stopShares: [0, 0.7, 0.85, 0.94], trackFraction: share, live: .init(run: .align))
    }
}

/// What makes an update worth sending at once: the fraction, the time, and the strand's place are left out (they go in their own time).
private struct WorkStateKey: Equatable {
    var kind: String
    var title: String
    var step: String?
    var outcome: String
    /// The answers with whether they have rolled out: each step of the reveal goes at once.
    var answers: [String]
    @available(macOS 27.3, *)
    init(_ s: WorkAttributes.ContentState) { kind = s.kind; title = s.title; step = s.step; outcome = s.outcome.rawValue
        answers = (s.answers ?? []).map { "\($0.name)|\($0.value ?? "")|\($0.out)" } }
}
#else
/// Compiled with an SDK before macOS 27.3's: no Live Activities, and Active stays in the window's title bar.
@MainActor
final class WorkLiveActivity {
    static let shared = WorkLiveActivity()
    nonisolated static let enabledKey = "liveActivity.enabled"
    func start(model: AppModel) {}
    func endAtQuit() {}
}
#endif
