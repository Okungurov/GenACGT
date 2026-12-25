import AppKit
import GenACGTKit
import SwiftUI

/// The top of a session: its name, then one row of small, editable facts gathered from
/// the files (lab, sequencer, date, reference, coverage, size, …). Typing replaces what
/// the files say, and clearing the field brings it back.
struct SessionHeader: View {
    @Environment(AppModel.self) private var model
    let session: WGSSession

    @State private var notes = ""
    /// Facts hidden with right-click › Hide (read here so the row redraws when it changes).
    @AppStorage(HeaderFacts.storageKey) private var hiddenFacts = HeaderFacts.defaultHidden
    /// The facts in the order people dragged them into (header.order), new ones at the end.
    @AppStorage(HeaderFacts.orderKey) private var order = ""
    /// The fact a drag is over, and on which side the dragged one would land.
    @State private var dropMarker: (key: KitCard.Key, after: Bool)?
    @State private var widths: [KitCard.Key: CGFloat] = [:]

    private var orderedKeys: [KitCard.Key] { HeaderFacts.ordered(order) }


    @FocusState private var notesFocused: Bool

    /// Reference has no field of its own: its build shows beside Coverage (what the coverage was measured on).
    static let keys: [KitCard.Key] = [.testType, .person, .lab, .kitID, .instrument, .testDate, .coverage, .yCoverage, .sex, .size, .readLength, .flowcells, .material, .extraction, .libraryKit, .captureKit]
    /// How the lab made the kit: shown only when the lab's report says (a genome kit has none of these).
    static let methodKeys: Set<KitCard.Key> = [.material, .extraction, .libraryKit, .captureKit]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            // The facts wrap onto more lines as the window narrows, instead of running off its edge.
            // No spacing: each fact carries half the gap on either side, so a drop between two facts still lands.
            FlowLayout(lineSpacing: Space.sm, centersLines: true) {
                    let hidden = Set(hiddenFacts.split(separator: ",").map(String.init))
                    // Read once for every field: each card is a walk over the session's files, statistics, and results.
                    let found = model.foundCard(for: session)
                    let card = model.kitCard(for: session, found: found)
                    // A chip test has no reads: no sequencer, run date, or coverage to show.
                    let chip = model.workspace?.sessionID == session.id && (model.workspace?.isChipSession == true || model.workspace?.isBigYVCFSession == true)
                    let notForChips: Set<KitCard.Key> = [.instrument, .testDate, .coverage, .yCoverage, .readLength, .flowcells]
                    // A Big Y reads the Y alone: no genome coverage to measure or build (no Needs BAM), only Y coverage.
                    let bigY = card.isYTest
                    ForEach(orderedKeys.filter { !hidden.contains($0.rawValue) && !(chip && notForChips.contains($0)) && !(bigY && $0 == .coverage) && !(card.isCapture && ($0 == .coverage || $0 == .yCoverage)) && !(Self.methodKeys.contains($0) && card[$0] == nil) }, id: \.self) { key in
                        Group {
                            if key == .testType {
                                // What kind of test, as a badge (WGS, Chip, Big Y-700, Y cut; yellow for a mixed sample),
                                // like the Previous Kits rows: no label, the full name in its help.
                                VStack(spacing: 0) {
                                    TestKindBadge(card: card, large: true)
                                        .headerLabel(key, help: false, extra: AnyView(testChoices))
                                        .frame(maxHeight: .infinity)
                                    // Many people believe a Big Y beats a whole genome: said under its badge, plainly.
                                    if card[.testType]?.hasPrefix("Big Y") == true {
                                        Text("Not better than a genome")
                                            .font(.own(.caption2))
                                            .foregroundStyle(.secondary)
                                            .help("On the same person a Big Y reads about a fifth less of the Y, finds 7–10% fewer of the SNPs the tree uses (Big Y-500: about half), and leaves about a thousand sites unread where a genome leaves almost none. It reads deeper where it reads, which does not make up for that. docs/BIGY.md")
                                    }
                                }
                            } else if key == .flowcells {
                                ListFactField(session: session, key: key, card: card)
                            } else {
                                FactField(session: session, key: key, card: card, files: found)
                            }
                        }
                        .padding(.horizontal, Space.sm)
                        .contentShape(Rectangle())
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths[key] = $0 }
                        // A fact dragged by its label (see headerLabel) lands before this one when dropped on its left half
                        // or the gap before it, after it on the right half or the gap after it.
                        .onDrop(of: [.text], delegate: FactDrop(key: key, width: widths[key] ?? 0, marker: $dropMarker))
                        // Where it will land: a line on that side, like Finder's and the Dock's.
                        .overlay(alignment: dropMarker?.after == true ? .trailing : .leading) {
                            if dropMarker?.key == key { Capsule().fill(.tint).frame(width: 2) }
                        }
                    }
                    if !hidden.contains(HeaderFacts.notes) {
                    VStack(alignment: .center, spacing: 1) {
                        Text("Notes").font(.own(.caption2)).foregroundStyle(.secondary)
                            .contextMenu { HeaderFacts.menu(id: HeaderFacts.notes, title: "Notes") }
                        TextField("", text: $notes, prompt: Text("—"))
                            .textFieldStyle(.plain)
                            .font(.own(.caption))
                            .multilineTextAlignment(.center)
                            .frame(minWidth: 120, maxWidth: 260)
                            .focused($notesFocused)
                            .onSubmit(saveNotes)
                    }
                    .padding(.horizontal, Space.sm)
                    }
            }
        }
        .onAppear { notes = session.notes }
        .onChange(of: notesFocused) { _, focused in if !focused { saveNotes() } }
    }

    private func saveNotes() {
        if notes != session.notes { model.setNotes(session.id, to: notes) }
    }
}

/// The title bar of a session's window, beside the close, minimize, and zoom buttons: the session's name (click to
/// rename), the build the haplogroups were read on (once when it is the same for both), and the haplogroups as badges.
struct SessionTitle: View {
    @Environment(AppModel.self) private var model
    let session: WGSSession
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Space.sm) {
            // Above: the reference the haplogroups were read on; under it the test (WGS, Chip, Big Y, Y cut).
            let card = model.foundCard(for: session)
            // Small, so the two fit the toolbar's height (a large badge pushed the title's items into the » menu).
            VStack(alignment: .center, spacing: 0) {
                if let build = card[.haploBuild].flatMap(ReferenceBuild.init(text:)) {
                    BuildTag(build: build, context: "The haplogroups were read on \(build.short)")
                }
                TestKindBadge(card: card)
            }
            TextField("Session name", text: $name)
                .textFieldStyle(.plain)
                .font(.strong(.body))
                .focused($focused)
                .onSubmit(save)
                .help("Click to rename. Named after the kit until you change it")
                .fixedSize()
            // A woman has no Y: no Y badge. The card read above serves every line here (each read is a pass over the files'
            // results: eight of them per drawing were a fifth of the main thread's work at launch, 16 December 2026).
            let hasY = !card.isFemale
            let builds = Set(([hasY ? .yHaplogroup : nil, .mtHaplogroup] as [KitCard.Key?]).compactMap { $0 }
                .compactMap { HaploField.build(of: $0, session: session, model: model, card: card)?.caption })
            // One build for both: it is shown above the name (the reference), so the haplogroups leave it out.
            let shared = builds.count == 1
                ? HaploField.build(of: .mtHaplogroup, session: session, model: model, card: card)
                    ?? HaploField.build(of: .yHaplogroup, session: session, model: model, card: card)
                : nil
            ForEach([KitCard.Key.yHaplogroup, .mtHaplogroup], id: \.self) { key in
                if let reason = NoHaplogroup.reason(key, card) { NoHaplogroup(key: key, reason: reason) }
                else { HaploField(session: session, key: key, showsBuild: shared == nil, card: card) }
            }
        }
        .padding(.horizontal, Space.sm)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { model.titleBarTitleWidth = $0 }
        .onAppear { name = session.name }
        .onChange(of: session.name) { _, new in if !focused { name = new } }
        .onChange(of: focused) { _, now in if !now { save() } }
    }

    private func save() {
        let clean = SessionNaming.clean(name)
        // The session may be gone (a blank one dropped as another opened): nothing to save.
        if clean != session.name, model.sessions.contains(where: { $0.id == session.id }) { model.rename(session.id, to: clean, byHand: true) }
        name = clean
    }
}

/// The open session's state in the title bar: green Active when it is idle; red with a progress ring, what is going on,
/// how far, and how long is left while GenACGT works (a run, an MD5 check, Full Statistics, a haplogroup search).
struct ActiveBadge: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // A click opens Window › Activity: every tool at work, its command, how far it is.
        Button { openWindow(id: ActivityWindow.id) } label: { badge }
            .buttonStyle(.plain)
    }

    /// The widest the busy badge gets, the narrowest (the idle badge's room: ring and percentage), and the width from
    /// which it says what goes on, not only how far.
    static let widest: CGFloat = 440, narrowest: CGFloat = 76, fullFrom: CGFloat = 152
    /// The title bar's room left of the session title, the window buttons, and + (with the toolbar's spacing).
    static let reserved: CGFloat = 208
    /// The narrowest with a run's kit ID: ring, kit ID and build on one line, and the time left.
    static let narrowestWithKit: CGFloat = 190

    /// A width that fits: a busy badge wider than the room sends Active and + into the overflow menu (»), and
    /// they stay there after the work ends (a 993-pt window with a long name and two haplogroups lost all three).
    /// kit: a run's kit ID needs room beside the ring however narrow the title bar.
    private func busyWidth(kit: Bool) -> CGFloat {
        let narrowest = kit ? Self.narrowestWithKit : Self.narrowest
        guard model.windowWidth > 0 else { return narrowest }
        let room = model.windowWidth - model.titleBarTitleWidth - Self.reserved
        return min(Self.widest, max(narrowest, room.rounded(.down)))
    }

    /// Ticks once a second only while something works (the time left moves); at rest it is drawn once (15 December
    /// 2026: the idle badge redrawn every second was most of the app's processor time at rest).
    private var badge: some View {
        TimelineView(model.activity(at: .now) == nil ? AnyTimelineSchedule.never : AnyTimelineSchedule.everySecond) { context in
            if let activity = model.activity(at: context.date) {
                let width = busyWidth(kit: activity.kit != nil)
                BusyBadge(activity: activity, width: width)
            } else {
                Label("Active", systemImage: "circle.fill")
                    // In the title bar a Label would show its icon only.
                    .labelStyle(.titleAndIcon)
                    .font(.own(.caption))
                    .imageScale(.small)
                    .foregroundStyle(.green)
                    .padding(.horizontal, Space.sm)
                    .padding(.vertical, Space.xs)
                    .background(Capsule().fill(.green.opacity(0.15)))
                    .fixedSize()
                    .help("The open session. Kits loaded before are in Previous Kits at the bottom.\nClick to see the tools that ran (Option-Command-A)")
            }
        }
    }
}

/// Active while work goes on: the ring, the run's build and kit, and what goes on, in the work's colour. Its own view so
/// snapshots draw it with a made-up run (active-badge.png): the title bar shows it only while a run goes.
struct BusyBadge: View {
    let activity: Activity
    let width: CGFloat

    var body: some View {
        let compact = width < ActiveBadge.fullFrom + (activity.kit != nil ? 130 : 0)
        // A build or export goes in its build's colour (its letter of ACGT: T2T T, GRCh38 G, GRCh37 C); other work red.
        let busy = (activity.reference ?? activity.genome?.assembly.flatMap(ReferenceBuild.init(text:)))?.color ?? Color.red
        HStack(spacing: Space.xs) {
            Group {
                if let fraction = activity.fraction {
                    ProgressView(value: min(max(fraction, 0), 1)).progressViewStyle(.circular)
                } else {
                    ProgressView().progressViewStyle(.circular)
                }
            }
            .controlSize(.mini)
            .tint(busy)
            // The run's kit and its reference (also when the badge is narrow).
            if activity.kit != nil || activity.reference != nil {
                // One line: two, kit over build, did not fit the title bar's height and touched the capsule's
                // edges; a smaller font on them was not taken in the toolbar (15 December 2026).
                HStack(spacing: Space.xs) {
                    // The build first, as Source and Previous Kits lead a file with its build.
                    if let reference = activity.reference { BuildTag(build: reference).fixedSize() }
                    if let kit = activity.kit { Text(verbatim: kit).font(.own(.callout)).lineLimit(1).fixedSize() }
                }
            }
            if compact {
                // Little room: the time left, else how far, else what kind of work.
                Text(activity.short ?? activity.fraction.map { "\(Int((min(max($0, 0), 1) * 100).rounded()))%" } ?? activity.kind)
                    .font(.own(.callout)).monospacedDigit().lineLimit(1)
            } else {
                Text(activity.kind).font(.own(.callout))
                Text(activity.line).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
        }
        // A size up from the caption it was: the time left is read across the room.
        .font(.own(.callout))
        .foregroundStyle(busy)
        .padding(.horizontal, Space.sm)
        .padding(.vertical, Space.xs)
        .frame(width: width, alignment: .leading)
        .background(Capsule().fill(busy.opacity(0.12)))
        .help(activity.tooltip)
        .accessibilityLabel([activity.kit, "\(activity.kind): \(activity.line)"].compactMap { $0 }.joined(separator: ", "))
    }
}

/// A badge's clock: once a second while work goes on, else none.
enum AnyTimelineSchedule: TimelineSchedule {
    case never, everySecond
    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        switch self {
        case .never: var first = true; return AnyIterator { defer { first = false }; return first ? startDate : nil }
        case .everySecond: var next = startDate; return AnyIterator { defer { next += 1 }; return next }
        }
    }
}

/// Coverage without an aligned whole genome: yellow "Needs a build"; click to build one, with this Mac's time for each.
private struct NeedsBAMField: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .center, spacing: 1) {
            Label(KitCard.Key.coverage.title, systemImage: "exclamationmark.triangle.fill")
                .warning(.caption2)
                .imageScale(.small)
                .headerLabel(.coverage)
            Menu {
                // GRCh38 first: health reads it, and the microarray files are read from it through the liftover (they keep GRCh37
                // positions, as GEDmatch asks). T2T the whole genome on the newest reference; the haplogroup data its own chain.
                Section("Build a whole genome") {
                    Button(title("GRCh38 · minibwa", .grch38) + " · for health and microarray files") { model.buildWholeGenome(.grch38) }
                    Button(title("T2T · \(model.engine(for: .t2t).title)", .t2t) + " · the whole genome on the newest reference") { model.buildWholeGenome(.t2t) }
                }
                Section("Haplogroup Data") {
                    Button("Y and MT on T2T · for YFull and sites like it") { model.startYFullFromMenu() }
                }
            } label: {
                Text("Needs a build?")
                    .font(.own(.caption))
                    .foregroundStyle(.secondary)
                    .underline(pattern: .dot)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(model.runs.isBusy)
            .help("Coverage needs the reads aligned to a whole genome: the files here are FASTQ or a cut (Y and MT). Click to build one. GRCh38 serves health reports and the microarray files (23andMe, GEDmatch: they keep GRCh37 positions); T2T is the most complete reference; haplogroup data is its own Y and MT file on T2T. Times are this Mac’s, from its earlier runs when there are any.")
        }
        .frame(minWidth: 48, alignment: .center)
    }

    private func title(_ text: String, _ target: AppModel.BuildTarget) -> String {
        model.wholeGenomeTime(target).map { "\(text) · \($0)" } ?? text
    }
}

/// Facts people hide from the header (right-click › Hide), kept for every session.
enum HeaderFacts {
    static let storageKey = "header.hiddenFacts"
    /// Hidden until shown: flow cells, read length, and notes (they make the row long and are rarely needed).
    static let defaultHidden = "flowcells,notes,readLength,runs,q30"

    /// Facts added later start hidden, once: the sequencing runs and Q30 (16 November 2026) would otherwise lengthen the
    /// row of everyone who had chosen what to hide before they existed.
    private static let addedHidden: [(flag: String, keys: [String])] = [("header.hiddenFacts.runsAndQ30", ["runs", "q30"])]

    static var hidden: Set<String> {
        var hidden = Set((UserDefaults.standard.string(forKey: storageKey) ?? defaultHidden).split(separator: ",").map(String.init))
        for (flag, keys) in addedHidden where !UserDefaults.standard.bool(forKey: flag) {
            hidden.formUnion(keys)
            if !Store.isOverridden {
                UserDefaults.standard.set(hidden.sorted().joined(separator: ","), forKey: storageKey)
                UserDefaults.standard.set(true, forKey: flag)
            }
        }
        return hidden
    }

    static let orderKey = "header.order"

    /// The header's facts in the saved order, new ones at the end.
    static func ordered(_ saved: String? = nil) -> [KitCard.Key] {
        let text = saved ?? UserDefaults.standard.string(forKey: orderKey) ?? ""
        let keys = SessionHeader.keys
        let list = text.split(separator: ",").compactMap { KitCard.Key(rawValue: String($0)) }.filter(keys.contains)
        // Keys added since the order was saved: Test (a chip's kind) leads, the rest follow.
        let new = keys.filter { !list.contains($0) }
        return new.filter { $0 == .testType } + list + new.filter { $0 != .testType }
    }

    static func save(_ keys: [KitCard.Key]) {
        UserDefaults.standard.set(keys.map(\.rawValue).joined(separator: ","), forKey: orderKey)
    }

    /// The fact being dragged by its label, set when the drag starts.
    @MainActor static var dragging: KitCard.Key?

    /// Puts `moved` just before `target`, or just after it.
    static func move(_ moved: KitCard.Key, before target: KitCard.Key, after: Bool = false) {
        guard moved != target else { return }
        var keys = ordered()
        keys.removeAll { $0 == moved }
        let at = keys.firstIndex(of: target).map { after ? $0 + 1 : $0 } ?? keys.endIndex
        keys.insert(moved, at: at)
        save(keys)
    }

    /// One place left (-1) or right (+1) among the visible facts.
    static func shift(_ key: KitCard.Key, by step: Int) {
        var keys = ordered()
        let visible = keys.filter { !hidden.contains($0.rawValue) }
        guard let at = visible.firstIndex(of: key), visible.indices.contains(at + step) else { return }
        let neighbour = visible[at + step]
        guard let a = keys.firstIndex(of: key), let b = keys.firstIndex(of: neighbour) else { return }
        keys.swapAt(a, b)
        save(keys)
    }

    /// Notes is not a kit fact; it hides by this name.
    static let notes = "notes"

    /// id: a KitCard.Key's raw value, or `notes`. nil with hide false: show everything again.
    static func setHidden(_ id: String?, _ hide: Bool) {
        var set = hidden
        if let id { if hide { set.insert(id) } else { set.remove(id) } } else { set = [] }
        UserDefaults.standard.set(set.sorted().joined(separator: ","), forKey: storageKey)
    }

    @ViewBuilder
    static func menu(for key: KitCard.Key) -> some View {
        let visible = ordered().filter { !hidden.contains($0.rawValue) }
        Button("Move Left") { withAnimation(.snappy) { shift(key, by: -1) } }.disabled(visible.first == key)
        Button("Move Right") { withAnimation(.snappy) { shift(key, by: 1) } }.disabled(visible.last == key)
        Divider()
        menu(id: key.rawValue, title: key.headerTitle)
    }

    @ViewBuilder
    static func menu(id: String, title: String) -> some View {
        Button("Hide \(title)") { setHidden(id, true) }
        if !hidden.isEmpty {
            Button("Show Hidden Facts (\(hidden.count))") { setHidden(nil, false) }
        }
        if !(UserDefaults.standard.string(forKey: orderKey) ?? "").isEmpty {
            Button("Reset Order") { UserDefaults.standard.removeObject(forKey: orderKey) }
        }
    }
}

/// A fact that is a list (flow cells): the first item and how many more; hover for all, click to open the whole list in place.
private struct ListFactField: View {
    let session: WGSSession
    let key: KitCard.Key
    let card: KitCard
    @State private var isOpen = false

    var body: some View {
        let value = session.overrides[key.rawValue] ?? card[key]
        let items = (value ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        VStack(alignment: .center, spacing: 1) {
            Text(key.headerTitle).font(.own(.caption2)).foregroundStyle(.secondary)
                .headerLabel(key)
            if items.count > 1 {
                Button { withAnimation(.snappy) { isOpen.toggle() } } label: {
                    if isOpen {
                        VStack(spacing: 0) { ForEach(items, id: \.self) { Text($0) } }
                    } else {
                        HStack(spacing: Space.xs) {
                            Text(items[0])
                            Text("+\(items.count - 1)").foregroundStyle(.tertiary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .font(.own(.caption))
                .foregroundStyle(.secondary)
                .help((isOpen ? "Click to close the list.\n\n" : "Click to show every \(key.title.lowercased()).\n\n") + items.joined(separator: "\n"))
                .contextMenu {
                    Button("Copy \(key.title)") { HeaderCopy.copy(items.joined(separator: ", ")) }
                    HeaderFacts.menu(for: key)
                }
            } else {
                Text(items.first ?? "—").font(.own(.caption)).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .frame(minWidth: 48, alignment: .center)
    }
}

enum HeaderCopy {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// The reference a kit's coverage was measured on ("GRCh38 · GCA_000001405.15_GRCh38_no_alt_analysis_set.fna"): its build in its
/// colour beside the value; the file and what the build is in the help, and in a popover on a click, where they can be copied.
private struct MeasuredOnTag: View {
    let reference: String
    @State private var shown = false

    var body: some View {
        let build = ReferenceBuild(text: reference)
        let words = "Coverage was measured on a file aligned to \(reference)."
        Button { shown.toggle() } label: {
            if let build {
                BuildTag(build: build, context: words)
            } else {
                Image(systemName: "info.circle").font(.system(size: 9)).foregroundStyle(.tertiary).frame(width: 12, height: 12).help(words)
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        // No taller than the value's line, so the label stays level with the other facts'.
        .padding(.vertical, -2)  // grid: ok takes back the tag's own height
        .accessibilityLabel(words)
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(words).font(.own(.callout))
                if let build { Text(build.detail).font(.own(.callout)).foregroundStyle(.secondary) }
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 300, alignment: .leading)
            .padding(Space.md)
        }
    }
}

/// One small fact: label above, value below. Typed or from the files, it looks the same; the tooltip says which.
private struct FactField: View {
    @Environment(AppModel.self) private var model
    let session: WGSSession
    let key: KitCard.Key
    /// The session's card, and what its files say: read once by the header.
    let card: KitCard
    let files: KitCard

    @State private var text = ""
    @FocusState private var focused: Bool
    /// Typed into since it took focus: only then does leaving the field save.
    @State private var edited = false

    private var typed: String? {
        switch key {
        case .lab: session.lab
        case .kitID: session.kitID
        default: session.overrides[key.rawValue]
        }
    }

    private var found: KitCard.Fact? { files.facts.first { $0.key == key } }

    /// No coverage from the files (a Y and MT cut, or FASTQ GenACGT could not count): a whole-genome BAM is needed.
    private var needsBAM: Bool {
        key == .coverage && typed == nil && found == nil && model.workspace?.sessionID == session.id && !(model.workspace?.isLoading ?? true)
            // No files to build from, or reads still in their ZIP (unpacked, they may give coverage themselves).
            && model.workspace?.inputs.isEmpty == false
    }

    var body: some View {
        if needsBAM {
            NeedsBAMField()
        } else if key == .coverage, let reference = card[.reference] {
            field(measuredOn: reference)
        } else {
            field()
        }
    }

    /// `measuredOn`: the reference a coverage was measured on, its build beside the value (`MeasuredOnTag`). It was a third
    /// line, which ran out of the header's row (the person, 23 December 2026).
    private func field(measuredOn reference: String? = nil) -> some View {
        VStack(alignment: .center, spacing: 1) {
            Text(key.headerTitle).font(.own(.caption2)).foregroundStyle(.secondary)
                .headerLabel(key)
            // The value is the field's text (not a placeholder), so it selects and copies like any text.
            // Typing something else than the files say makes it yours.
            HStack(spacing: 2) {
                // The build leads the value, as in Previous Kits ("38 31.2x").
                if let reference { MeasuredOnTag(reference: reference) }
                TextField("", text: $text, prompt: Text("—"))
                    .textFieldStyle(.plain)
                    .font(.own(.caption))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize()
                    .frame(minWidth: key == .lab ? 32 : reference == nil ? 48 : 0, alignment: .center)
                    .focused($focused)
                    .onSubmit(save)
                // The lab the files don't name: every lab GenACGT knows, to pick; any other is typed in the field.
                if key == .lab {
                    Menu {
                        labChoices
                    } label: {
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                            .frame(width: 12, height: 12).contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Choose the lab from those GenACGT knows, or type another in the field")
                    .accessibilityLabel("Choose Lab")
                }
            }
        }
        .help(help)
        .contextMenu {
            if key == .lab { Menu("Set Lab") { labChoices } }
            // What the field shows, typed or from the files, copied from here too.
            let shown = typed ?? found?.value
            Button("Copy \(key.title)") { HeaderCopy.copy(shown ?? "") }.disabled(shown == nil)
            HeaderFacts.menu(for: key)
            Button("Copy All Facts") { HeaderCopy.copy(card.sorted.filter { ![.yChip, .mtChip].contains($0.key) }.map { "\($0.key.title): \($0.value)" }.joined(separator: "\n")) }
        }
        .onAppear { text = shown }
        .onChange(of: typed) { if !focused { text = shown } }
        .onChange(of: found?.value) { if !focused { text = shown } }
        .onChange(of: text) { if focused { edited = true } }
        .onChange(of: focused) { _, now in if !now { save() } }
    }

    /// The known labs, the one in use ticked; and back to what the files say.
    @ViewBuilder
    private var labChoices: some View {
        let current = typed ?? found?.value
        ForEach(KitCard.knownLabs, id: \.self) { lab in
            Toggle(lab, isOn: Binding(get: { current == lab }, set: { if $0 { choose(lab) } }))
        }
        Divider()
        Button(found.map { "From the Files: \(said($0.value))" } ?? "Not Known") { choose(nil) }
            .disabled(typed == nil)
        // The files did not name the lab: what they do say, to send to GenACGT's author for a rule (the person's choice).
        if found == nil, let workspace = model.workspace, workspace.sessionID == session.id, !workspace.inputs.isEmpty {
            Divider()
            Button("Copy What the Files Say…") {
                HeaderCopy.copy(KitCard.labClues(files: workspace.inputs.flatMap(\.files).map(\.lastPathComponent), bam: workspace.labBAM?.forensics,
                                                 fastq: workspace.fastqInputs.compactMap(workspace.fastqForensics), typedLab: typed))
            }
        }
    }

    private func choose(_ lab: String?) {
        let new = lab == found?.value ? nil : lab
        if new != typed { model.setFact(.lab, new, for: session.id) }
        text = new ?? found?.value ?? ""
        edited = false
    }

    /// Typed, else what the files say.
    private var shown: String { typed ?? found?.value ?? "" }

    private var help: String {
        var lines: [String] = []
        if let found { lines.append("From the files: \(found.value) (\(found.source))") }
        if typed != nil { lines.append("Typed by you. Clear the field to use the files’ value.") }
        if key == .lab || key == .kitID { lines.append("Changing it renames every file of the session.") }
        if key == .person { lines.append("Whose kit: a nickname or initials. It stays in GenACGT on this Mac and is not written into the files.") }
        return lines.isEmpty ? "Type a value" : lines.joined(separator: "\n")
    }

    /// Empty, or the files' own value: back to the files. Anything else is kept as typed.
    private func save() {
        guard edited else { return }
        edited = false
        let value = text.trimmingCharacters(in: .whitespaces)
        let new: String? = value.isEmpty || value == found?.value ? nil : value
        if new != typed { model.setFact(key, new, for: session.id) }
        text = new ?? found?.value ?? ""
    }
}

/// Drops of a header fact onto another: the left half (and the gap before) puts it before, the right half after.
private struct FactDrop: DropDelegate {
    let key: KitCard.Key
    let width: CGFloat
    @Binding var marker: (key: KitCard.Key, after: Bool)?

    private func after(_ info: DropInfo) -> Bool { info.location.x > width / 2 }

    func validateDrop(info: DropInfo) -> Bool { HeaderFacts.dragging != nil }

    func dropEntered(info: DropInfo) { marker = (key, after(info)) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let side = after(info)
        if marker?.key != key || marker?.after != side { marker = (key, side) }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { if marker?.key == key { marker = nil } }

    func performDrop(info: DropInfo) -> Bool {
        defer { marker = nil; HeaderFacts.dragging = nil }
        guard let moved = HeaderFacts.dragging else { return false }
        withAnimation(.snappy) { HeaderFacts.move(moved, before: key, after: after(info)) }
        return true
    }
}

extension View {
    /// A fact's label in the header: drag it onto another fact to move it there; right-click to move, hide, or reset.
    /// help: false keeps the view's own help (the test badge's).
    @ViewBuilder
    func headerLabel(_ key: KitCard.Key, help: Bool = true, extra: AnyView? = nil) -> some View {
        let label = self
            .contentShape(Rectangle())
            .onDrag {
                HeaderFacts.dragging = key
                return NSItemProvider(object: key.rawValue as NSString)
            } preview: {
                Text(Palette.bases(in: key.headerTitle)).font(.own(.caption)).padding(Space.xs)
                    .background(RoundedRectangle(cornerRadius: 4).fill(.background))
            }
            .contextMenu {
                if let extra { extra }
                HeaderFacts.menu(for: key)
            }
        if help { label.help("Drag to move \(said(key.headerTitle)); right-click to move or hide it") } else { label }
    }
}

extension KitCard.Key {
    /// The header's short labels: the haplogroups say just Y and mtDNA (their values say the rest).
    var headerTitle: String {
        switch self {
        case .yHaplogroup: "Y"
        case .mtHaplogroup: "mtDNA"
        default: title
        }
    }
}


/// Lays views out left to right and starts a new line when the next one would not fit: the header's facts in a
/// window of any width.
struct FlowLayout: Layout {
    var lineSpacing: CGFloat = 0
    /// Between two views on a line.
    var spacing: CGFloat = 0
    /// Views of different heights on a line: centred (the header), or along the top (cards).
    var alignsTop = false
    /// Each line centred in the width (the header's facts in the middle of the window), else from the leading edge.
    var centersLines = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, rows.count - 1))
        // Centred lines take the whole width offered, so the middle is the window's.
        if centersLines, let offered = proposal.width, offered.isFinite { return CGSize(width: offered, height: height) }
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = centersLines ? bounds.minX + max(0, (bounds.width - row.width) / 2) : bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                // Centred on the line: a badge next to a taller button.
                subviews[index].place(at: CGPoint(x: x, y: alignsTop ? y : y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let gap = rows[rows.count - 1].items.isEmpty ? 0 : spacing
            if rows[rows.count - 1].width + gap + size.width > width, !rows[rows.count - 1].items.isEmpty { rows.append(Row()) }
            rows[rows.count - 1].width += rows[rows.count - 1].items.isEmpty ? size.width : spacing + size.width
            rows[rows.count - 1].items.append(index)
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}


extension SessionHeader {
    /// Set Test (right-click on the badge): what the files say is not always right (a capture reads like a thin genome), so the
    /// person can name the test; the typed value stands until it is cleared.
    @ViewBuilder
    var testChoices: some View {
        let typed = session.overrides[KitCard.Key.testType.rawValue]
        Menu("Set Test") {
            ForEach(["Whole genome", KitCard.captureTest, "\(KitCard.captureTest) · 1240K"], id: \.self) { test in
                Toggle(test, isOn: Binding(get: { typed == test }, set: { if $0 { model.setFact(.testType, test, for: session.id) } }))
            }
            Divider()
            Button("From the Files") { model.setFact(.testType, nil, for: session.id) }.disabled(typed == nil)
        }
    }
}
