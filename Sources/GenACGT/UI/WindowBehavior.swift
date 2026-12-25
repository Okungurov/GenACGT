import AppKit
import SwiftUI

extension View {
    /// Opens the window with nothing focused: no focus ring and no text
    /// cursor until the person clicks or presses Tab. Use it on every window
    /// and sheet, except one whose only job is typing (a search or quick-add
    /// panel focuses its field on purpose).
    func noInitialFocus() -> some View {
        background(WindowHook())
    }

    /// Keeps the window's size and place under `name` (AppKit's frame autosave) and opens it there next time, also when
    /// macOS closes windows on quit (System Settings › Desktop & Dock), where window restoration brings nothing back
    /// and the main window opened at its smallest. A test store (APP_STORE) leaves the saved frame alone, so snapshots
    /// never move the person's window.
    func remembersFrame(_ name: String) -> some View {
        background(FrameKeeper(name: name))
    }

    /// Sizes a Form, List, or ScrollView to its content, up to `max` points.
    /// A Settings page or sheet then grows to fit, and scrolls only when its
    /// content is taller than `max`.
    func fitsContent(max: CGFloat = 640) -> some View {
        modifier(FitsContent(max: max))
    }
}

private struct FitsContent: ViewModifier {
    var max: CGFloat
    /// The screen's height less the menu bar, the Dock, the title bar and the tab bar.
    @MainActor static var screenRoom: CGFloat { (NSScreen.main?.visibleFrame.height ?? 800) - 140 }
    @State private var height: CGFloat?

    func body(content: Content) -> some View {
        content
            // Only the content's own height: the insets change as the window
            // resizes, which would start a resize loop.
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height.rounded(.up)
            } action: { _, new in
                if abs(new - (height ?? 0)) >= 1 { height = new }
            }
            // As tall as the content, up to the screen (21 December 2026, the person: Settings opened with a scroll bar
            // while the screen had room): `max` is only the least cap now; a scroll bar only when the screen is too low.
            .frame(height: height.map { min($0, Swift.max(max, Self.screenRoom)) })
            .scrollBounceBehavior(.basedOnSize)
    }
}

/// A zero-size view that names its window's frame for AppKit to save and restore.
private struct FrameKeeper: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.name = name
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {}

    final class Probe: NSView {
        var name = ""

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            iconOnly()
            DispatchQueue.main.async { [weak self] in self?.iconOnly() }
            guard let window, ProcessInfo.processInfo.environment["APP_STORE"] == nil, window.frameAutosaveName != name else { return }
            // After SwiftUI has placed the window at its default size: the saved frame, when there is one, wins.
            let name = name
            DispatchQueue.main.async {
                window.setFrameUsingName(name)
                window.setFrameAutosaveName(name)
            }
        }

        override func layout() {
            super.layout()
            iconOnly()
        }

        /// The toolbar's buttons as icons alone, always (13 December 2026, the person's wish): its right-click menu
        /// (Icon and Text, Icon Only) goes, and a label shown under Active and + before goes with it.
        private func iconOnly() {
            guard let toolbar = window?.toolbar else { return }
            if toolbar.allowsDisplayModeCustomization { toolbar.allowsDisplayModeCustomization = false }
            if toolbar.displayMode != .iconOnly { toolbar.displayMode = .iconOnly }
        }
    }
}

/// A zero-size view that reaches the NSWindow it sits in.
private struct WindowHook: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe {
        Probe()
    }

    func updateNSView(_ probe: Probe, context: Context) {}

    final class Probe: NSView {
        private var reopened = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            NotificationCenter.default.removeObserver(self)
            clear(window)
            // A closed window keeps its views. Clear again when it opens next time.
            NotificationCenter.default.addObserver(self, selector: #selector(willClose),
                                                   name: NSWindow.willCloseNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(didBecomeKey),
                                                   name: NSWindow.didBecomeKeyNotification, object: window)
        }

        @objc private func willClose(_ note: Notification) {
            reopened = true
        }

        @objc private func didBecomeKey(_ note: Notification) {
            guard reopened, let window else { return }
            reopened = false
            clear(window)
        }

        /// AppKit picks a first control right after the window shows. Clear it after that.
        private func clear(_ window: NSWindow) {
            DispatchQueue.main.async { window.makeFirstResponder(nil) }
        }
    }
}
