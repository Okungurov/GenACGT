import GenACGTKit
import SwiftUI

/// The rows of a kits' list: a person's several tests under their name (the person chose the group on 23 December 2026),
/// every other kit a row of its own.
struct KitRows: View {
    @Environment(AppModel.self) private var model
    let kits: [WGSSession]
    let columns: DrawerColumns
    /// In the drawer under an open session, not in the start window's table.
    var inDrawer = true

    @AppStorage("people.folded") private var folded = ""

    var body: some View {
        let listed = Set(kits.map(\.id))
        // Tests of the same people out of this list: the open kit, one pinned at the bottom, one the search left out.
        let elsewhere = model.sessions.filter { !listed.contains($0.id) }.map { model.kitCard(for: $0)[.person] }
        let rows = PersonGroups.rows(kits, elsewhere: elsewhere) { model.kitCard(for: $0)[.person] }
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            if !inDrawer, index > 0 { Divider().padding(.horizontal, Space.margin) }
            switch row {
            case .kit(let session): DrawerRow(session: session, columns: columns, inDrawer: inDrawer).snapRow()
            case .person(let name, let tests):
                let key = PersonGroups.key(name) ?? name
                let isOpen = !folded.split(separator: "\n").contains { $0 == key }
                VStack(spacing: 0) {
                    PersonRow(name: name, tests: tests, columns: columns, inDrawer: inDrawer, isOpen: isOpen) { fold(key, isOpen) }.snapRow()
                    if isOpen {
                        ForEach(tests) { DrawerRow(session: $0, columns: columns, inDrawer: inDrawer, inside: true).snapRow() }
                    }
                }
                .background(.quaternary.opacity(0.35))
            }
        }
    }

    private func fold(_ key: String, _ fold: Bool) {
        var keys = folded.split(separator: "\n").map(String.init).filter { $0 != key }
        if fold { keys.append(key) }
        withAnimation(.snappy) { folded = keys.joined(separator: "\n") }
    }
}

extension PersonGroups.Row: Identifiable where Item == WGSSession {
    public var id: String {
        switch self {
        case .kit(let session): session.id.uuidString
        case .person(let name, _): "person|" + (PersonGroups.key(name) ?? name)
        }
    }
}

/// A person's line over their tests: the name, how many tests, and the best Y and mtDNA of them all. The name opens the best
/// of each test; the rest of the line folds the group.
private struct PersonRow: View {
    @Environment(AppModel.self) private var model
    let name: String
    let tests: [WGSSession]
    let columns: DrawerColumns
    let inDrawer: Bool
    let isOpen: Bool
    let toggle: () -> Void

    @State private var best: PersonBest?
    @State private var showsBest = false
    @AppStorage(DrawerColumn.hiddenKey) private var storedHidden = ""
    @AppStorage(DrawerColumn.orderKey) private var storedOrder = ""

    /// Its place in the columns' widths (`DrawerColumns.keep` leaves it alone).
    private var row: String { "person|" + (PersonGroups.key(name) ?? name) }

    var body: some View {
        let all = model.kits(of: name)
        HStack(spacing: Space.lg) {
            Button(action: toggle) {
                Image(systemName: "chevron.right").rotationEffect(.degrees(isOpen ? 90 : 0)).foregroundStyle(.secondary).frame(width: 12)
            }
            .buttonStyle(.plain)
            .help(isOpen ? "Fold \(name)’s tests" : "Show \(name)’s tests")
            .accessibilityLabel(isOpen ? "Fold" : "Unfold")
            HStack(spacing: Space.lg) {
                ForEach(columns.laidOut(storedOrder, hidden: DrawerColumn.hidden(storedHidden)), id: \.column) { column, fits in
                    cell(column, all).drawerCell(column, columns, row: row).opacity(fits ? 1 : 0).accessibilityHidden(!fits)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()
            // Over the history and Open buttons of the tests below: nothing.
            Color.clear.frame(width: 80, height: 1)
        }
        .padding(.horizontal, Space.margin)
        .padding(.vertical, Space.sm)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .contextMenu {
            Button("Best of Each Test") { showsBest = true }
            Button("Rename \(name)…") { model.namingPerson = all.map(\.id) }
        }
        .help("Click to \(isOpen ? "fold" : "show") the tests; click the name for the best of each" as String)
        // The branches' paths are read from the results kept for the kits: when a kit's facts change, not at every drawing.
        .task(id: token(all)) { best = model.best(of: all) }
        .onDisappear { columns.release(row) }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func cell(_ column: DrawerColumn, _ all: [WGSSession]) -> some View {
        switch column {
        case .test: Image(systemName: "person.fill").imageScale(.small).foregroundStyle(.secondary).frame(minWidth: 32)
        case .name:
            Button { showsBest.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                    Text(verbatim: name).font(.strong(.body))
                    Text(count(all)).font(.own(.caption)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("The best answer of all \(name)’s tests, and which test gives it")
            .popover(isPresented: $showsBest, arrowEdge: .bottom) {
                PersonBestView(name: name, best: model.best(of: all)) { id in
                    showsBest = false
                    model.selection = .session(id)
                }
                .environment(model).themed()
            }
        case .y: branch(.y)
        case .mt: branch(.mt)
        default: Text("")
        }
    }

    private func branch(_ question: PersonBest.Question) -> some View {
        let answer = best?.answers.first { $0.question == question }
        return HStack(spacing: Space.xs) {
            if let value = answer?.value {
                Text(Palette.bases(in: value)).font(.own(.caption)).foregroundStyle(.secondary).lineLimit(1)
                    .help("The deepest \(question.rawValue) branch of all \(name)’s tests" + (answer?.note.isEmpty == false ? ": \(answer?.note ?? "")" : ""))
                if answer?.disagrees == true {
                    Image(systemName: "exclamationmark.triangle.fill").modifier(WarningSign()).imageScale(.small)
                        .help("\(name)’s tests put the \(said(question.rawValue)) on different lines: \(said(answer?.note ?? ""))")
                }
            }
        }
    }

    /// "4 tests", and what of them is not under this line: the open kit, those the search left out.
    private func count(_ all: [WGSSession]) -> String {
        if !inDrawer, tests.count < all.count { return "\(tests.count) of \(all.count) tests" }
        let open = all.contains { $0.id == model.selectedSessionID }
        return "\(all.count) tests" + (inDrawer && open ? " · 1 open" : "")
    }

    private func token(_ all: [WGSSession]) -> [String] {
        all.map { kit in
            let card = model.kitCard(for: kit)
            return ([.testType, .yHaplogroup, .mtHaplogroup, .coverage, .yCoverage] as [KitCard.Key]).map { card[$0] ?? "" }.joined(separator: "|") + kit.id.uuidString
        }
    }
}

/// Best of Each Test: a line for each question, its best answer over a person's tests, and the test it comes from.
/// The tests' reads are never mixed; a line opens its kit.
struct PersonBestView: View {
    @Environment(AppModel.self) private var model
    let name: String
    let best: PersonBest
    let open: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Palette.bases(in: "Best of Each Test")).font(.strong(.body))
                Text("\(name)’s tests stay apart; each line says which one to use.").font(.own(.caption)).foregroundStyle(.secondary)
            }
            Grid(alignment: .topLeading, horizontalSpacing: Space.md, verticalSpacing: Space.md) {
                ForEach(best.answers) { answer in
                    GridRow {
                        Text(answer.question.rawValue).font(.own(.callout)).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: Space.xs) {
                                if answer.disagrees { Image(systemName: "exclamationmark.triangle.fill").modifier(WarningSign()).imageScale(.small) }
                                if let value = answer.value {
                                    let isBranch = answer.question == .y || answer.question == .mt
                                    (isBranch ? Text(Palette.bases(in: value)) : Text(value)).font(.own(.callout)).textSelection(.enabled)
                                } else {
                                    Text("—").font(.own(.callout)).foregroundStyle(.secondary)
                                }
                            }
                            if !answer.note.isEmpty {
                                Text(answer.note).font(.own(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if let kit = model.sessions.first(where: { $0.id == answer.test }) { from(kit, answer) } else { Text("") }
                    }
                }
            }
        }
        .padding(Space.lg)
        .frame(width: 480)
    }

    private func from(_ kit: WGSSession, _ answer: PersonBest.Answer) -> some View {
        let card = model.kitCard(for: kit)
        // A Y test's depth is the Y's, a genome's its own; a chip has none.
        let depth = card.coverage == nil || (answer.question == .y && card.isYTest) ? card[.yCoverage] : card[.coverage]
        return Button { open(kit.id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                TestKindBadge(card: card)
                Text([card[.kitID] ?? kit.name, depth].compactMap { $0 }.joined(separator: " · "))
                    .font(.own(.caption)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(width: 144, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(kit.name)")
    }
}

/// The name one person's kits stand under: asked when their DNA matches and neither has one, and to change it for all of them.
struct PersonNameSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let kits: [UUID]
    @State private var name = ""
    @FocusState private var focused: Bool

    private var sessions: [WGSSession] { model.sessions.filter { kits.contains($0.id) } }
    private var clean: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            Text(Palette.bases(in: "Whose Tests Are These?")).font(.strong(.body))
            Text("These kits stand together in Previous Kits under this name. A nickname or initials do: it stays in GenACGT on this Mac.")
                .font(.own(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(sessions) { kit in
                    HStack(spacing: Space.sm) {
                        TestKindBadge(card: model.kitCard(for: kit))
                        Text(verbatim: kit.name).font(.own(.callout)).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            TextField("Person", text: $name, prompt: Text("Nickname or initials")).textFieldStyle(.roundedBorder).focused($focused).onSubmit(save)
            HStack(spacing: Space.sm) {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(OwnButton(prominent: true)).keyboardShortcut(.defaultAction).disabled(clean.isEmpty)
            }
        }
        .padding(Space.lg)
        .frame(width: 400)
        .onAppear {
            name = sessions.lazy.compactMap { model.kitCard(for: $0)[.person] }.first ?? ""
            focused = true
        }
    }

    private func save() {
        guard !clean.isEmpty else { return }
        model.setPerson(clean, for: kits)
        dismiss()
    }
}
