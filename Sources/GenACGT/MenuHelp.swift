import AppKit
import GenACGTKit
import SwiftUI

/// Why a menu command is off, shown when the pointer rests on it. SwiftUI's `.help` on a command reaches no NSMenuItem
/// (21 December 2026, B3b: the menus read through Accessibility, all 162 items, had no help), so each command's words are
/// kept by its title and set as its item's toolTip whenever the menu bar opens.
@MainActor enum MenuHelp {
    static var reasons: [String: String] = [:]

    static func install() {
        // SwiftUI fills a menu's items as it opens, after this notice (22:50, the first try set them on items it then replaced):
        // set them now and again on the next turn of the run loop, for the menu that opens and for any item added to one.
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let menu = note.object as? NSMenu
            MainActor.assumeIsolated { apply(menu); apply(NSApp.mainMenu) }
            DispatchQueue.main.async { MainActor.assumeIsolated { apply(menu); apply(NSApp.mainMenu) } }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let menu = note.object as? NSMenu
            let index = note.userInfo?["NSMenuItemIndex"] as? Int
            MainActor.assumeIsolated {
                guard let menu, let index, index < menu.items.count else { return }
                let item = menu.items[index]
                if let reason = reasons[item.title], item.toolTip != reason { item.toolTip = reason }
            }
        }
    }

    static func apply(_ menu: NSMenu?) {
        guard let menu else { return }
        for item in menu.items {
            if let reason = reasons[item.title], item.toolTip != reason { item.toolTip = reason }
            apply(item.submenu)
        }
    }
}

extension View {
    /// `.help` for a menu command: `title` is the command's title as the menu shows it.
    @MainActor func menuHelp(_ title: String, _ reason: String) -> some View {
        MenuHelp.reasons[said(title)] = said(reason)
        return help(reason)
    }
}
