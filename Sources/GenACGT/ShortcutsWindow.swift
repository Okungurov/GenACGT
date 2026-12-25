import AppKit
import GenACGTKit
import SwiftUI

/// Help › Keyboard Shortcuts… (⌘/; 21 December 2026, the person's wish: one page with every shortcut, from which each can
/// be run). It reads the menu bar itself, so it can never differ from the menus: every item with a key equivalent, its
/// menu path, its keys as macOS writes them, and whether it can run now. Double-click or Return runs the menu item.
/// A click on the keys changes them (22 December 2026, the person's wish): the next keys typed are the command's, Esc keeps
/// the old ones; changed keys have an arrow back to GenACGT's, Reset All takes every one back (`MenuKeys`).
struct ShortcutsWindow: View {
    static let id = "shortcuts"
    @State private var rows: [ShortcutRow] = []
    @State private var search = ""
    @State private var selection: ShortcutRow.ID?
    private var recorder: KeyRecorder { .shared }
    @State private var asksReset = false
    @ObservedObject private var keys = MenuKeys.shared

    private var shown: [ShortcutRow] {
        let words = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !words.isEmpty else { return rows }
        return rows.filter { "\($0.menu) \($0.title) \($0.keys) \($0.command ?? "")".lowercased().contains(words) }
    }

    /// In the middle of its column, grey when the command is off, with its hint over the whole cell.
    private func cell(_ row: ShortcutRow, _ text: Text) -> some View {
        text.foregroundStyle(row.enabled ? .primary : .secondary)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .help(row.hint)
    }

    /// The keys, a button that takes new ones; macOS's own items (Copy, Quit) and keys set in System Settings stay text.
    @ViewBuilder private func keysCell(_ row: ShortcutRow) -> some View {
        if let command = row.command {
            let recording = recorder.command == command
            let changed = keys.book.own[command] != nil
            Button { recording ? recorder.stop() : recorder.start(command) } label: {
                Text(recording ? "Type keys…" : row.keys.isEmpty ? "None" : row.keys)
                    .font(recording || row.keys.isEmpty ? .own(.body) : .body)
                    .foregroundStyle(recording || changed ? AnyShapeStyle(.tint) : AnyShapeStyle(row.enabled ? .primary : .secondary))
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(recording ? "Type the new keys; Esc keeps the old ones" : "Click to change the keys")
            .accessibilityLabel("\(row.title): \(row.keys.isEmpty ? "no keys" : row.keys)")
            .overlay(alignment: .trailing) {
                if changed, !recording, let standard = keys.book.defaults[command] {
                    Button("Back to \(standard.glyphs)", systemImage: "arrow.uturn.backward") { reset(command, to: standard) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                        .help("Back to \(standard.glyphs)")
                }
            }
        } else {
            Text(row.keys).font(.body).foregroundStyle(row.enabled ? .primary : .secondary)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .help(row.setInSystem ? "Set in System Settings › Keyboard › Keyboard Shortcuts › App Shortcuts; change it there" : "macOS’s own keys")
        }
    }

    private func reset(_ command: String, to standard: MenuKey) {
        recorder.stop()
        if let holder = keys.book.holder(of: standard, besides: command) {
            recorder.problem = "\(standard.glyphs) is “\(holder)” now. Change that one first."
        } else { keys.reset(command) }
    }

    private static var sign: Text { Text(Image(systemName: "exclamationmark.triangle.fill")).foregroundStyle(.yellow) }

    /// Under the table: what the keys being typed ran into, what to do now, or why the chosen command is off.
    private var note: Text {
        if let problem = recorder.problem { return Text("\(Self.sign) \(Text.withKeys(problem, .caption))") }
        if let command = recorder.command { return Text("Type the new keys for “\(said(command))”. Esc keeps the old ones.").foregroundStyle(.secondary) }
        if let row = rows.first(where: { $0.id == selection }), !row.enabled {
            return Text("\(Self.sign) \(row.title): \(said(row.hint))")
        }
        return .withKeys("Click a command’s keys to change them.\n⌘ every day · ⌥⌘ main actions · ⇧ more of the same · ⌥⌘ + digit folders · ⌃⌥⌘ rare actions, exports 1–5", .caption)
            .foregroundStyle(.secondary)
    }

    var body: some View {
        VStack(spacing: Space.md) {
            HStack(spacing: Space.sm) {
                TextField("Search commands or keys", text: $search)
                    .textFieldStyle(.roundedBorder)
                Button("Reset All…") { recorder.stop(); asksReset = true }
                    .disabled(keys.book.own.isEmpty)
                    .help(keys.book.own.isEmpty ? "Every command has GenACGT’s own keys" : "Every command back to GenACGT’s own keys")
                    .confirmationDialog("Give every command GenACGT’s own keys again?", isPresented: $asksReset) {
                        Button("Reset All") { keys.resetAll() }
                    } message: {
                        Text("Keys you changed: \(keys.book.own.count).")
                    }
            }
            Table(shown, selection: $selection) {
                // Titles and rows in the middle of their columns (22 December 2026, the person's wish).
                TableColumn("Menu") { row in
                    cell(row, Text(row.menu))
                }
                .width(min: 120, ideal: 180)
                .alignment(.center)
                TableColumn("Command") { row in
                    cell(row, Text(row.title))
                }
                .width(min: 200, ideal: 320)
                .alignment(.center)
                TableColumn("Keys") { row in
                    keysCell(row)
                }
                .width(min: 110, ideal: 140)
                .alignment(.center)
            }
            // A frame as wide as the search field: the inset style's rows stood 10 pt inside it, and the table looked off centre.
            .tableStyle(.bordered(alternatesRowBackgrounds: true))
            .contextMenu(forSelectionType: ShortcutRow.ID.self) { _ in } primaryAction: { ids in
                if let id = ids.first, let row = rows.first(where: { $0.id == id }) { row.run() }
            }
            .onKeyPress(.return) {
                guard let id = selection, let row = rows.first(where: { $0.id == id }) else { return .ignored }
                row.run()
                return .handled
            }
            note.font(.own(.caption)).multilineTextAlignment(.center)
        }
        .padding(Space.margin)
        .frame(minWidth: 520, minHeight: 360)
        .onAppear { rows = ShortcutRow.all() }
        .onChange(of: keys.written) { rows = ShortcutRow.all() }
        .onDisappear { recorder.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in recorder.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didChangeItemNotification)) { _ in rows = ShortcutRow.all() }
    }
}

/// Takes the next keys typed for one command, before the menus see them.
@MainActor @Observable final class KeyRecorder {
    /// One Keyboard Shortcuts window, one recorder; the self-test types into it.
    static let shared = KeyRecorder()
    private(set) var command: String?
    /// Why the last keys typed can't be the command's.
    var problem: String?
    @ObservationIgnored private var monitor: Any?

    func start(_ command: String) {
        stop()
        self.command = command
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let event = event
            MainActor.assumeIsolated { self.typed(event) }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        command = nil
        problem = nil
    }

    private func typed(_ event: NSEvent) {
        guard let command else { return }
        let bare = event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
        if bare, event.keyCode == 53 { return stop() }
        guard let key = MenuKey(event) else { return }
        // GenACGT's commands, those with nothing open to work on too, then macOS's own items.
        let holder = MenuKeys.shared.book.holder(of: key, besides: command)
            ?? ShortcutRow.all().first { $0.key == key && $0.command != command }?.title
        if let refusal = key.refusal ?? holder.map({ "\(key.glyphs) is “\($0)”." }) {
            problem = refusal + " Type other keys, or Esc."
            return
        }
        MenuKeys.shared.set(key, for: command)
        stop()
    }
}

/// One menu item with a key equivalent.
struct ShortcutRow: Identifiable {
    let id: String
    let menu: String
    let title: String
    let key: MenuKey?
    /// Its name in `MenuKeys`; nil for macOS's own items and for keys set in System Settings.
    let command: String?
    let setInSystem: Bool
    let enabled: Bool
    /// What its menu item says on hover; for a grey one, why it is off.
    let hint: String
    weak var item: NSMenuItem?

    var keys: String { key?.glyphs ?? "" }

    func run() {
        guard let item, let menu = item.menu, item.isEnabled else { return }
        menu.performActionForItem(at: menu.index(of: item))
    }

    /// Every item of the menu bar with keys, or a command of GenACGT's left without them, in menu-bar order.
    @MainActor static func all() -> [ShortcutRow] {
        guard let bar = NSApp.mainMenu else { return [] }
        var rows: [ShortcutRow] = []
        let book = MenuKeys.shared.book
        // System Settings › Keyboard › Keyboard Shortcuts › App Shortcuts: title: keys, in the notation `MenuKey` keeps.
        let systemKeys = UserDefaults.standard.dictionary(forKey: "NSUserKeyEquivalents") as? [String: String] ?? [:]
        func walk(_ menu: NSMenu, path: [String]) {
            for item in menu.items where !item.isHidden && !item.isSeparatorItem {
                if let sub = item.submenu { walk(sub, path: path + [item.title]); continue }
                let setInSystem = !item.userKeyEquivalent.isEmpty
                let key = (setInSystem ? systemKeys[item.title].flatMap(MenuKey.init(stored:)) : nil)
                    ?? item.keyEquivalent.first.map { MenuKey($0, item.keyEquivalentModifierMask) }
                // By its title, else by its keys (a title that changes: Pause Run, Resume Run).
                let command = book.defaults.keys.first { said($0) == item.title } ?? key.flatMap { book.holder(of: $0, besides: "") }
                guard key != nil || command != nil else { continue }
                rows.append(ShortcutRow(id: (path + [item.title]).joined(separator: "›"), menu: path.joined(separator: " › "),
                                        title: item.title, key: key, command: setInSystem ? nil : command, setInSystem: setInSystem,
                                        enabled: item.isEnabled, hint: hint(item), item: item))
            }
        }
        for top in bar.items { if let sub = top.submenu { walk(sub, path: [top.title]) } }
        return rows
    }

    @MainActor private static func hint(_ item: NSMenuItem) -> String {
        if let reason = MenuHelp.reasons[item.title] ?? item.toolTip, !reason.isEmpty { return reason }
        return item.isEnabled ? "Double-click or Return runs it" : "Off now: there is nothing open that it works on"
    }
}
