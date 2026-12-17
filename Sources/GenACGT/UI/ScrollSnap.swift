import AppKit
import SwiftUI

/// Scrolling never leaves a row cut at the top edge (16 December 2026, the person's rule, app-wide): when a scroll comes
/// to rest, a row more than half hidden under the top edge (the title bar, a list's column titles) is scrolled out of
/// sight, a row less than half hidden is shown whole, and one cut exactly in half follows the way the scroll went.
/// The rows are every table's rows (Source's files) and the views marked with `snapRow()`; a row taller than a third of
/// what can be seen is no row (a whole section is not jumped over).
extension View {
    /// Snaps the scroll view this content sits in (put it on the ScrollView's content, or on a List).
    func snapsRows() -> some View { background(ScrollSnapper()) }

    /// Marks a view as a row the scroll view snaps to.
    func snapRow() -> some View { background(SnapMark()) }
}

/// The marker's view: an empty NSView the size of the row, found by the snapper in its document's views.
private struct SnapMark: NSViewRepresentable {
    func makeNSView(context: Context) -> SnapMarkView { SnapMarkView() }
    func updateNSView(_ view: SnapMarkView, context: Context) {}
}

final class SnapMarkView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct ScrollSnapper: NSViewRepresentable {
    func makeNSView(context: Context) -> SnapperView { SnapperView() }
    func updateNSView(_ view: SnapperView, context: Context) {}
}

final class SnapperView: NSView {
    private weak var scroll: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    private var settle: DispatchWorkItem?
    private var lastY: CGFloat = 0
    /// +1 down, -1 up: the way the last scroll went, for a row cut exactly in half.
    private var direction: CGFloat = 0
    private var live = false
    private var snapping = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        // Inside a ScrollView's content, its scroll view; on a List (a table with its own scroll view), the scroll view
        // that has this view's frame.
        guard let window, let scroll = enclosingScrollView ?? sameFrameScrollView(in: window) else { return }
        self.scroll = scroll
        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        lastY = clip.bounds.minY
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in MainActor.assumeIsolated { self?.check() } }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.moved() }
        })
        observers.append(center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.live = true; self?.settle?.cancel() }
        })
        observers.append(center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.live = false; self?.schedule(after: 0.05) }
        })
    }

    /// APP_SNAP_CHECK on a test store: each row near the top is cut at 30% and 70% and snapped, and where it came to
    /// rest is printed (stderr), so the rule can be checked with no hand on the trackpad.
    private func check() {
        guard Store.isOverridden, ProcessInfo.processInfo.environment["APP_SNAP_CHECK"] != nil,
              let scroll, let document = scroll.documentView, let window else { return }
        // Short enough that the page scrolls.
        if ProcessInfo.processInfo.environment["APP_SNAP_CHECK"] == "short" { window.setContentSize(NSSize(width: window.frame.width, height: 420)) }
        let clip = scroll.contentView
        let layoutTop = clip.convert(NSPoint(x: 0, y: window.contentLayoutRect.maxY), from: nil).y
        let top = max(clip.bounds.minY + scroll.contentInsets.top, layoutTop)
        let all = rows(in: clip, document: document, tallest: (clip.bounds.maxY - top) / 3)
        FileHandle.standardError.write("snap: \(all.count) rows, top \(top), insets \(scroll.contentInsets.top)\n".data(using: .utf8)!)
        var trials: [(CGRect, CGFloat)] = []
        for row in all.prefix(6) { trials += [(row, 0.3), (row, 0.7)] }
        func next() {
            guard !trials.isEmpty else { return }
            let (row, f) = trials.removeFirst()
            let offset = (clip.bounds.minY + scroll.contentInsets.top >= layoutTop ? scroll.contentInsets.top : layoutTop - clip.bounds.minY)
            clip.setBoundsOrigin(NSPoint(x: 0, y: row.minY + f * row.height - offset))
            scroll.reflectScrolledClipView(clip)
            snap()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let t = clip.bounds.minY + offset
                FileHandle.standardError.write("snap: row \(row.minY)–\(row.maxY) cut \(f) → top \(t) (\(t == row.minY ? "shown" : t == row.maxY ? "hidden" : "other"))\n".data(using: .utf8)!)
                next()
            }
        }
        next()
    }

    private func sameFrameScrollView(in window: NSWindow) -> NSScrollView? {
        let mine = convert(bounds, to: nil)
        var found: NSScrollView?
        func walk(_ view: NSView) {
            if found != nil { return }
            if let scroll = view as? NSScrollView, abs(scroll.convert(scroll.bounds, to: nil).minX - mine.minX) < 2,
               abs(scroll.convert(scroll.bounds, to: nil).width - mine.width) < 2, abs(scroll.convert(scroll.bounds, to: nil).height - mine.height) < 2 {
                found = scroll
                return
            }
            view.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        return found
    }

    private func moved() {
        guard let clip = scroll?.contentView, !snapping else { return }
        let y = clip.bounds.minY
        if y != lastY { direction = y > lastY ? 1 : -1 }
        lastY = y
        // A mouse wheel sends no live scroll: rest is a short while with no movement. A trackpad's ends with its momentum.
        if !live { schedule(after: 0.18) }
    }

    private func schedule(after delay: TimeInterval) {
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.snap() } }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// The rows in the clip view's coordinates, top to bottom.
    private func rows(in clip: NSClipView, document: NSView, tallest: CGFloat) -> [CGRect] {
        var found: [CGRect] = []
        func walk(_ view: NSView) {
            if view.isHidden { return }
            // A list that scrolls on its own (Previous Kits under the no-kit page) snaps itself: its rows are not this page's.
            if let inner = view as? NSScrollView, inner !== scroll, let page = inner.documentView,
               page.frame.height > inner.contentView.bounds.height + 1 { return }
            if view is SnapMarkView {
                found.append(view.convert(view.bounds, to: clip))
                return
            }
            if let table = view as? NSTableView {
                if let header = table.headerView { found.append(header.convert(header.bounds, to: clip)) }
                for row in 0..<table.numberOfRows { found.append(table.convert(table.rect(ofRow: row), to: clip)) }
                return
            }
            view.subviews.forEach(walk)
        }
        walk(document)
        return found.filter { $0.height > 1 && $0.height <= tallest }.sorted { $0.minY < $1.minY }
    }

    private func snap() {
        guard let scroll, let document = scroll.documentView, let window, !live else { return }
        let clip = scroll.contentView
        guard clip.isFlipped else { return }
        // The top of what can be seen: the clip's own top, or below the title bar when the page runs under it.
        let layoutTop = clip.convert(NSPoint(x: 0, y: window.contentLayoutRect.maxY), from: nil).y
        let top = max(clip.bounds.minY + scroll.contentInsets.top, layoutTop)
        let visible = clip.bounds.maxY - top
        guard visible > 0, let row = rows(in: clip, document: document, tallest: visible / 3)
            .first(where: { $0.minY < top - 0.5 && top + 0.5 < $0.maxY }) else { return }
        let hidden = (top - row.minY) / row.height
        let down = abs(hidden - 0.5) < 0.01 ? direction > 0 : hidden > 0.5
        var bounds = clip.bounds
        bounds.origin.y += (down ? row.maxY : row.minY) - top
        bounds = clip.constrainBoundsRect(bounds)
        guard abs(bounds.origin.y - clip.bounds.origin.y) >= 0.5 else { return }
        snapping = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            context.allowsImplicitAnimation = true
            clip.animator().setBoundsOrigin(bounds.origin)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                scroll.reflectScrolledClipView(clip)
                self?.lastY = clip.bounds.minY
                self?.snapping = false
            }
        }
    }
}
