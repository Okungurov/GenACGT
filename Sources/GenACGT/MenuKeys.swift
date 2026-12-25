import AppKit
import GenACGTKit
import SwiftUI

/// The menu commands' keys: GenACGT's, and the person's own over them, chosen in Help › Keyboard Shortcuts… (⌘/;
/// 22 December 2026, the person's wish: "can the user reassign them? and get them back?"). `menuKey` gives a command its
/// keys and tells this book GenACGT's own. An ObservableObject, as `MenuState`: Commands do not observe @Observable models.
@MainActor final class MenuKeys: ObservableObject {
    static let shared = MenuKeys()
    /// command: keys, in macOS's notation.
    static let storeKey = "menuKeys"

    private(set) var book: MenuKeyBook
    /// Goes up once the menu bar has the new keys: the window reads its rows from there.
    @Published private(set) var written = 0

    /// Keys changed that the menus have not been built with yet.
    private var changed = false

    private init() {
        // A test store has GenACGT's keys and leaves the person's alone.
        let stored = Store.isOverridden ? [:] : UserDefaults.standard.dictionary(forKey: Self.storeKey) as? [String: String] ?? [:]
        book = MenuKeyBook(own: stored.compactMapValues(MenuKey.init(stored:)))
    }

    /// Said while the menus are built, so nothing is published.
    func shortcut(of command: String, standard: MenuKey) -> KeyboardShortcut? {
        book.defaults[command] = standard
        if changed {
            changed = false
            DispatchQueue.main.async { MainActor.assumeIsolated { self.writeMenus() } }
        }
        return book.keys(of: command).map { KeyboardShortcut(KeyEquivalent($0.key), modifiers: $0.modifiers) }
    }

    func set(_ key: MenuKey, for command: String) { change { $0.set(key, for: command) } }
    func reset(_ command: String) { change { $0.reset(command) } }
    func resetAll() { change { $0.resetAll() } }

    /// SwiftUI builds the commands at once but writes their keys to the menu bar's items only as a menu opens (22 December
    /// 2026: until then the old keys ran the command and the new ones did nothing), so each menu is asked to do it now.
    private func writeMenus() {
        for menu in (NSApp.mainMenu?.items ?? []).compactMap(\.submenu) { menu.delegate?.menuNeedsUpdate?(menu) }
        written += 1
    }

    private func change(_ edit: (inout MenuKeyBook) -> Void) {
        objectWillChange.send()
        edit(&book)
        changed = true
        guard !Store.isOverridden else { return }
        if book.own.isEmpty { UserDefaults.standard.removeObject(forKey: Self.storeKey) }
        else { UserDefaults.standard.set(book.own.mapValues(\.stored), forKey: Self.storeKey) }
    }
}

extension MenuKey {
    init(_ key: Character, _ flags: NSEvent.ModifierFlags) {
        self.init(key, command: flags.contains(.command), shift: flags.contains(.shift), option: flags.contains(.option), control: flags.contains(.control))
    }

    /// What was typed, as the Latin letter the key gives with ⌘ (a Russian layout has its letters there too).
    init?(_ event: NSEvent) {
        guard let key = event.characters(byApplyingModifiers: .command)?.first ?? event.charactersIgnoringModifiers?.first else { return nil }
        self.init(key, event.modifierFlags)
    }

    var modifiers: EventModifiers {
        var result: EventModifiers = []
        if command { result.insert(.command) }
        if shift { result.insert(.shift) }
        if option { result.insert(.option) }
        if control { result.insert(.control) }
        return result
    }

    fileprivate init(_ key: KeyEquivalent, _ modifiers: EventModifiers) {
        self.init(key.character, command: modifiers.contains(.command), shift: modifiers.contains(.shift),
                  option: modifiers.contains(.option), control: modifiers.contains(.control))
    }
}

extension View {
    /// A menu command's keys: `key` with `modifiers`, or what the person chose for `command` (its title, or one steady name
    /// where the title changes).
    @MainActor func menuKey(_ command: String, _ key: KeyEquivalent, _ modifiers: EventModifiers = .command) -> some View {
        keyboardShortcut(MenuKeys.shared.shortcut(of: command, standard: MenuKey(key, modifiers)))
    }
}

extension Scene {
    /// The same for a window macOS lists in the Window menu.
    @MainActor func menuKey(_ command: String, _ key: KeyEquivalent, _ modifiers: EventModifiers = .command) -> some Scene {
        keyboardShortcut(MenuKeys.shared.shortcut(of: command, standard: MenuKey(key, modifiers)))
    }
}
