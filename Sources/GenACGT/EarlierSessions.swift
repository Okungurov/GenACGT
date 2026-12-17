import AppKit
import GenACGTKit
import SwiftUI

/// Every session but the open one, closed, at the bottom of the page: one row of the main
/// facts each. Click a row to open that session; the open one then closes into this list.
struct EarlierSessions: View {
    @Environment(AppModel.self) private var model
    /// The open session, left out of the list.
    let current: UUID?

    private var earlier: [WGSSession] {
        model.sessions.filter { $0.id != current }
    }

    var body: some View {
        if !earlier.isEmpty {
            Form {
                Section {
                    ForEach(earlier) { session in
                        EarlierSessionRow(session: session)
                    }
                } header: {
                    Text(current == nil ? "Kits" : "Previous Kits")
                } footer: {
                    Text("Click a session to open it. The open session closes into this list.")
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fitsContent(max: 100_000)
        }
    }
}

private struct EarlierSessionRow: View {
    @Environment(AppModel.self) private var model
    let session: WGSSession

    var body: some View {
        let card = model.kitCard(for: session)
        HStack(spacing: Space.md) {
            status(card).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.sm) {
                    Text(session.name).font(.body.weight(.semibold)).lineLimit(1)
                    Text(session.createdAt.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(facts(card)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: Space.sm)
            Text(model.sessionSummaries[session.id] ?? (session.hasRequiredFolders ? "Ready to run" : "Folders missing"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selection = .session(session.id) }
        .contextMenu {
            Button("Open Session") { model.selection = .session(session.id) }
            Divider()
            Button("Delete Session…", role: .destructive) { model.requestDelete(session.id) }
        }
        .help(session.notes.isEmpty ? "Open \(session.name)" : "\(session.name): \(session.notes)")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.selection = .session(session.id) }
    }

    /// The test, from the card the row read already (a second read was a second kit card for every row drawn).
    @ViewBuilder
    private func status(_ card: KitCard) -> some View {
        if model.runs.isRunning(session: session.id) {
            ProgressView().controlSize(.small)
        } else {
            TestKindBadge(card: card)
        }
    }

    /// "Nebula · NG00000001 · T2T-CHM13 · 30.1x · Y 15.1x · E-V13>E-Y328283 · N1a1a1a1"
    private func facts(_ card: KitCard) -> String {
        let parts = SessionFacts.texts(card: card, name: session.name)
        return parts.isEmpty ? "No kit facts yet" : parts.joined(separator: " · ")
    }
}

/// Previous kits (every session but the open one) along the bottom of the window, the full width, above the hardware bar.
/// Closed it is one line; open, every earlier session is a row, and each row opens in place
/// (folders, files, last run) so you can look something up without leaving the open session.
struct EarlierSessionsDrawer: View {
    @Environment(AppModel.self) private var model
    @AppStorage("earlierSessions.open") private var storedOpen = false
    /// APP_SNAPSHOT_DRAWER=1: snapshots show the drawer open.
    private static let snapshotOpen = ProcessInfo.processInfo.environment["APP_SNAPSHOT_DRAWER"] != nil

    private var isOpen: Bool {
        get { storedOpen || Self.snapshotOpen }
        nonmutating set { storedOpen = newValue }
    }

    /// Every kit but the open one; the kit a run is going for is pinned apart, at the very bottom (`pinned`).
    private var earlier: [WGSSession] { model.sessions.filter { $0.id != model.selectedSessionID } }
    /// The kit a run is going for: its row stays at the bottom of the drawer, below the scrolled list, open or closed
    /// (16 December 2026, the person's rule: first in the list scrolled out of sight).
    private var pinned: [WGSSession] { earlier.filter(isActive) }
    /// A run is going for this kit (it is not the open one).
    private func isActive(_ session: WGSSession) -> Bool {
        model.runs.isRunning(session: session.id) || (Store.isOverridden && Self.snapshotRunKit == session.name)
    }
    /// Snapshots: the kit named in APP_SNAPSHOT_RUNKIT drawn as the kit a run is going for (a test store only).
    private static let snapshotRunKit = ProcessInfo.processInfo.environment["APP_SNAPSHOT_RUNKIT"]
    /// How tall the list may grow (dragged by the strip above it): one kit's row at least, and as tall as the person
    /// pulls it; with fewer rows than that it is as tall as its rows.
    @AppStorage("earlierSessions.height") fileprivate var listHeight = 280.0
    @State fileprivate var dragStart: Double?
    fileprivate static let rowHeight = 40.0, tallest = 900.0
    /// The table's column widths, shared by its header and every row.
    @State private var columns = DrawerColumns()

    var body: some View {
        if !earlier.isEmpty {
            VStack(spacing: 0) {
                if isOpen { resizeStrip }
                Button {
                    withAnimation(.snappy) { isOpen.toggle() }
                } label: {
                    HStack(spacing: Space.sm) {
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                            .foregroundStyle(.secondary)
                        Text("Previous Kits").font(.callout.weight(.semibold))
                        Text("\(earlier.count)").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        if !isOpen {
                            Text(earlier.filter { !isActive($0) }.prefix(3).map(\.name).joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.vertical, Space.sm)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isOpen ? "Close the previous kits (Option-Command-E)" : "Show the kits loaded before, each in its own session (Option-Command-E)")
                .accessibilityLabel("Previous Kits, \(earlier.count)")
                .accessibilityValue(isOpen ? "open" : "closed")

                // Closed, the kit a run is going for still shows its row: work in a kit out of sight reads as nothing happening.
                if !isOpen, !pinned.isEmpty {
                    Divider()
                    DrawerHeader(columns: columns)
                    ForEach(pinned) { session in
                        DrawerRow(session: session, columns: columns)
                    }
                }
                if isOpen {
                    Divider()
                    DrawerHeader(columns: columns)
                    // A plain VStack: a LazyVStack whose row unfolds (its files) placed the rows wrongly, drawn under
                    // the column titles. Clipped, so nothing scrolled shows over the titles.
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(earlier.filter { !isActive($0) }) { session in
                                DrawerRow(session: session, columns: columns)
                                    .snapRow()
                            }
                        }
                        .snapsRows()
                    }
                    .frame(maxHeight: min(max(listHeight, Self.rowHeight), Self.tallest))
                    .fixedSize(horizontal: false, vertical: true)
                    .clipped()
                    // Pinned under the list, never scrolled away: the kit a run is going for.
                    if !pinned.isEmpty {
                        Divider()
                        ForEach(pinned) { session in
                            DrawerRow(session: session, columns: columns)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .background(.background.secondary)
            .onChange(of: earlier.map(\.id), initial: true) { _, ids in
                columns.keep(rows: Set(ids.map(\.uuidString) + ["header"]))
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleEarlierSessions)) { _ in
                withAnimation(.snappy) { isOpen.toggle() }
            }
        }
    }
}

extension EarlierSessionsDrawer {
    /// A strip on the drawer's top edge: drag it up to show more kits, down to show fewer (one at least). A double
    /// click puts the height back.
    fileprivate var resizeStrip: some View {
        Rectangle()
            .fill(.clear)
            .frame(height: Space.sm)
            .overlay(alignment: .center) { Capsule().fill(.tertiary).frame(width: 36, height: Space.xs) }
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStart == nil { dragStart = listHeight }
                    listHeight = min(max((dragStart ?? listHeight) - value.translation.height, Self.rowHeight), Self.tallest)
                }
                .onEnded { _ in dragStart = nil })
            .onTapGesture(count: 2) { listHeight = 280 }
            .help("Drag to show more or fewer previous kits; double-click for the usual height")
            .accessibilityLabel("Previous Kits height")
            .accessibilityAdjustableAction { direction in
                listHeight = min(max(listHeight + (direction == .increment ? Self.rowHeight : -Self.rowHeight), Self.rowHeight), Self.tallest)
            }
    }
}

/// The Previous Kits table's columns, in this order on every row.
enum DrawerColumn: String, CaseIterable {
    case test, name, person, lab, kitID, from, readOn, y, mt, coverage, yCoverage, health

    /// Test and the kit's name always show: the row is about them.
    var canHide: Bool { self != .test && self != .name }

    static let hiddenKey = "earlierSessions.hiddenColumns"

    static func hidden(_ stored: String) -> Set<DrawerColumn> {
        Set(stored.split(separator: ",").compactMap { DrawerColumn(rawValue: String($0)) })
    }

    static func setHidden(_ column: DrawerColumn?, _ hide: Bool) {
        var set = hidden(UserDefaults.standard.string(forKey: hiddenKey) ?? "")
        if let column { if hide { set.insert(column) } else { set.remove(column) } } else { set.removeAll() }
        UserDefaults.standard.set(allCases.filter(set.contains).map(\.rawValue).joined(separator: ","), forKey: hiddenKey)
    }

    /// Right-click on a column's title, or on a row: hide it, bring back the hidden ones, or the first order again.
    @ViewBuilder
    static func menu(for column: DrawerColumn?, hidden: Set<DrawerColumn>) -> some View {
        if let column, column.canHide { Button("Hide \(column.title)") { setHidden(column, true) } }
        if !hidden.isEmpty {
            Button("Show Hidden Columns (\(hidden.count))") { setHidden(nil, false) }
        }
        if !(UserDefaults.standard.string(forKey: orderKey) ?? "").isEmpty {
            Button("Reset Order") { UserDefaults.standard.removeObject(forKey: orderKey) }
        }
    }

    /// The order people dragged the columns into (like the open session's header facts), new ones at their place.
    static let orderKey = "earlierSessions.columnOrder"

    static func ordered(_ stored: String) -> [DrawerColumn] {
        let saved = stored.split(separator: ",").compactMap { DrawerColumn(rawValue: String($0)) }
        guard !saved.isEmpty else { return allCases }
        var order = saved
        // Columns added since the order was saved: after the column before them in the first order.
        for (i, column) in allCases.enumerated() where !order.contains(column) {
            let after = allCases[..<i].last { order.contains($0) }
            order.insert(column, at: after.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        }
        return order
    }

    /// A column dropped on another's title: before it on its left half, after it on its right half.
    static func move(_ column: DrawerColumn, to target: DrawerColumn, after: Bool) {
        guard column != target else { return }
        var order = ordered(UserDefaults.standard.string(forKey: orderKey) ?? "")
        order.removeAll { $0 == column }
        guard let at = order.firstIndex(of: target) else { return }
        order.insert(column, at: after ? at + 1 : at)
        UserDefaults.standard.set(order.map(\.rawValue).joined(separator: ","), forKey: orderKey)
    }

    var title: String {
        switch self {
        case .test: "Test"
        case .name: "Kit"
        case .person: "Person"
        case .lab: "Lab"
        case .kitID: "Kit ID"
        case .from: "From"
        case .readOn: "Read on"
        case .y: "Y"
        case .mt: "mtDNA"
        case .coverage: "Coverage"
        case .yCoverage: "Y cov."
        case .health: "Quality"
        }
    }
}

/// Each column as wide as its widest cell (or its title), so the values line up like a table's, with no lines. Every
/// cell's own width is kept by the row it is in: a cell that changed (a kit ID shortened from MyHeritage's long sample
/// name) no longer holds its column wide, and a kit that left the list (opened, deleted) gives its widths up (`keep`).
/// A row scrolled away keeps its widths: the lazy list makes and drops copies of rows still on screen, and a copy's
/// going had taken its row's widths with it, so the columns shrank under the cells and their text ran over each other.
@Observable
final class DrawerColumns {
    private(set) var widths: [DrawerColumn: CGFloat] = [:]
    @ObservationIgnored private var cells: [DrawerColumn: [String: CGFloat]] = [:]

    func report(_ column: DrawerColumn, row: String, _ width: CGFloat?) {
        cells[column, default: [:]][row] = width
        let widest = cells[column]?.values.max()
        if let widest, abs(widest - (widths[column] ?? 0)) > 0.5 { widths[column] = widest } else if widest == nil { widths[column] = nil }
    }

    /// Only these rows (the kits listed now, and the header) hold the columns wide.
    func keep(rows: Set<String>) {
        for column in Array(cells.keys) {
            let gone = cells[column, default: [:]].keys.filter { !rows.contains($0) }
            for row in gone { report(column, row: row, nil) }
        }
    }
}

extension View {
    /// A cell of the Previous Kits table: its own width reported for its row, then the column's width; the title's
    /// centred over its column.
    func drawerCell(_ column: DrawerColumn, _ columns: DrawerColumns, row: String, alignment: Alignment = .leading) -> some View {
        fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columns.report(column, row: row, $0) }
            .frame(width: columns.widths[column], alignment: alignment)
    }
}

/// The titles over the Previous Kits table, in the rows' columns.
private struct DrawerHeader: View {
    let columns: DrawerColumns
    @AppStorage(DrawerColumn.hiddenKey) private var stored = ""
    @AppStorage(DrawerColumn.orderKey) private var order = ""

    var body: some View {
        let hidden = DrawerColumn.hidden(stored)
        HStack(spacing: Space.lg) {
            Color.clear.frame(width: 12, height: 1)
            HStack(spacing: Space.lg) {
                ForEach(DrawerColumn.ordered(order).filter { !hidden.contains($0) }, id: \.self) { column in
                    Text(column.title).font(.caption2.weight(.medium)).foregroundStyle(.tertiary).lineLimit(1)
                        .drawerCell(column, columns, row: "header", alignment: .center)
                        .contentShape(Rectangle())
                        // Drag a title onto another to move its column, as in the open session's header.
                        .draggable(column.rawValue) {
                            Text(column.title).font(.caption.weight(.semibold)).padding(Space.xs)
                                .background(RoundedRectangle(cornerRadius: 4).fill(.background))
                        }
                        .dropDestination(for: String.self) { items, location in
                            guard let dragged = items.first.flatMap(DrawerColumn.init(rawValue:)) else { return false }
                            withAnimation(.snappy) {
                                DrawerColumn.move(dragged, to: column, after: location.x > (columns.widths[column] ?? 0) / 2)
                            }
                            return true
                        }
                        .contextMenu { DrawerColumn.menu(for: column, hidden: hidden) }
                        .help("Drag to move \(column.title); right-click to hide it or reset the order")
                }
            }
            // minWidth 0: a narrow window cuts the last columns instead of widening the whole page.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()
            // Over the history and Open buttons: nothing.
            Color.clear.frame(width: 80, height: 1)
        }
        .padding(.horizontal, Space.margin)
        .padding(.top, Space.xs)
        .accessibilityHidden(true)
    }
}

extension Notification.Name {
    static let toggleEarlierSessions = Notification.Name("GenACGT.toggleEarlierSessions")
}

private struct DrawerRow: View {
    @Environment(AppModel.self) private var model
    let session: WGSSession

    /// APP_SNAPSHOT_DRAWER=files: snapshots show the rows unfolded.
    @State private var showsFiles = ProcessInfo.processInfo.environment["APP_SNAPSHOT_DRAWER"] == "files"

    /// One line: who and when, then every build as reference · coverage · aligner, with icons.
    /// The chevron unfolds the files GenACGT made for the kit.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            line
            if showsFiles { files }
        }
    }

    /// One line per file: a path recorded by several runs (a cut made again, a pick redone) shows its newest record,
    /// a live one before a deleted one.
    private var made: [ArtifactRecord] {
        let all = (try? model.vault.artifacts(for: session.id)) ?? []
        let live = Set(all.filter { !$0.isDeleted }.map(\.url.path))
        var seen = Set<String>()
        return all.filter { artifact in
            let path = artifact.url.path
            if artifact.isDeleted, live.contains(path) { return false }
            return seen.insert(path).inserted
        }
    }
    let columns: DrawerColumns

    /// One row of the table: the same columns in the same place on every row (DrawerColumns), no lines between them.
    /// The columns that don't fit the window are cut at the right; the history and Open stay.
    private var line: some View {
        let card = model.kitCard(for: session)
        let count = made.filter { !$0.isDeleted }.count
        return HStack(spacing: Space.lg) {
            Button {
                withAnimation(.snappy) { showsFiles.toggle() }
            } label: {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(showsFiles ? 90 : 0))
                    .foregroundStyle(count == 0 ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.secondary))
                    .frame(width: 12)
            }
            .buttonStyle(.plain)
            .disabled(made.isEmpty)
            .help(made.isEmpty ? "No files made for this kit yet" : showsFiles ? "Hide the files" : "Show the \(count) files GenACGT made for this kit")
            .accessibilityLabel(showsFiles ? "Hide Files" : "Show Files")
            HStack(spacing: Space.lg) {
                ForEach(DrawerColumn.ordered(storedOrder).filter { !hiddenColumns.contains($0) }, id: \.self) { column in
                    cell(column, card).drawerCell(column, columns, row: session.id.uuidString)
                }
            }
            // minWidth 0: a narrow window cuts the last columns instead of widening the whole page.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()
            Button("History", systemImage: "clock.arrow.circlepath") { model.showHistory(for: session.id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("This kit’s history, without opening it")
            Button("Open") { model.selection = .session(session.id) }
                .controlSize(.small)
                .help("Open \(session.name); the open session moves down here")
        }
        .padding(.horizontal, Space.margin)
        .padding(.vertical, Space.sm)
        .contentShape(Rectangle())
        .onTapGesture { model.selection = .session(session.id) }
        .help("Click to open \(session.name); double-click its name, person, lab, or kit ID to change it")
        .contextMenu {
            Button("Open Session") { model.selection = .session(session.id) }
            if !hiddenColumns.isEmpty || !storedOrder.isEmpty {
                Divider()
                DrawerColumn.menu(for: nil, hidden: hiddenColumns)
            }
            Divider()
            Button("Delete Session…", role: .destructive) { model.requestDelete(session.id) }
        }
        .accessibilityElement(children: .contain)
    }

    @AppStorage(DrawerColumn.hiddenKey) private var storedHidden = ""
    @AppStorage(DrawerColumn.orderKey) private var storedOrder = ""
    private var hiddenColumns: Set<DrawerColumn> { DrawerColumn.hidden(storedHidden) }

    @ViewBuilder
    private func cell(_ column: DrawerColumn, _ card: KitCard) -> some View {
        switch column {
        case .test: status(card)
        case .name: RowName(session: session)
        case .person:
            RowField(session: session, key: .person, shown: card[.person],
                     hidden: card[.person].map { session.name.lowercased().contains($0.lowercased()) } == true)
        case .lab: RowField(session: session, key: .lab, shown: card[.lab])
        case .kitID: RowField(session: session, key: .kitID, shown: card[.kitID])
        case .from: OriginBadge(lab: card[.haploFrom].map { $0 == "Original" }, file: card.facts.first { $0.key == .haploFrom }?.source)
        case .readOn: readOn(card)
        case .y: haplogroup(.yHaplogroup, card)
        case .mt: haplogroup(.mtHaplogroup, card)
        case .coverage: coverage(card)
        case .yCoverage:
            // A chip has no coverage: where its Y would be, the Chip mark says the Y calls come from a chip alone.
            if card[.yCoverage] == nil, card[.testType]?.hasPrefix("Microarray") == true { TestKindBadge(card: card) }
            else { value(card[.yCoverage], help: "Y chromosome coverage") }
        case .health: health(card)
        }
    }

    private func value(_ text: String?, help: String) -> some View {
        Text(text ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled).help(help)
    }

    /// Y and mtDNA as chip>deepest, each with the build it was read on and New when a new YFull tree changed it.
    private func haplogroup(_ key: KitCard.Key, _ card: KitCard) -> some View {
        let text = card.haplogroupShown(key)
        return HStack(spacing: Space.xs) {
            if key == .yHaplogroup, text == nil, card.isFemale {
                // A woman has no Y: the column says so instead of standing empty.
                value("Female", help: "A woman’s kit: two X chromosomes and no Y, so no Y haplogroup")
            } else if text == nil, key == .yHaplogroup ? card.yIsCutOut : card.mtIsCutOut {
                value("Cut out", help: CutOutBadge.help(key))
            } else if text == nil, key == .yHaplogroup, card.isChipWithoutY {
                value("None", help: NoYBadge.help)
            } else if let text {
                value(text, help: "\(key == .yHaplogroup ? "Y" : "mtDNA") haplogroup: what a chip test shows > the deepest branch this kit reaches")
                if let was = session.wasBefore(key) { NewBadge(was: was) }
            }
        }
    }

    /// The reference the haplogroups were read on, once (both on one file); two circles when Y and mtDNA were read on
    /// different builds. The Y and mtDNA columns then hold the haplogroups alone.
    private func readOn(_ card: KitCard) -> some View {
        let builds = [card[.haploBuild], card[.mtBuild]].compactMap { $0 }.compactMap(ReferenceBuild.init(text:))
        let file = card.facts.first { $0.key == .haploFrom }?.source
        return HStack(spacing: Space.xs) {
            ForEach(Array(Set(builds.map(\.short)).sorted()), id: \.self) { short in
                if let build = builds.first(where: { $0.short == short }) {
                    BuildTag(build: build, context: "The haplogroups were read on \(build.short)" + (file.map { " (\($0))" } ?? ""))
                }
            }
        }
    }

    /// Each coverage with its own reference: the lab's file first ("T2T 31.2x"), then GenACGT's builds whose coverage is
    /// known ("37 25.0x"). A chip has no coverage: its SNPs stand there.
    private func coverage(_ card: KitCard) -> some View {
        var pairs: [(build: ReferenceBuild?, text: String, help: String)] = []
        if let chip = card[.testType].flatMap({ $0.hasPrefix("Microarray") ? $0.components(separatedBy: " · ").last : nil }) {
            pairs.append((nil, chip, "A chip test: its SNPs"))
        } else if let coverage = card[.coverage] {
            pairs.append((card[.sourceBuild].flatMap(ReferenceBuild.init(text:)), coverage, "The lab’s file: \(card[.sourceBuild] ?? "its build"), \(coverage)"))
        }
        for build in builds {
            let parts = build.components(separatedBy: " · ")
            guard parts.count >= 2, parts[1].hasSuffix("x") else { continue }
            let reference = ReferenceBuild(text: parts[0])
            guard !pairs.contains(where: { $0.build?.short == reference?.short && $0.text == parts[1] }) else { continue }
            pairs.append((reference, parts[1], "Your build: \(build)"))
        }
        return HStack(spacing: Space.sm) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                HStack(spacing: Space.xs) {
                    if let build = pair.build { BuildTag(build: build, context: pair.help) }
                    value(pair.text, help: pair.help)
                }
            }
        }
    }

    /// Only when something is wrong: a good kit says nothing, an unusable one is its yellow WGS badge.
    private func health(_ card: KitCard) -> some View {
        let health = card[.health].flatMap { $0.hasPrefix("Good") || $0.hasPrefix("Unusable") ? nil : $0 }
        return Text(health ?? "").font(.caption).lineLimit(1)
            .foregroundStyle(health?.hasPrefix("Poor") == true ? AnyShapeStyle(Palette.warning) : AnyShapeStyle(.secondary))
            .help("Source Quality when the kit was last open")
    }

    /// The files made for the kit, newest first: name, what it is, size, and Finder.
    private var files: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            ForEach(made) { artifact in
                HStack(spacing: Space.sm) {
                    if artifact.isDeleted {
                        Image(systemName: "trash.slash").foregroundStyle(.tertiary).frame(width: 20)
                    } else {
                        FinderButton(url: artifact.url)
                    }
                    Text(artifact.url.lastPathComponent)
                        .strikethrough(artifact.isDeleted)
                        .lineLimit(1).truncationMode(.middle)
                    Text([artifact.stage.title, artifact.size.formatted(.byteCount(style: .file)),
                          artifact.isDeleted ? "deleted" : nil].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    Spacer(minLength: Space.sm)
                }
                .font(.caption)
            }
        }
        .padding(.leading, Space.margin + 12 + Space.md + 20 + Space.md)
        .padding(.trailing, Space.margin)
        .padding(.bottom, Space.sm)
    }

    /// "T2T-hg · 0.7x · bwa mem" for every BAM and CRAM GenACGT made, newest first.
    private var builds: [String] {
        let runs = (try? model.vault.runs(for: session.id)) ?? []
        let artifacts = ((try? model.vault.artifacts(for: session.id)) ?? [])
            // Genome builds only: a Y and MT cut (or a man's Y split from a mixed sample) leaves the lab's build and coverage shown.
            .filter { !$0.isDeleted && [.bam37, .bamT2T, .bamLab, .cram].contains($0.stage) }
        var seen = Set<String>()
        return artifacts.compactMap { artifact in
            let run = runs.first { $0.id == artifact.runID }
            let aligner = run.flatMap { $0.title.components(separatedBy: " with ").dropFirst().first }
            let text = [artifact.stage == .cram ? "\(artifact.assembly) CRAM" : artifact.stage == .yfull ? "YFull" : artifact.assembly,
                        artifact.coverage.map { ArtifactNaming.coverageText($0) }, aligner].compactMap { $0 }.joined(separator: " · ")
            return seen.insert(text).inserted ? text : nil
        }
    }

    /// The test, from the card the row read already (a second read was a second kit card for every row drawn).
    @ViewBuilder
    private func status(_ card: KitCard) -> some View {
        if model.runs.isRunning(session: session.id) {
            ProgressView().controlSize(.small)
        } else {
            TestKindBadge(card: card)
        }
    }
}

/// What a closed session says in its one line of facts: person, lab, kit ID, the haplogroups, the lab's file's build and
/// coverage, Y coverage, and Source Quality when it is not Good.
enum SessionFacts {
    /// name: the session's name; a person it already says is not repeated (session "PersonI", Person PersonI).
    static func texts(card: KitCard, name: String) -> [String] {
        let said = name.lowercased()
        let person = card[.person].flatMap { said.contains($0.lowercased()) ? nil : $0 }
        // Like the open session's header: the chip's branch, then the deepest one.
        let y = card.haplogroupShown(.yHaplogroup)
        // Health only when something is wrong: a good kit says nothing, an unusable one is the yellow WGS badge.
        let health = card[.health].flatMap { $0.hasPrefix("Good") || $0.hasPrefix("Unusable") ? nil : $0 }
        let texts: [String?] = [person, card[.lab], card[.kitID], y, card.haplogroupShown(.mtHaplogroup).map { "mt \($0)" },
                                [card[.sourceBuild], card[.coverage]].compactMap { $0 }.joined(separator: " · "),
                                card[.yCoverage].map { "Y \($0)" }, health]
        return texts.compactMap { $0 }.filter { !$0.isEmpty && $0 != "—" }
    }
}

/// A closed session's name: click to rename.
private struct RowName: View {
    @Environment(AppModel.self) private var model
    let session: WGSSession
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Session name", text: $text)
            .textFieldStyle(.plain)
            .font(.body.weight(.semibold))
            .fixedSize()
            .focused($focused)
            .onSubmit(save)
            .opensOnClickEditsOnDoubleClick(focused: $focused) { model.selection = .session(session.id) }
            .onAppear { text = session.name }
            .onChange(of: session.name) { _, new in if !focused { text = new } }
            .onChange(of: focused) { _, now in if !now { save() } }
            .help("Click to open; double-click to rename")
    }

    private func save() {
        let clean = SessionNaming.clean(text)
        if !clean.isEmpty, clean != session.name, model.sessions.contains(where: { $0.id == session.id }) { model.rename(session.id, to: clean, byHand: true) } else { text = session.name }
    }
}

/// Person, lab, or kit ID of a closed session: an icon and the value; click to type over it.
/// Grey: what the files said; typed values show in full color. Clearing goes back to the files.
private struct RowField: View {
    @Environment(AppModel.self) private var model
    let session: WGSSession
    let key: KitCard.Key
    let shown: String?
    var hidden = false
    @State private var text = ""
    @FocusState private var focused: Bool
    @State private var edited = false

    private var typed: String? {
        switch key {
        case .lab: session.lab
        case .kitID: session.kitID
        default: session.overrides[key.rawValue]
        }
    }

    var body: some View {
        if !hidden || focused {
            // The value itself, so it selects and copies; grey while it is what the files said. The column's title says what it is.
            TextField("", text: $text, prompt: Text("—"))
                .textFieldStyle(.plain)
                .foregroundStyle(typed == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .fixedSize()
                .focused($focused)
                .onSubmit(save)
                .opensOnClickEditsOnDoubleClick(focused: $focused) { model.selection = .session(session.id) }
            .font(.caption)
            .foregroundStyle(.secondary)
            .onAppear { text = typed ?? shown ?? "" }
            .onChange(of: typed) { if !focused { text = typed ?? shown ?? "" } }
            .onChange(of: shown) { if !focused { text = typed ?? shown ?? "" } }
            .onChange(of: text) { if focused { edited = true } }
            .onChange(of: focused) { _, now in if !now { save() } }
            .help(key == .lab || key == .kitID ? "\(key.title): double-click to change it. It renames every file of the session." : "\(key.title): double-click to change it")
        }
    }

    private func save() {
        guard edited else { return }
        edited = false
        let value = text.trimmingCharacters(in: .whitespaces)
        let new: String? = value.isEmpty || (typed == nil && value == shown) ? nil : value
        if new != typed { model.setFact(key, new, for: session.id) }
        text = new ?? shown ?? ""
    }
}

/// What kind of test a kit is, where a closed session used to show a check mark: WGS, Chip, Big Y-700 or Big Y-500,
/// a Y cut; yellow for a mixed sample.
struct TestKindBadge: View {
    let card: KitCard
    /// The open session's header shows it a size up, where the Test field was.
    var large = false

    private var kind: (text: String, help: String, kind: TestKind) { Self.describe(card) }

    /// What a card says its test is: the badge text, its help, and its colour kind.
    static func describe(_ card: KitCard) -> (text: String, help: String, kind: TestKind) {
        let test = card[.testType] ?? ""
        if test.hasPrefix("Microarray") { return ("Chip", "A chip test (\(test)): chosen SNPs, not a genome", .chip) }
        // A Y test wears its reference's colour (9 December 2026, the person's rule: Big Y on GRCh38 orange, Strelka on T2T red);
        // teal when the build is not known.
        let yKind = reference(of: card).map(TestKind.onBuild) ?? .yOnly
        if test.hasPrefix("Big Y") { return (test, "\(test): FTDNA’s Y test, the Y chromosome only", yKind) }
        if card.isYCapture {
            let name = test.components(separatedBy: " · ").dropFirst().first ?? "Y capture"
            return (name, "\(test)\(card[.lab].map { " (\($0))" } ?? ""): a library enriched for the Y chromosome, a Y test like Big Y-700. The rest of the genome is read thinly by reads the capture let through, so it is not a whole genome and not low pass.\(reference(of: card).map { " Its reads are on \($0.short), whose colour it wears." } ?? "")", yKind)
        }
        if test.hasPrefix(KitCard.captureTest) {
            let report = card[.labReport].map { "\n\n" + $0 } ?? ""
            return ("Capture", "\(test): the library was enriched by hybridisation capture, so the reads sit on chosen sites (a panel such as 1240K, the Y, the mitochondrion) and a mean depth over the whole genome says nothing. Typical of ancient DNA; not a whole genome and not low pass." + report, .capture)
        }
        if test.hasPrefix("Y and MT") { return ("Y cut", "Y and MT only, cut from a genome (for YFull)", yKind) }
        // Cards stored before Health held it said so in Test ("Whole genome · mixed sample").
        if test.contains("mixed") || card[.health]?.hasPrefix("Unusable") == true {
            return ("WGS", "Whole genome, but the sample holds DNA of more than one person: unusable", .mixed)
        }
        if let cut = card[.cutOut] {
            return ("WGS", "Whole genome, but the lab’s file holds no reads on \(cut): cut out, so no \(card.yIsCutOut && card.mtIsCutOut ? "Y or mtDNA haplogroup" : card.yIsCutOut ? "Y haplogroup" : "mtDNA haplogroup") from it", .cutOut)
        }
        if test == KitCard.lowPassTest {
            return ("lpWGS", "Low-pass whole genome (lpWGS, \(card[.coverage] ?? "under 5x")): genealogy and haplogroups, too thin for health reports", .lowPass)
        }
        if !test.isEmpty || card[.sourceFormat] != nil || card[.coverage] != nil { return ("WGS", "Whole genome sequencing", .genome) }
        return ("—", "No kit yet", .none)
    }

    /// The build of the kit's genome, for the low-pass flask's drop: the lab's build, else the reference named.
    static func reference(of card: KitCard) -> ReferenceBuild? {
        [card[.sourceBuild], card[.reference], card[.haploBuild]].compactMap { $0 }.lazy.compactMap(ReferenceBuild.init(text:)).first
    }

    var body: some View {
        let kind = kind
        let color = Palette.test(kind.kind)
        // A mixed sample carries the warning's triangle as well as its colour: colour never says it alone.
        Group {
            if kind.kind == .mixed {
                Label(kind.text, systemImage: "exclamationmark.triangle.fill").labelStyle(.titleAndIcon)
            } else if kind.kind == .lowPass {
                // Low pass: an empty flask after the name with a drop at its bottom in the reference's colour (the person's
                // idea, 19 November 2026): a genome read thin, at a glance.
                HStack(spacing: Space.xs / 2) {
                    Text(kind.text)
                    LowPassFlask(drop: Self.reference(of: card)?.color ?? color)
                }
            } else {
                Text(kind.text)
            }
        }
            .font(large ? .callout.weight(.bold) : .caption2.weight(.bold))
            .foregroundStyle(color)
            // Its colour alone, no capsule (only Original and Yours keep a shape); the slot keeps its width.
            .frame(minWidth: large ? 48 : 32)
            .fixedSize()
            .help(kind.help + (large ? "\nDrag to move it; right-click to move or hide it" : ""))
    }
}

extension View {
    /// A text field in a Previous Kits row: one click opens the session, a double click types into the field.
    /// While it is not being edited a clear layer over it takes the clicks, so the field never gets the first one.
    func opensOnClickEditsOnDoubleClick(focused: FocusState<Bool>.Binding, open: @escaping () -> Void) -> some View {
        overlay {
            if !focused.wrappedValue {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { focused.wrappedValue = true }
                    .onTapGesture(count: 1, perform: open)
            }
        }
    }
}

/// Original or Yours in a Previous Kits row: whether its haplogroups were read from the lab's own file or from one of
/// yours (a GenACGT build), like Source's marks.
private struct OriginBadge: View {
    let lab: Bool?
    let file: String?

    var body: some View {
        if let lab {
            OriginMark(lab: lab)
                .help((lab ? "The haplogroups were read from the lab’s original file" : "The haplogroups were read from your own build") + (file.map { ": \($0)" } ?? ""))
        }
    }
}

/// An empty narrow tube with a small drop at its bottom: a low-pass genome's sign, the drop in its reference's colour (drawn
/// here: SF Symbols' flask is wide, and its drop would fill it).
private struct LowPassFlask: View {
    let drop: Color
    /// The tube's size: a little under the caption's cap height, a third as wide.
    private static let height = Space.md - Space.xs / 2
    private static let width = Space.xs
    private static let dropSize = Space.xs / 2 + Space.xs / 8

    var body: some View {
        ZStack(alignment: .bottom) {
            // A hairline in the badge's colour, a little faded: glass, not a box.
            Tube().stroke(.primary.opacity(0.6), style: StrokeStyle(lineWidth: 0.75, lineCap: .round, lineJoin: .round))  // grid: ok a hairline stroke, not spacing
            Circle().fill(drop)
                .frame(width: Self.dropSize, height: Self.dropSize)
                .padding(.bottom, Space.xs / 4)
        }
        .frame(width: Self.width, height: Self.height)
        .accessibilityHidden(true)
    }

    /// A test tube: open at the top with a small lip, straight sides, a round bottom.
    nonisolated private struct Tube: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            let radius = rect.width / 2
            path.move(to: CGPoint(x: rect.minX - 0.75, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX + 0.75, y: rect.minY))
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - radius))
            path.addArc(center: CGPoint(x: rect.midX, y: rect.maxY - radius), radius: radius,
                        startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            return path
        }
    }
}

/// Where a file came from, by its symbol, not colour (the colours are the builds' and the tests'): Original, the lab's file
/// as it came, with a seal; Yours, made here, with a hammer.
struct OriginMark: View {
    let lab: Bool

    var body: some View {
        // Read at a glance, with no fill or outline (the person's choice, 19 November 2026: only the symbols): the word in the
        // primary colour a size up, the seal for the lab's file, the hammer for one made here.
        Label(lab ? "Original" : "Yours", systemImage: lab ? "checkmark.seal.fill" : "hammer")
            .labelStyle(OriginLabelStyle())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            .fixedSize()
    }
}

/// The symbol close to the word, as small as it is.
private struct OriginLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Space.xs / 2) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}
